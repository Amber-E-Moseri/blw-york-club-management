-- 121: approved status transition for deactivation and reactivation (forward-only).
--
-- Migration 120 refuses direct updates to profiles.status for every caller except the database owner. Approval and
-- rejection already have approved workflows (approve_pending_member, reject_pending_member). Deactivation and
-- reactivation had only the direct staff path, which is now refused, so they get this approved workflow.
--
-- Rules:
--   * Only authorised staff (admin or coordinator) may call it.
--   * A reason of at least three characters is required.
--   * No one may change their own status through it.
--   * Only active <-> inactive. Approval and rejection stay with their own workflows. Any other transition is refused.
--   * The change is written to staff_profile_edit_audit with the from and to status and the reason (no personal data).
--   * On the certification lineage (identity_claims present) the function is NOT created: that lineage has its own
--     status workflow (set_member_status), which is the stronger implementation.
--   * It runs as the database owner (security definer), so the status guard in migration 120 accepts it. Clients cannot
--     bypass it: execute is granted to authenticated only, and it checks the caller itself.

do $outer$
begin
  if to_regclass('public.identity_claims') is not null then
    raise notice '121 skipped: the certification status workflow is present and is the stronger implementation.';
    return;
  end if;

  execute $fn$
create or replace function public.transition_profile_status(
  p_profile_id uuid,
  p_status text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $body$
declare
  v_from text;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if not public.is_admin_or_coordinator() then
    raise exception 'Not authorised to change account status.' using errcode = '42501';
  end if;
  if length(v_reason) < 3 or length(v_reason) > 500 then
    raise exception 'Give a reason for this status change (3 to 500 characters).' using errcode = 'P0001';
  end if;
  if p_profile_id = auth.uid() then
    raise exception 'You cannot change your own account status.' using errcode = '42501';
  end if;

  select status into v_from from public.profiles where id = p_profile_id for update;
  if not found then
    raise exception 'Profile not found.' using errcode = 'P0002';
  end if;

  if not ((v_from = 'active' and p_status = 'inactive') or (v_from = 'inactive' and p_status = 'active')) then
    raise exception 'That status transition is not allowed (% to %).', v_from, p_status using errcode = 'P0001';
  end if;

  insert into public.staff_profile_edit_audit (target_user_id, changed_by, source_table, changed_fields, redacted_changes)
  values (
    p_profile_id,
    auth.uid(),
    'profiles',
    array['status'],
    jsonb_build_object('status', jsonb_build_object('from', v_from, 'to', p_status), 'reason', v_reason)
  );

  update public.profiles set status = p_status where id = p_profile_id;
end;
$body$;
  $fn$;

  revoke all on function public.transition_profile_status(uuid, text, text) from public, anon;
  grant execute on function public.transition_profile_status(uuid, text, text) to authenticated;
end;
$outer$;
