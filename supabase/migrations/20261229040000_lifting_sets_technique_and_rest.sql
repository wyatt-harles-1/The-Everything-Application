-- =============================================================================
-- Set types and rest times on lifting sets, for the Fitness app.
--
--   technique     NULL = an ordinary set. 'drop' = a drop set, done straight
--                 after the set before it with less weight. 'failure' = taken to
--                 failure. Warmups keep using is_warmup, which Kosmos reads.
--   rest_seconds  The rest planned between this exercise's working sets that
--                 day. It is the same on every set of the exercise, warmups
--                 included, because Fitness uses it to keep a separate history
--                 for each rest time. NULL = not recorded.
--
-- Only adds columns, so nothing that reads this table today changes. The
-- table's Row Level Security already covers them.
-- =============================================================================

ALTER TABLE wellness.lifting_sets
  ADD COLUMN technique text
    CHECK (technique IN ('drop', 'failure')),
  ADD COLUMN rest_seconds integer
    CHECK (rest_seconds BETWEEN 0 AND 3600),
  ADD CONSTRAINT lifting_sets_warmup_has_no_technique
    CHECK (NOT (is_warmup AND technique IS NOT NULL));
