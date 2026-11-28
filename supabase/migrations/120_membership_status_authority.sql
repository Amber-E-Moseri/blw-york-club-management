-- 120: membership status authority (forward-only).
--
-- Migration 028 exempted current_user in ('postgres', 'supabase_admin', 'service_role') from every profile check. That is
-- an unrestricted service-role bypass: a direct API call with the service key could change status, role or admin_role
-- without any approval workflow.
--
-- Lineage rule (owner directive, governing rule: keep the stronger approved guarantee): the certification lineage
-- (Preview) already enforces workflow-only status (migration 089) and refuses service_role in its own guard (migration
-- 090). Where identity_claims exists (certification lineage) this migration does NOT replace that guard.
--
-- Unified behaviour:
--   * postgres and supabase_admin (the database owners, under which the approved security-definer RPCs run) are exempt.
--   * service_role is refused explicitly. It is not a staff identity and has no approved direct write path to profiles.
--   * Account status is changed only by the approved workflow operations (see above). Direct status updates by staff are
--     refused; deactivation and reactivation use transition_profile_status (migration 121).
--   * Every other rule of migration 028 is unchanged.
--   * Approved status transitions remain the security-definer RPCs approve_pending_member() and reject_pending_member().

do $outer$
begin
  if to_regclass('public.identity_claims') is not null then
    raise notice '120 skipped: the certification status guard is present and is the stronger implementation.';
    return;
  end if;

  execute $guard$
create or replace function public.guard_profile_privileged_columns()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $body$
declare
  actor uuid := auth.uid();
  staff boolean;
  changed text[];
begin
  -- Database owners only: the approved workflow RPCs run as postgres (security definer).
  if current_user in ('postgres', 'supabase_admin') then
    return new;
  end if;

  -- Explicit refusal for the service key. It is not a staff identity and has no approved direct write path to profiles.
  if current_user = 'service_role' then
    raise exception 'The service role may not change protected profile fields directly; use the approved workflow.' using errcode = '42501';
  end if;

  staff := public.is_admin_or_coordinator();

  if new.role is distinct from old.role or new.admin_role is distinct from old.admin_role then
    if not public.is_coordinator() then
      raise exception 'Not authorised to change role or admin_role.' using errcode = '42501';
    end if;
  end if;

  -- Account status changes go only through approved workflow operations. Those run as the database owner (security
  -- definer): approve_pending_member, reject_pending_member and transition_profile_status (migration 121). Direct updates
  -- are refused for every other caller, staff included.
  if new.status is distinct from old.status then
    raise exception 'Account status changes go through the approved workflow.' using errcode = '42501';
  end if;

  if not staff then
    if actor is null or new.id <> actor then
      raise exception 'Not authorised to edit this profile.' using errcode = '42501';
    end if;

    if old.status not in ('pending', 'active') then
      raise exception 'Only pending or active accounts may edit ordinary profile fields.' using errcode = '42501';
    end if;

    changed := public.profile_edit_changed_fields(
      to_jsonb(old),
      to_jsonb(new),
      array['email', 'role', 'status', 'cell_id', 'admin_role', 'joined_at', 'person_id']
    );
    if coalesce(array_length(changed, 1), 0) > 0 then
      raise exception 'Not authorised to change protected profile fields: %', array_to_string(changed, ', ') using errcode = '42501';
    end if;
  end if;

  return new;
end;
$body$;
  $guard$;
end;
$outer$;
