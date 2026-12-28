-- =============================================================================
-- Weekly training routines, used by the Wellness app (repo: Wellness).
--
-- A workout template is one session ("Day 1 A"). A routine is the plan around
-- it: which templates to rotate through, how many sessions a week, which days
-- can be gym days, for how many weeks, and step goals.
--
-- Dates are not stored. The app works out this week's plan from the routine and
-- the workouts already logged, so missing a day moves the rest along.
--
-- Only adds tables. Nothing that exists today is changed.
-- =============================================================================

CREATE TABLE wellness.routines (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id           uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id         uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,

  name              text NOT NULL,
  starts_on         date NOT NULL,
  -- NULL = keeps going until the user stops it.
  weeks             integer CHECK (weeks BETWEEN 1 AND 52),

  sessions_per_week integer NOT NULL CHECK (sessions_per_week BETWEEN 1 AND 7),
  -- Days that can be gym days, as ISO weekday numbers (1 = Monday, 7 = Sunday).
  -- There can be more of these than sessions; the app then picks which to use.
  gym_days          integer[] NOT NULL
                      CHECK (gym_days <@ ARRAY[1, 2, 3, 4, 5, 6, 7]
                             AND cardinality(gym_days) >= sessions_per_week),

  daily_step_goal   integer CHECK (daily_step_goal > 0),
  weekly_step_goal  integer CHECK (weekly_step_goal > 0),

  -- The routine being followed now. At most one per user (see index below).
  is_active         boolean NOT NULL DEFAULT false,
  notes             text,

  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX one_active_routine_per_user
  ON wellness.routines (user_id) WHERE is_active;

-- The order to do the workouts in. The same template can appear twice.
CREATE TABLE wellness.routine_workouts (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id    uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,
  routine_id   uuid NOT NULL REFERENCES wellness.routines(id) ON DELETE CASCADE,
  template_id  uuid NOT NULL REFERENCES wellness.workout_templates(id) ON DELETE CASCADE,
  position     integer NOT NULL CHECK (position >= 0),
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (routine_id, position)
);

CREATE INDEX routine_workouts_template_idx ON wellness.routine_workouts (template_id);

CREATE TRIGGER routines_set_updated_at
  BEFORE UPDATE ON wellness.routines
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();
CREATE TRIGGER routine_workouts_set_updated_at
  BEFORE UPDATE ON wellness.routine_workouts
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- Row Level Security: each user can only reach their own rows.
ALTER TABLE wellness.routines ENABLE ROW LEVEL SECURITY;
ALTER TABLE wellness.routine_workouts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users access own routines" ON wellness.routines
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());
CREATE POLICY "users access own routine workouts" ON wellness.routine_workouts
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

GRANT SELECT, INSERT, UPDATE, DELETE
  ON wellness.routines, wellness.routine_workouts TO authenticated;
