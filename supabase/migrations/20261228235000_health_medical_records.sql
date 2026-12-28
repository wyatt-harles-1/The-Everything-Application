-- =============================================================================
-- Medical records from a hospital's patient portal, used by the Health app
-- (repo: health).
--
-- The user signs in on the hospital's own page and Health reads a copy. Lab
-- results go in the existing bloodwork tables. Everything else goes here.
--
-- This is a read-only copy: `medications` holds what the user actually takes,
-- while a 'medication' row here is only what the hospital has on file.
--
-- Only adds a table. No portal password or access key is stored anywhere.
-- =============================================================================

CREATE TABLE wellness.medical_records (
  -- Worked out from the hospital's own id for the record, so bringing the same
  -- record in again updates this row instead of adding another.
  id           uuid PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  source_id    uuid NOT NULL REFERENCES shared.sources(id) ON DELETE RESTRICT,

  kind         text NOT NULL CHECK (kind IN
                 ('condition', 'allergy', 'medication', 'immunization', 'visit')),
  title        text NOT NULL,
  status       text,          -- the hospital's word for it, such as 'active'
  detail       text,          -- directions, a reaction, or where a visit was
  happened_on  date,          -- started, prescribed, given or visited
  ended_on     date,

  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX medical_records_user_kind_idx
  ON wellness.medical_records (user_id, kind, happened_on DESC);

CREATE TRIGGER medical_records_set_updated_at
  BEFORE UPDATE ON wellness.medical_records
  FOR EACH ROW EXECUTE FUNCTION shared.set_updated_at();

-- Row Level Security: each user can only reach their own rows.
ALTER TABLE wellness.medical_records ENABLE ROW LEVEL SECURITY;

CREATE POLICY "users access own medical records" ON wellness.medical_records
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

GRANT SELECT, INSERT, UPDATE, DELETE ON wellness.medical_records TO authenticated;
