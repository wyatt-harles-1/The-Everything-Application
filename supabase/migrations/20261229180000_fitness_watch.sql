-- =============================================================================
-- The Fitness app's Galaxy Watch companion (repo: wellness).
--
--   live_workouts   the workout in progress, so the phone and the watch can both
--                   show it and tick off its sets. Finished workouts still go to
--                   wellness.workouts and lifting_sets like before.
--   watch_links     the connected watch, and the short code used to connect it.
--
-- Only adds tables and two functions. Nothing that exists today changes.
-- =============================================================================

-- ----- The workout in progress ------------------------------------------------
-- One row per user. Starting another workout replaces what's in it.

CREATE TABLE wellness.live_workouts (
  user_id          uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,

  -- The whole workout as the Fitness app keeps it on the phone (its WorkoutDoc
  -- type). It is stored as one piece because it is always read and written whole.
  doc              jsonb NOT NULL CHECK (jsonb_typeof(doc) = 'object'),
  status           text NOT NULL CHECK (status IN ('active', 'finished', 'discarded')),

  -- The rest countdown, or null when not resting, and when that last changed
  -- (milliseconds since 1970, by the clock of the device that changed it).
  rest             jsonb,
  rest_changed_at  bigint NOT NULL DEFAULT 0,

  -- Goes up by one with every change. A save only goes through if the number is
  -- still the one it read, so two devices saving at once can't undo each other.
  version          bigint NOT NULL DEFAULT 1,

  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TRIGGER live_workouts_set_updated_at
  BEFORE UPDATE ON wellness.live_workouts
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- ----- The connected watch ----------------------------------------------------
-- How connecting works:
--   1. Signed in on the phone, the user confirms with a code from their email.
--      That creates a separate sign-in, meant for the watch.
--   2. Its refresh token waits here for up to 10 minutes, behind a 6-digit code.
--   3. The watch sends that code, gets the token once, and it is wiped from here.
-- From then on the watch is signed in as the user, so Row Level Security applies
-- to it like to any browser. Fitness never needs the service-role key.

CREATE TABLE wellness.watch_links (
  user_id          uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  session_id       uuid NOT NULL,       -- the watch's own sign-in, to end it later

  -- Only filled in while a code is waiting to be typed on the watch.
  code_hash        text UNIQUE,         -- SHA-256 of the code
  code_expires_at  timestamptz,
  code_attempts    integer NOT NULL DEFAULT 0,
  refresh_token    text,

  connected_at     timestamptz,         -- null until the watch has used the code
  last_seen_at     timestamptz,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TRIGGER watch_links_set_updated_at
  BEFORE UPDATE ON wellness.watch_links
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- Row Level Security: each user can only reach their own rows.
ALTER TABLE wellness.live_workouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE wellness.watch_links ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users access own live workout" ON wellness.live_workouts
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());
CREATE POLICY "users access own watch link" ON wellness.watch_links
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

GRANT SELECT, INSERT, UPDATE, DELETE
  ON wellness.live_workouts, wellness.watch_links TO authenticated;

-- ----- Swapping the code for the watch's sign-in ------------------------------
-- SECURITY DEFINER runs this with the database owner's rights. That is needed
-- because the watch isn't signed in yet. Guessing is not practical: a code lasts
-- 10 minutes, works once, and dies after 10 wrong tries.
--
-- A wrong code returns null instead of raising an error, because an error would
-- also undo the line that counts the wrong try.

CREATE FUNCTION wellness.claim_watch_code(p_code text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''            -- so no other schema can swap in its own tables
AS $$
DECLARE
  v_user   uuid;
  v_token  text;
BEGIN
  SELECT user_id, refresh_token INTO v_user, v_token
    FROM wellness.watch_links
   WHERE code_hash = encode(sha256(convert_to(p_code, 'UTF8')), 'hex')
     AND code_expires_at > now()
     AND code_attempts < 10
     FOR UPDATE;                -- the same code sent twice at once works only once

  IF v_token IS NULL THEN
    -- There is no telling whose code this was meant to be, so it counts against
    -- every code that is waiting.
    UPDATE wellness.watch_links
       SET code_attempts = code_attempts + 1
     WHERE code_expires_at > now();
    RETURN NULL;
  END IF;

  UPDATE wellness.watch_links
     SET code_hash = NULL, code_expires_at = NULL, code_attempts = 0,
         refresh_token = NULL, connected_at = now(), last_seen_at = now()
   WHERE user_id = v_user;
  RETURN v_token;
END;
$$;

REVOKE ALL ON FUNCTION wellness.claim_watch_code(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION wellness.claim_watch_code(text) TO anon, authenticated;

-- ----- Disconnecting the watch ------------------------------------------------
-- Ends the watch's sign-in and forgets it. Supabase keeps sign-ins in its own
-- auth schema, which users can't reach, so this also needs the owner's rights.
-- It can only end a sign-in of the person asking.

CREATE FUNCTION wellness.disconnect_watch()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM auth.sessions s
   USING wellness.watch_links l
   WHERE l.user_id = auth.uid()
     AND s.id = l.session_id
     AND s.user_id = auth.uid();
  DELETE FROM wellness.watch_links WHERE user_id = auth.uid();
END;
$$;

REVOKE ALL ON FUNCTION wellness.disconnect_watch() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION wellness.disconnect_watch() TO authenticated;
