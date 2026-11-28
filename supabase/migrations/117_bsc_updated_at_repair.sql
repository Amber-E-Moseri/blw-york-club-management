-- 117: BSC runtime repair (additive, forward-only).
--
-- Defect (hosted Production): the trigger bscs_updated_at, created by migration 040, calls set_updated_at(), which assigns
-- new.updated_at. Production's bscs table does not have that column, so every UPDATE on a BSC row raised
-- `record "new" has no field "updated_at"`.
--
-- Preview (certification lineage) has the column missing and no bscs_updated_at trigger, so updates succeed but never
-- record a modification time. Both lineages are repaired here by the same additive steps.
--
-- Repair:
--   1. add the column the trigger expects (timestamptz, nullable, no backfill);
--   2. default new rows and updated rows to now(), compatible with set_updated_at();
--   3. (re)create the trigger bscs_updated_at, so every UPDATE records the modification time.
--
-- Existing rows: NULL until their first update. No historical modification time is invented. Creation time stays in
-- created_at. No BSC row, identifier, cell, leader or membership is changed.

alter table public.bscs add column if not exists updated_at timestamptz;
alter table public.bscs alter column updated_at set default now();

drop trigger if exists bscs_updated_at on public.bscs;
create trigger bscs_updated_at
  before update on public.bscs
  for each row execute procedure public.set_updated_at();
