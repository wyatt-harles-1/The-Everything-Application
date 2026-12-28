-- =============================================================================
-- Cycles, dose schedules and check-ins, used by the Health app (repo: health).
--
-- How the pieces fit:
--   medications     - anything taken: a medication, peptide, gear or supplement.
--   protocols       - a cycle: a named stretch of time with a goal. ("cycle" is
--                     avoided as a table name because wellness.cycle_entries is
--                     already the menstrual log.)
--   dose_schedules  - how much of one thing to take, on which days, from when to
--                     when. A cycle that steps a dose up has one row per step.
--                     No protocol_id = something taken outside any cycle.
--   medication_logs - what was actually taken. New columns link a log to the
--                     planned dose it answers.
--
-- Planned doses are not stored one by one. The app works them out from the
-- schedule, so changing a plan never leaves old planned doses behind.
--
-- Only adds tables and columns. Nothing that exists today is removed or renamed,
-- and Kosmos's own medication and mood forms keep working unchanged.
-- =============================================================================

-- What kind of thing it is. Existing rows become 'medication'.
ALTER TABLE wellness.medications
  ADD COLUMN kind text NOT NULL DEFAULT 'medication'
    CHECK (kind IN ('medication', 'peptide', 'gear', 'supplement'));

CREATE TABLE wellness.protocols (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id   uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,

  name        text NOT NULL,
  -- What the cycle is meant to improve. Later used to judge whether it worked.
  goal        text,
  starts_on   date NOT NULL,
  ends_on     date NOT NULL,           -- last day of the cycle
  weeks_off   integer CHECK (weeks_off BETWEEN 0 AND 104),
  notes       text,

  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT protocols_end_after_start CHECK (ends_on >= starts_on)
);

CREATE INDEX protocols_user_time_idx ON wellness.protocols (user_id, starts_on DESC);

CREATE TABLE wellness.dose_schedules (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id      uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,
  medication_id  uuid NOT NULL REFERENCES wellness.medications(id) ON DELETE CASCADE,
  protocol_id    uuid REFERENCES wellness.protocols(id) ON DELETE CASCADE,

  dose_amount    numeric CHECK (dose_amount > 0),
  dose_unit      text,                 -- "mg", "mcg", "IU", "capsule", ...

  -- daily     = every day
  -- weekdays  = the ISO weekdays in days_of_week (1 = Monday, 7 = Sunday)
  -- interval  = every interval_days days, counted from starts_on
  -- as_needed = never due; logged when taken
  repeat         text NOT NULL
                   CHECK (repeat IN ('daily', 'weekdays', 'interval', 'as_needed')),
  days_of_week   integer[],
  interval_days  integer CHECK (interval_days BETWEEN 2 AND 90),
  -- Parts of the day. Two entries = two doses that day.
  slots          text[] NOT NULL DEFAULT ARRAY['morning'],

  starts_on      date NOT NULL,
  ends_on        date,                 -- last day; NULL = keeps going

  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT dose_schedules_end_after_start CHECK (ends_on IS NULL OR ends_on >= starts_on),
  CONSTRAINT dose_schedules_slots CHECK (
    slots <@ ARRAY['morning', 'midday', 'evening', 'bedtime'] AND cardinality(slots) >= 1
  ),
  -- COALESCE matters: a CHECK that works out to NULL counts as passing.
  CONSTRAINT dose_schedules_repeat_details CHECK (
    CASE repeat
      WHEN 'weekdays' THEN COALESCE(
        days_of_week <@ ARRAY[1, 2, 3, 4, 5, 6, 7] AND cardinality(days_of_week) >= 1, false)
      WHEN 'interval' THEN interval_days IS NOT NULL
      ELSE true
    END
  )
);

CREATE INDEX dose_schedules_user_idx ON wellness.dose_schedules (user_id);
CREATE INDEX dose_schedules_medication_idx ON wellness.dose_schedules (medication_id);
CREATE INDEX dose_schedules_protocol_idx ON wellness.dose_schedules (protocol_id);

-- Link a logged dose to the planned one it answers. Removing a schedule keeps
-- the log, because what was taken is history.
ALTER TABLE wellness.medication_logs
  ADD COLUMN schedule_id uuid REFERENCES wellness.dose_schedules(id) ON DELETE SET NULL,
  ADD COLUMN due_on      date,
  ADD COLUMN slot        text CHECK (slot IN ('morning', 'midday', 'evening', 'bedtime'));

-- A planned dose can only be logged once, so a double tap can't record two.
-- As-needed doses have no slot, and NULLs never clash, so they can repeat.
CREATE UNIQUE INDEX medication_logs_one_per_planned_dose
  ON wellness.medication_logs (schedule_id, due_on, slot);

-- The daily check-in reuses mood_entries, so Kosmos's mood charts include it.
ALTER TABLE wellness.mood_entries
  ADD COLUMN checkin_on date,          -- set by Health: one check-in per day
  ADD COLUMN soreness   integer CHECK (soreness BETWEEN 1 AND 10),
  ADD COLUMN symptoms   text[];

CREATE UNIQUE INDEX mood_entries_one_checkin_per_day
  ON wellness.mood_entries (user_id, checkin_on);

CREATE TRIGGER protocols_set_updated_at
  BEFORE UPDATE ON wellness.protocols
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();
CREATE TRIGGER dose_schedules_set_updated_at
  BEFORE UPDATE ON wellness.dose_schedules
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- Row Level Security: each user can only reach their own rows.
ALTER TABLE wellness.protocols ENABLE ROW LEVEL SECURITY;
ALTER TABLE wellness.dose_schedules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users access own protocols" ON wellness.protocols
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());
CREATE POLICY "users access own dose schedules" ON wellness.dose_schedules
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

GRANT SELECT, INSERT, UPDATE, DELETE
  ON wellness.protocols, wellness.dose_schedules TO authenticated;
