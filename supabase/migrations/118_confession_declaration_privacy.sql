-- 118: confession declaration privacy (forward-only).
--
-- Migration 017 created confession_declarations_read (any active member reads every declaration). Migration 032 kept it
-- ("reads preserved"). That lets an ordinary member see which other people declared a confession. This migration removes
-- it and replaces it with the approved access model:
--   * a member reads their own declarations;
--   * authorised staff (admin or coordinator) read declarations for administration;
--   * cell leaders, and every other account, read only aggregate counts, through confession_declaration_counts(), which returns no user
--     identifiers.
-- Write policies (confession_declarations_write_own, _update_own, _delete_own, from 032) are unchanged. No row is changed.

drop policy if exists confession_declarations_read on public.confession_declarations;
drop policy if exists confession_declarations_read_own on public.confession_declarations;
drop policy if exists confession_declarations_read_staff on public.confession_declarations;
-- The certification lineage (045) also gave cell leaders a scoped read (can_view_member). Owner rule: own declarations and
-- authorised staff only. No application path uses leader access to declarations, so the scoped read is removed here.
drop policy if exists confession_declarations_read_scoped on public.confession_declarations;

create policy confession_declarations_read_own on public.confession_declarations
  for select
  using (auth.uid() = user_id);

create policy confession_declarations_read_staff on public.confession_declarations
  for select
  using (public.is_admin_or_coordinator());

-- Aggregate reporting without identities: the number of declarations for each requested confession. Only active
-- accounts may call it; the function reads the table as its owner and returns counts only.
create or replace function public.confession_declaration_counts(p_confession_ids uuid[])
returns table (confession_id uuid, declaration_count bigint)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select requested.id, count(d.user_id)::bigint
  from unnest(coalesce(p_confession_ids, '{}'::uuid[])) as requested(id)
  left join public.confession_declarations d on d.confession_id = requested.id
  where public.is_active_member()
  group by requested.id
$$;

revoke all on function public.confession_declaration_counts(uuid[]) from public, anon;
grant execute on function public.confession_declaration_counts(uuid[]) to authenticated;
