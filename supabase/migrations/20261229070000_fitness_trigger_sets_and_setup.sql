-- =============================================================================
-- Trigger sets, machine setup, and two summaries, for the Fitness app.
--
--   lifting_sets.is_trigger   true = a light "trigger" set, done to keep a muscle
--                             stimulated between hard days. Fitness keeps these
--                             out of normal history, records and suggestions.
--   exercises.machine_setup   how you set the machine up, as a list:
--                             [{"label": "Seat", "value": "4"}, ...]
--
-- Only adds things, so nothing that reads these tables today changes. The
-- tables' Row Level Security already covers the new columns.
-- =============================================================================

ALTER TABLE wellness.lifting_sets
  ADD COLUMN is_trigger boolean NOT NULL DEFAULT false;

ALTER TABLE wellness.exercises
  ADD COLUMN machine_setup jsonb NOT NULL DEFAULT '[]'::jsonb
    CHECK (jsonb_typeof(machine_setup) = 'array');

-- Workouts already named "Trigger Session ..." were trigger work, so mark their
-- sets. This only fills in the new column.
UPDATE wellness.lifting_sets s
SET is_trigger = true
FROM wellness.workouts w
WHERE w.id = s.workout_id
  AND w.kind = 'lifting'
  AND w.title ILIKE '%trigger session%';

-- -----------------------------------------------------------------------------
-- Summaries. A view is a saved question: it stores nothing. "security_invoker"
-- makes it run as the person asking, so Row Level Security on the tables below
-- still limits everyone to their own rows. Without it, a view would skip RLS.
-- -----------------------------------------------------------------------------

-- How often and how recently each exercise was done, for each kind of set and
-- rest time.
CREATE VIEW wellness.exercise_history WITH (security_invoker = on) AS
SELECT
  s.user_id,
  s.exercise_id,
  s.is_trigger,
  s.rest_seconds,
  count(DISTINCT s.workout_id)::integer AS sessions,
  (count(DISTINCT s.workout_id)
    FILTER (WHERE w.started_at > now() - interval '90 days'))::integer AS sessions_90d,
  max(w.started_at) AS last_at
FROM wellness.lifting_sets s
JOIN wellness.workouts w ON w.id = s.workout_id
WHERE s.exercise_id IS NOT NULL
  AND s.completed_at IS NOT NULL
  AND w.ended_at IS NOT NULL
GROUP BY s.user_id, s.exercise_id, s.is_trigger, s.rest_seconds;

-- One number a day for each kind of phone reading. Steps arrive as running
-- totals for the day, so take the highest. Everything else is an average.
CREATE VIEW wellness.daily_readings WITH (security_invoker = on) AS
SELECT
  user_id,
  source_id,
  kind,
  local_day,
  CASE WHEN kind = 'steps' THEN max(value) ELSE round(avg(value), 1) END AS value
FROM wellness.health_readings
GROUP BY user_id, source_id, kind, local_day;

GRANT SELECT ON wellness.exercise_history, wellness.daily_readings TO authenticated;
