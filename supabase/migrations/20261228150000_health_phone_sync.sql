-- =============================================================================
-- Food, sleep and body data that arrives from the phone, used by the Health app
-- (repo: health).
--
-- How data gets here:
--   Cronometer, Eight Sleep, ... -> Health Connect (on the phone)
--     -> a phone app that sends new records to Health (/api/phone-sync)
--     -> wellness.receive_health_data() below -> the tables.
--
-- The phone has no signed-in session, so it proves who it is with a long random
-- key instead. The database only keeps a fingerprint (hash) of that key, so the
-- key can't be read back out of here.
--
-- Only adds tables, columns and a function. Food and sleep go in the tables
-- Kosmos already reads, so they show up there too.
-- =============================================================================

-- ----- Extra detail on tables that already exist ------------------------------

ALTER TABLE wellness.meals
  ADD COLUMN external_id text,         -- the record's own id on the phone
  ADD COLUMN local_day   date,         -- the day it was where the user was
  -- Everything beyond the main macros, in grams: {"vitamin_c": 0.09, ...}
  ADD COLUMN nutrients   jsonb;

CREATE UNIQUE INDEX meals_source_external_id_unique
  ON wellness.meals (source_id, external_id)
  WHERE external_id IS NOT NULL;

ALTER TABLE wellness.body_composition
  ADD COLUMN external_id text,
  ADD COLUMN local_day   date;

CREATE UNIQUE INDEX body_composition_source_external_id_unique
  ON wellness.body_composition (source_id, external_id)
  WHERE external_id IS NOT NULL;

-- sleep_sessions already has external_id, from the Oura work.
ALTER TABLE wellness.sleep_sessions
  ADD COLUMN local_day     date,       -- the day the user woke up
  ADD COLUMN deep_minutes  integer CHECK (deep_minutes  >= 0),
  ADD COLUMN rem_minutes   integer CHECK (rem_minutes   >= 0),
  ADD COLUMN light_minutes integer CHECK (light_minutes >= 0),
  ADD COLUMN awake_minutes integer CHECK (awake_minutes >= 0);

-- ----- Single measurements ----------------------------------------------------
-- Heart rate variability, resting heart rate and so on. There can be many a
-- night, so they don't get their own rows in shared.events.

CREATE TABLE wellness.health_readings (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id    uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,
  external_id  text NOT NULL,

  -- hrv = ms, resting_hr = beats per minute, respiratory_rate = breaths per
  -- minute, oxygen = percent, steps = count, water = millilitres
  kind         text NOT NULL CHECK (kind IN
                 ('hrv', 'resting_hr', 'respiratory_rate', 'oxygen', 'steps', 'water')),
  value        numeric NOT NULL,
  measured_at  timestamptz NOT NULL,
  local_day    date NOT NULL,

  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),

  -- The same record sent twice updates the first one instead of adding another.
  CONSTRAINT health_readings_unique UNIQUE (source_id, kind, external_id)
);

CREATE INDEX health_readings_user_kind_day_idx
  ON wellness.health_readings (user_id, kind, local_day DESC);

CREATE TRIGGER health_readings_set_updated_at
  BEFORE UPDATE ON wellness.health_readings
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- ----- The phone's key --------------------------------------------------------
-- One per user. Making a new key replaces the old one, which stops working.

CREATE TABLE wellness.phone_sync_keys (
  user_id           uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  key_hash          text NOT NULL UNIQUE,     -- SHA-256 of the key, never the key
  created_at        timestamptz NOT NULL DEFAULT now(),
  last_received_at  timestamptz,
  last_counts       jsonb                     -- what the last delivery held
);

-- Row Level Security: each user can only reach their own rows.
ALTER TABLE wellness.health_readings ENABLE ROW LEVEL SECURITY;
ALTER TABLE wellness.phone_sync_keys ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users access own health readings" ON wellness.health_readings
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());
CREATE POLICY "users access own phone sync key" ON wellness.phone_sync_keys
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

GRANT SELECT, INSERT, UPDATE, DELETE
  ON wellness.health_readings, wellness.phone_sync_keys TO authenticated;

-- ----- Saving a delivery ------------------------------------------------------
-- SECURITY DEFINER means this runs with the database owner's rights, so Row Level
-- Security doesn't apply inside it. That is needed because the phone isn't signed
-- in. It is safe because of three things:
--   1. Nothing happens unless the key matches one on file.
--   2. The user id always comes from that key, never from what was sent.
--   3. It can only add, update or remove rows that came from Health Connect.
-- The alternative, giving the web app the service-role key, would let it reach
-- everything.
--
-- The whole delivery is saved or none of it is, so the phone can safely retry.

CREATE FUNCTION wellness.receive_health_data(p_key text, p_batch jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''            -- so no other schema can swap in its own tables
AS $$
DECLARE
  v_user    uuid;
  v_sources uuid[];             -- this user's Health Connect sources
  v_source  uuid;
  v_id      uuid;
  v_title   text;
  v_counts  jsonb;
  r         record;
BEGIN
  -- Locking the key's row makes two deliveries at once take turns.
  SELECT user_id INTO v_user
    FROM wellness.phone_sync_keys
   WHERE key_hash = encode(sha256(convert_to(p_key, 'UTF8')), 'hex')
     FOR UPDATE;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Unknown key' USING ERRCODE = '28000';
  END IF;

  -- One source per app that wrote the data, such as Cronometer.
  INSERT INTO shared.sources (user_id, name, kind, domain, provider, external_account_id)
  SELECT v_user, s.name, 'integration', 'wellness', 'health_connect', s.app
    FROM jsonb_to_recordset(p_batch->'apps') AS s(app text, name text)
  ON CONFLICT (user_id, provider, external_account_id) DO NOTHING;

  SELECT array_agg(id) INTO v_sources
    FROM shared.sources
   WHERE user_id = v_user AND provider = 'health_connect';

  -- Records the user removed on the phone.
  FOR r IN SELECT d.kind, d.external_id
             FROM jsonb_to_recordset(p_batch->'deleted') AS d(kind text, external_id text)
  LOOP
    IF r.kind = 'meal' THEN
      DELETE FROM wellness.meals
       WHERE source_id = ANY (v_sources) AND external_id = r.external_id
       RETURNING id INTO v_id;
      DELETE FROM shared.events WHERE detail_table = 'wellness.meals' AND detail_id = v_id;
    ELSIF r.kind = 'sleep' THEN
      DELETE FROM wellness.sleep_sessions
       WHERE source_id = ANY (v_sources) AND external_id = r.external_id
       RETURNING id INTO v_id;
      DELETE FROM shared.events WHERE detail_table = 'wellness.sleep_sessions' AND detail_id = v_id;
    ELSIF r.kind = 'body' THEN
      DELETE FROM wellness.body_composition
       WHERE source_id = ANY (v_sources) AND external_id = r.external_id
       RETURNING id INTO v_id;
      DELETE FROM shared.events WHERE detail_table = 'wellness.body_composition' AND detail_id = v_id;
    ELSE
      DELETE FROM wellness.health_readings
       WHERE source_id = ANY (v_sources) AND kind = r.kind AND external_id = r.external_id;
    END IF;
  END LOOP;

  FOR r IN SELECT * FROM jsonb_to_recordset(p_batch->'meals') AS m(
             app text, external_id text, occurred_at timestamptz, local_day date,
             meal_type text, description text, calories integer, protein_g numeric,
             carbs_g numeric, fat_g numeric, fiber_g numeric, nutrients jsonb)
  LOOP
    SELECT id INTO STRICT v_source FROM shared.sources
     WHERE user_id = v_user AND provider = 'health_connect' AND external_account_id = r.app;
    INSERT INTO wellness.meals AS t (
      user_id, source_id, external_id, occurred_at, local_day, meal_type, description,
      calories, protein_g, carbs_g, fat_g, fiber_g, nutrients)
    VALUES (
      v_user, v_source, r.external_id, r.occurred_at, r.local_day, r.meal_type, r.description,
      r.calories, r.protein_g, r.carbs_g, r.fat_g, r.fiber_g, r.nutrients)
    ON CONFLICT (source_id, external_id) WHERE external_id IS NOT NULL DO UPDATE SET
      occurred_at = excluded.occurred_at, local_day = excluded.local_day,
      meal_type = excluded.meal_type, description = excluded.description,
      calories = excluded.calories, protein_g = excluded.protein_g,
      carbs_g = excluded.carbs_g, fat_g = excluded.fat_g, fiber_g = excluded.fiber_g,
      nutrients = excluded.nutrients
    RETURNING t.id INTO v_id;
    PERFORM wellness.set_phone_event(v_user, v_source, 'meal', 'wellness.meals', v_id,
      r.occurred_at, NULL, r.description, r.calories || ' kcal');
  END LOOP;

  FOR r IN SELECT * FROM jsonb_to_recordset(p_batch->'sleep') AS s(
             app text, external_id text, start_at timestamptz, end_at timestamptz,
             local_day date, rank integer, deep_minutes integer, rem_minutes integer,
             light_minutes integer, awake_minutes integer, interruptions integer)
  LOOP
    SELECT id INTO STRICT v_source FROM shared.sources
     WHERE user_id = v_user AND provider = 'health_connect' AND external_account_id = r.app;

    -- A watch and the bed can both record the same night. Keep one, or every
    -- total would count the night twice. Rank 1 (Eight Sleep) beats rank 2
    -- (anything else); between equals, the app already on file stays.
    CONTINUE WHEN EXISTS (
      SELECT 1 FROM wellness.sleep_sessions t JOIN shared.sources o ON o.id = t.source_id
       WHERE t.source_id = ANY (v_sources) AND t.source_id <> v_source
         AND t.start_at < r.end_at AND t.end_at > r.start_at
         AND COALESCE((o.config->>'sleep_rank')::integer, 2) <= r.rank);
    UPDATE shared.sources SET config = config || jsonb_build_object('sleep_rank', r.rank)
     WHERE id = v_source AND config->>'sleep_rank' IS DISTINCT FROM r.rank::text;
    WITH gone AS (
      DELETE FROM wellness.sleep_sessions
       WHERE source_id = ANY (v_sources)
         AND start_at < r.end_at AND end_at > r.start_at
         AND NOT (source_id = v_source AND external_id = r.external_id)
       RETURNING id)
    DELETE FROM shared.events e USING gone
     WHERE e.detail_table = 'wellness.sleep_sessions' AND e.detail_id = gone.id;

    INSERT INTO wellness.sleep_sessions AS t (
      user_id, source_id, external_id, start_at, end_at, local_day,
      deep_minutes, rem_minutes, light_minutes, awake_minutes, interruptions)
    VALUES (
      v_user, v_source, r.external_id, r.start_at, r.end_at, r.local_day,
      r.deep_minutes, r.rem_minutes, r.light_minutes, r.awake_minutes, r.interruptions)
    ON CONFLICT (source_id, external_id) WHERE external_id IS NOT NULL DO UPDATE SET
      start_at = excluded.start_at, end_at = excluded.end_at, local_day = excluded.local_day,
      deep_minutes = excluded.deep_minutes, rem_minutes = excluded.rem_minutes,
      light_minutes = excluded.light_minutes, awake_minutes = excluded.awake_minutes,
      interruptions = excluded.interruptions
    RETURNING t.id INTO v_id;
    PERFORM wellness.set_phone_event(v_user, v_source, 'sleep', 'wellness.sleep_sessions', v_id,
      r.start_at, (extract(epoch FROM r.end_at - r.start_at) / 60)::integer, 'Sleep', NULL);
  END LOOP;

  FOR r IN SELECT * FROM jsonb_to_recordset(p_batch->'body') AS b(
             app text, external_id text, measured_at timestamptz, local_day date,
             weight_lbs numeric, body_fat_pct numeric)
  LOOP
    SELECT id INTO STRICT v_source FROM shared.sources
     WHERE user_id = v_user AND provider = 'health_connect' AND external_account_id = r.app;
    INSERT INTO wellness.body_composition AS t (
      user_id, source_id, external_id, measured_at, local_day, weight_lbs, body_fat_pct)
    VALUES (
      v_user, v_source, r.external_id, r.measured_at, r.local_day, r.weight_lbs, r.body_fat_pct)
    ON CONFLICT (source_id, external_id) WHERE external_id IS NOT NULL DO UPDATE SET
      measured_at = excluded.measured_at, local_day = excluded.local_day,
      weight_lbs = excluded.weight_lbs, body_fat_pct = excluded.body_fat_pct
    RETURNING t.id INTO v_id;
    v_title := CASE WHEN r.weight_lbs IS NOT NULL
      THEN round(r.weight_lbs, 1) || ' lb' ELSE round(r.body_fat_pct, 1) || '% body fat' END;
    PERFORM wellness.set_phone_event(v_user, v_source, 'body_measurement',
      'wellness.body_composition', v_id, r.measured_at, NULL, 'Body measurement', v_title);
  END LOOP;

  INSERT INTO wellness.health_readings (
    user_id, source_id, external_id, kind, value, measured_at, local_day)
  -- DISTINCT ON: one save can't update the same row twice.
  SELECT DISTINCT ON (s.id, x.kind, x.external_id)
         v_user, s.id, x.external_id, x.kind, x.value, x.measured_at, x.local_day
    FROM jsonb_to_recordset(p_batch->'readings') AS x(
           app text, external_id text, kind text, value numeric,
           measured_at timestamptz, local_day date)
    JOIN shared.sources s ON s.user_id = v_user AND s.provider = 'health_connect'
                         AND s.external_account_id = x.app
  ON CONFLICT (source_id, kind, external_id) DO UPDATE SET
    value = excluded.value, measured_at = excluded.measured_at, local_day = excluded.local_day;

  v_counts := jsonb_build_object(
    'meals',    jsonb_array_length(p_batch->'meals'),
    'sleep',    jsonb_array_length(p_batch->'sleep'),
    'body',     jsonb_array_length(p_batch->'body'),
    'readings', jsonb_array_length(p_batch->'readings'),
    'deleted',  jsonb_array_length(p_batch->'deleted'),
    'skipped',  COALESCE((p_batch->>'skipped')::integer, 0));
  UPDATE wellness.phone_sync_keys
     SET last_received_at = now(), last_counts = v_counts
   WHERE user_id = v_user;
  RETURN v_counts;
END;
$$;

-- Adds the timeline row for something above, or updates the one it has.
CREATE FUNCTION wellness.set_phone_event(
  p_user uuid, p_source uuid, p_type text, p_table text, p_id uuid,
  p_at timestamptz, p_minutes integer, p_title text, p_summary text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE shared.events
     SET occurred_at = p_at, duration_minutes = p_minutes, title = p_title, summary = p_summary
   WHERE user_id = p_user AND detail_table = p_table AND detail_id = p_id;
  IF NOT FOUND THEN
    INSERT INTO shared.events (user_id, source_id, domain, event_type, occurred_at,
      duration_minutes, title, summary, detail_table, detail_id)
    VALUES (p_user, p_source, 'wellness', p_type, p_at,
      p_minutes, p_title, p_summary, p_table, p_id);
  END IF;
END;
$$;

-- Postgres lets everyone run a new function unless told otherwise. Only the
-- not-signed-in role needs this one, and the helper is for the function above.
REVOKE EXECUTE ON FUNCTION wellness.receive_health_data(text, jsonb) FROM PUBLIC, authenticated;
REVOKE EXECUTE ON FUNCTION wellness.set_phone_event(uuid, uuid, text, text, uuid, timestamptz, integer, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION wellness.receive_health_data(text, jsonb) TO anon;
