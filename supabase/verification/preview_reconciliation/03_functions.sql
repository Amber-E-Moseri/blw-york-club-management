-- Preview reconciliation, function layer (03). Preview lineage only. Apply order: 02, 01, 03, 04.
-- Excluded by the governing rules: transition_profile_status and admin_link_profile_to_person (Preview keeps
-- set_member_status and link_pending_profile_to_person, the stronger certification workflows); the five announcement
-- dispatch RPCs and meeting_attendance_normalise (open conflicts, awaiting owner decision).
-- agentA proposed_functions.sql
-- Applies to a Preview-lineage database (tested on agent_a_scratch). Target = candidate chain.
-- Grants are set explicitly from the candidate chain's has_function_privilege results.
-- Requires the candidate-only and additive objects listed in findings.md before MERGE items can run on the unified chain.
SET check_function_bodies = on;

-- ===== Outside the 41 names: dependencies of the ADD_TARGET_ONLY functions, plus owner-rule status and link workflows (candidate definitions, unchanged)
-- is_member_in_my_cell
CREATE OR REPLACE FUNCTION public.is_member_in_my_cell(p_member_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1
    from   public.profiles leader
    join   public.cells    c      on c.leader_id  = leader.id
    join   public.profiles member on member.cell_id = c.id
    where  leader.id     = auth.uid()
      and  leader.status = 'active'
      and  member.id     = p_member_id
      and  member.status = 'active'
  );
$function$;
REVOKE ALL ON FUNCTION public.is_member_in_my_cell(p_member_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_member_in_my_cell(p_member_id uuid) TO authenticated;

-- resolve_cell_member_user
CREATE OR REPLACE FUNCTION public.resolve_cell_member_user(p_member_key text, p_actor uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_id uuid;
  v_staff boolean;
begin
  select exists (
    select 1 from public.profiles a
    where a.id = p_actor and a.status = 'active' and a.role in ('admin', 'coordinator')
  ) into v_staff;

  select p.id into v_id
  from public.profiles p
  where p.status = 'active'
    and public.member_roster_key(p.id) = p_member_key
    and (
      v_staff
      or exists (select 1 from public.cells c where c.id = p.cell_id and c.leader_id = p_actor)
    )
  limit 1;
  return v_id;
end;
$function$;
REVOKE ALL ON FUNCTION public.resolve_cell_member_user(p_member_key text, p_actor uuid) FROM PUBLIC, anon, authenticated, service_role;

-- _resolve_contact_assignee
CREATE OR REPLACE FUNCTION public._resolve_contact_assignee(p_contact_id uuid, p_member_key text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_staff boolean;
  v_cell uuid;
  v_target uuid;
begin
  if v_actor is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  select exists (
    select 1 from public.profiles a
    where a.id = v_actor and a.status = 'active' and a.role in ('admin', 'coordinator')
  ) into v_staff;

  select c.cell_id into v_cell from public.contacts c where c.id = p_contact_id and c.archived = false;
  if not found then
    raise exception 'contact not found' using errcode = '42501';
  end if;

  if not v_staff and not exists (select 1 from public.cells k where k.id = v_cell and k.leader_id = v_actor) then
    raise exception 'not authorised to assign this contact' using errcode = '42501';
  end if;

  v_target := public.resolve_cell_member_user(p_member_key, v_actor);
  if v_target is null then
    raise exception 'member is not eligible for assignment' using errcode = 'P0002';
  end if;

  if not v_staff and not exists (
    select 1 from public.profiles p where p.id = v_target and p.cell_id = v_cell and p.status = 'active'
  ) then
    raise exception 'member is not in this contact''s cell' using errcode = 'P0002';
  end if;

  return v_target;
end;
$function$;
REVOKE ALL ON FUNCTION public._resolve_contact_assignee(p_contact_id uuid, p_member_key text) FROM PUBLIC, anon, authenticated, service_role;

-- ===== ADD_TARGET_ONLY (app-called, absent from Preview): candidate definitions
-- get_ror_streak
CREATE OR REPLACE FUNCTION public.get_ror_streak(p_member_id uuid, p_today text, p_month_year text)
 RETURNS TABLE(current_streak integer, longest_streak integer, monthly_completed integer, monthly_total integer, last_completed date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with
  -- Authorization gate: zero rows → unauthorized; one or more rows → permitted.
  auth_gate as (
    -- Own data — caller's profile must be active.
    select 1 as ok
    where  p_member_id = auth.uid()
      and  exists (
             select 1 from public.profiles
             where id = auth.uid() and status = 'active'
           )
    union all
    -- Devotional admin (is_devotional_admin already requires status='active').
    select 1
    where  public.is_devotional_admin()
    union all
    -- Cell leader of this member (is_member_in_my_cell now requires both active).
    select 1
    where  public.is_member_in_my_cell(p_member_id)
  ),
  distinct_dates as (
    select distinct viewed_date as d
    from   public.devotional_views
    where  member_id = p_member_id
  ),
  grps as (
    select d,
           d - (row_number() over (order by d))::int * interval '1 day' as grp
    from   distinct_dates
  ),
  streaks as (
    select grp,
           count(*)::int as len,
           min(d)        as first_date,
           max(d)        as last_date
    from   grps
    group  by grp
  ),
  current_calc as (
    select coalesce(
      (select len
       from   streaks
       where  last_date >= p_today::date - interval '1 day'
         and  last_date <= p_today::date
       order  by last_date desc
       limit  1), 0) as val
  ),
  longest_calc as (
    select coalesce(max(len), 0) as val from streaks
  ),
  last_done as (
    select max(d) as val from distinct_dates
  ),
  month_total as (
    select coalesce((
      select total_days
      from   public.monthly_devotionals
      where  to_char(make_date(year, month, 1), 'YYYY-MM') = p_month_year
      order  by created_at desc
      limit  1
    ), 0) as val
  ),
  month_completed as (
    select count(distinct dv.day_of_month)::int as val
    from   public.devotional_views   dv
    join   public.monthly_devotionals md on md.id = dv.devotional_id
    where  dv.member_id = p_member_id
      and  to_char(make_date(md.year, md.month, 1), 'YYYY-MM') = p_month_year
  )
  select
    current_calc.val,
    longest_calc.val,
    month_completed.val,
    month_total.val,
    last_done.val
  from current_calc, longest_calc, month_completed, month_total, last_done
  -- Gate: return empty result set when auth_gate produced no rows.
  where exists (select 1 from auth_gate);
$function$;
REVOKE ALL ON FUNCTION public.get_ror_streak(p_member_id uuid, p_today text, p_month_year text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_ror_streak(p_member_id uuid, p_today text, p_month_year text) TO authenticated;

-- get_cell_ror_progress
CREATE OR REPLACE FUNCTION public.get_cell_ror_progress(p_today text, p_month_year text)
 RETURNS TABLE(member_key text, member_id uuid, full_name text, cell_id uuid, cell_name text, current_streak integer, longest_streak integer, monthly_completed integer, monthly_total integer, last_completed date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    public.member_roster_key(m.id),
    -- The auth user id is returned to staff only, for the existing per-member streak detail. Leaders receive null.
    case when public.is_admin_or_coordinator() then m.id else null end,
    m.full_name,
    c.id,
    c.name,
    (s.current_streak)::int,
    (s.longest_streak)::int,
    (s.monthly_completed)::int,
    (s.monthly_total)::int,
    s.last_completed
  from   public.cells c
  join   public.profiles m on m.cell_id = c.id and m.status = 'active'
  cross  join lateral public.get_ror_streak(m.id, p_today, p_month_year) s
  where  c.leader_id = auth.uid()
    and  public.is_active_member()
  order  by m.full_name;
$function$;
REVOKE ALL ON FUNCTION public.get_cell_ror_progress(p_today text, p_month_year text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_cell_ror_progress(p_today text, p_month_year text) TO authenticated;

-- get_org_ror_progress
CREATE OR REPLACE FUNCTION public.get_org_ror_progress(p_today text, p_month_year text)
 RETURNS TABLE(member_id uuid, full_name text, cell_id uuid, cell_name text, current_streak integer, longest_streak integer, monthly_completed integer, monthly_total integer, last_completed date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    m.id,
    m.full_name,
    c.id,
    c.name,
    (s.current_streak)::int,
    (s.longest_streak)::int,
    (s.monthly_completed)::int,
    (s.monthly_total)::int,
    s.last_completed
  from   public.profiles m
  left   join public.cells c on c.id = m.cell_id
  cross  join lateral public.get_ror_streak(m.id, p_today, p_month_year) s
  where  m.role in ('member','cell_leader','admin','coordinator')
    and  public.is_devotional_admin()          -- coordinator or admin only
  order  by c.name nulls last, m.full_name;
$function$;
REVOKE ALL ON FUNCTION public.get_org_ror_progress(p_today text, p_month_year text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_org_ror_progress(p_today text, p_month_year text) TO authenticated;

-- get_cell_member_read_dates
CREATE OR REPLACE FUNCTION public.get_cell_member_read_dates(p_member_key text, p_devotional_id uuid)
 RETURNS TABLE(viewed_date date, day_of_month integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_target uuid;
begin
  if v_actor is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  v_target := public.resolve_cell_member_user(p_member_key, v_actor);
  if v_target is null then
    return;
  end if;
  return query
    select v.viewed_date, v.day_of_month
    from public.devotional_views v
    where v.member_id = v_target and v.devotional_id = p_devotional_id
    order by v.day_of_month;
end;
$function$;
REVOKE ALL ON FUNCTION public.get_cell_member_read_dates(p_member_key text, p_devotional_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_cell_member_read_dates(p_member_key text, p_devotional_id uuid) TO authenticated;

-- get_cell_member_profile
CREATE OR REPLACE FUNCTION public.get_cell_member_profile(p_member_key text)
 RETURNS TABLE(member_key text, full_name text, cell_id uuid, email text, phone text, bio text, avatar_url text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select v.member_key, v.full_name, v.cell_id, v.email, v.phone, v.bio, v.avatar_url
  from public.v_cell_member_directory v
  where v.member_key = p_member_key
$function$;
REVOKE ALL ON FUNCTION public.get_cell_member_profile(p_member_key text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_cell_member_profile(p_member_key text) TO authenticated;

-- list_cell_leaders
CREATE OR REPLACE FUNCTION public.list_cell_leaders()
 RETURNS TABLE(cell_id uuid, cell_name text, leader_name text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select c.id, c.name, p.full_name
  from public.cells c
  left join public.profiles p on p.id = c.leader_id and p.status = 'active'
  where public.is_active_member();
$function$;
REVOKE ALL ON FUNCTION public.list_cell_leaders() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_cell_leaders() TO authenticated;

-- reassign_contact_follow_up
CREATE OR REPLACE FUNCTION public.reassign_contact_follow_up(p_contact_id uuid, p_member_key text, p_notes text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_target uuid := public._resolve_contact_assignee(p_contact_id, p_member_key);
begin
  update public.contact_follow_ups
  set status = 'reassigned', updated_at = now()
  where contact_id = p_contact_id and status = 'active';

  insert into public.contact_follow_ups (contact_id, assigned_to, assigned_by, notes, status)
  values (p_contact_id, v_target, v_actor, p_notes, 'active');

  update public.contacts set follow_up_assignee = v_target where id = p_contact_id;

  insert into public.contact_audit_log (contact_id, action, changed_by, change_details, reason)
  values (p_contact_id, 'reassigned', v_actor, jsonb_build_object('assignee_member_key', p_member_key), p_notes);

  return p_member_key;
end;
$function$;
REVOKE ALL ON FUNCTION public.reassign_contact_follow_up(p_contact_id uuid, p_member_key text, p_notes text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reassign_contact_follow_up(p_contact_id uuid, p_member_key text, p_notes text) TO authenticated;

-- ===== ADOPT_TARGET: candidate definitions (grant tightening and, for resolve_audience and is_cell_leader_for_profile, the body)
-- resolve_audience
CREATE OR REPLACE FUNCTION public.resolve_audience(p_spec_id uuid)
 RETURNS TABLE(profile_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- Only staff and the dispatch service may expand an audience. An ordinary, pending or rejected account must not be
  -- able to enumerate the people an audience contains. (The original 059 body allowed any authenticated caller.)
  if auth.role() is distinct from 'service_role' and not public.is_admin_or_coordinator() then
    raise exception 'Only a coordinator or administrator can resolve an audience.' using errcode = '42501';
  end if;
  return query
    select p.id
    from public.profiles p
    join public.audience_specs s on s.id = p_spec_id
    where p.status = 'active'
      and (
        s.mode = 'all'
        or (s.mode = 'cells'        and p.cell_id = any(s.cell_ids))
        or (s.mode = 'explicit'     and p.id = any(s.profile_ids))
        or (s.mode = 'saved_groups' and exists (
              select 1
              from public.saved_group_members sgm
              join public.saved_groups sg on sg.id = sgm.group_id
              where sgm.profile_id = p.id
                and sgm.group_id = any(s.group_ids)
                and sg.is_active = true
            ))
      );
end;
$function$;
REVOKE ALL ON FUNCTION public.resolve_audience(p_spec_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.resolve_audience(p_spec_id uuid) TO authenticated, service_role;

-- is_cell_leader_for_profile
CREATE OR REPLACE FUNCTION public.is_cell_leader_for_profile(target_user_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select public.is_active_member() and exists (
    select 1
    from public.profiles t
    where t.id = target_user_id
      and t.status not in ('pending', 'rejected')
      and public.is_cell_leader_of(t.cell_id)
  )
$function$;
REVOKE ALL ON FUNCTION public.is_cell_leader_for_profile(target_user_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_cell_leader_for_profile(target_user_id uuid) TO authenticated;

-- _web_check_event_publication
CREATE OR REPLACE FUNCTION public._web_check_event_publication()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_audience text;
begin
  if new.is_public then
    -- Adapted to the remediation schema: events have audience 'all' or 'meeting' (038). No audience_spec_id exists here.
    select e.audience into v_audience from public.events e where e.id = new.event_id;
    if v_audience is distinct from 'all' then
      raise exception 'Only an event open to everyone can be published on the website.' using errcode = '22023';
    end if;
  end if;
  return new;
end;
$function$;
REVOKE ALL ON FUNCTION public._web_check_event_publication() FROM PUBLIC, anon, authenticated, service_role;

-- _web_refuse_audit_mutation
CREATE OR REPLACE FUNCTION public._web_refuse_audit_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  raise exception 'Website audit records cannot be changed or removed.' using errcode = '42501';
end;
$function$;
REVOKE ALL ON FUNCTION public._web_refuse_audit_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- is_bsc_leader_for_logger
CREATE OR REPLACE FUNCTION public.is_bsc_leader_for_logger(p_logged_by uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select public.is_active_member() and exists (
    select 1
    from public.profiles logger
    join public.bscs b on b.id = logger.bsc_id
    where logger.id = p_logged_by
      and b.leader_id = auth.uid()
  );
$function$;
REVOKE ALL ON FUNCTION public.is_bsc_leader_for_logger(p_logged_by uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_bsc_leader_for_logger(p_logged_by uuid) TO authenticated;

-- is_cell_leader_of_user
CREATE OR REPLACE FUNCTION public.is_cell_leader_of_user(p_user_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.profiles p
    where p.id = p_user_id and public.is_cell_leader_of(p.cell_id)
  )
$function$;
REVOKE ALL ON FUNCTION public.is_cell_leader_of_user(p_user_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_cell_leader_of_user(p_user_id uuid) TO authenticated;

-- member_roster_key
CREATE OR REPLACE FUNCTION public.member_roster_key(p_user_id uuid)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select encode(sha256(convert_to('roster-v1:' || p_user_id::text, 'UTF8')), 'hex')
$function$;
REVOKE ALL ON FUNCTION public.member_roster_key(p_user_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.member_roster_key(p_user_id uuid) TO authenticated;

-- web_is_core_admin
CREATE OR REPLACE FUNCTION public.web_is_core_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.status = 'active' and p.role = 'admin'
  )
$function$;
REVOKE ALL ON FUNCTION public.web_is_core_admin() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.web_is_core_admin() TO authenticated;

-- ===== MERGE (hand-written): keeps the stronger guarantee of both lineages
-- find_person_by_email: candidate grants (authenticated) kept so active members can log contacts;
-- lookup refused to anon, pending and rejected accounts. Stays SECURITY INVOKER so people RLS still applies.
CREATE OR REPLACE FUNCTION public.find_person_by_email(p_email text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.role() is distinct from 'service_role' and not public.is_active_member() then
    raise exception 'Not authorised to look up people by email.' using errcode = '42501';
  end if;
  return (
    select p.id
    from public.people p
    where public.normalize_identity_email(p_email) is not null
      and public.normalize_identity_email(p.email) = public.normalize_identity_email(p_email)
    limit 1
  );
end;
$function$;
REVOKE ALL ON FUNCTION public.find_person_by_email(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.find_person_by_email(text) TO authenticated, service_role;

-- guard_profile_bsc_assignment: candidate's core-admin path kept (app assignMemberToBsc writes profiles.bsc_id directly);
-- Preview's cell-change refusal added; service_role loses its unconditional exemption (owner rule: no service-role bypass).
CREATE OR REPLACE FUNCTION public.guard_profile_bsc_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  -- Database owner only. The service role is not exempt.
  if current_user in ('postgres', 'supabase_admin') then
    return new;
  end if;
  if new.bsc_id is distinct from old.bsc_id then
    if not public.is_core_admin() then
      raise exception 'Not authorised to change BSC membership.' using errcode = '42501';
    end if;
  end if;
  if new.cell_id is distinct from old.cell_id and old.bsc_id is not null then
    raise exception 'Remove the member from their BSC before changing their cell.' using errcode = 'P0001';
  end if;
  return new;
end;
$function$;

-- guard_profile_privileged_columns: candidate body (service_role refused, no bypass) plus Preview's rule that
-- staff roles are assigned only to active accounts.
CREATE OR REPLACE FUNCTION public.guard_profile_privileged_columns()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
    -- Preview rule: staff roles can be assigned only to active accounts.
    if (new.role in ('admin', 'coordinator', 'cell_leader') or new.admin_role is not null)
       and new.status is distinct from 'active' then
      raise exception 'Staff roles can be assigned only to active accounts.' using errcode = '42501';
    end if;
  end if;

  -- Account status changes go only through approved workflow operations (approve_pending_member, reject_pending_member,
  -- transition_profile_status), which run as the database owner. Direct updates are refused for every other caller.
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
$function$;

-- respond_to_meeting_invitation: candidate visibility gate (published meetings only) kept; self-responses are recorded
-- as invited_via 'self' (Preview column, needed by set_meeting_audience's own-invitee accounting); authenticated only.
CREATE OR REPLACE FUNCTION public.respond_to_meeting_invitation(p_meeting_id uuid, p_response text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_name text;
  v_rows integer;
begin
  if auth.uid() is null or not public.is_active_member() then
    raise exception 'Not authorised to respond to this meeting.' using errcode = '42501';
  end if;
  if p_response not in ('confirmed', 'excused') then
    raise exception 'Response must be confirmed or excused.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.meetings m
    where m.id = p_meeting_id
      and m.published_at is not null
      and (
        m.visibility = 'public'
        or (m.visibility = 'leaders' and (public.is_admin_or_coordinator() or public.is_cell_leader_of(m.cell_id)))
        or (m.visibility = 'cell' and exists (
          select 1 from public.profiles p where p.id = auth.uid() and p.cell_id = m.cell_id
        ))
        or exists (
          select 1 from public.meeting_attendances ma
          where ma.meeting_id = m.id and ma.user_id = auth.uid()
        )
      )
  ) then
    raise exception 'Meeting not found.' using errcode = 'P0002';
  end if;

  select coalesce(nullif(btrim(full_name), ''), email, 'Member')
    into v_name from public.profiles where id = auth.uid();

  insert into public.meeting_attendances
    (meeting_id, user_id, user_name, attendance_status, invited_via, confirmed_at)
  values (p_meeting_id, auth.uid(), v_name, p_response, 'self', now())
  on conflict (meeting_id, user_id) do update
    set attendance_status = excluded.attendance_status,
        confirmed_at = excluded.confirmed_at
    where public.meeting_attendances.attendance_status in ('invited', 'confirmed', 'excused');
  get diagnostics v_rows = row_count;
  if v_rows = 0 then
    raise exception 'Attendance has already been recorded by an organiser.' using errcode = '23514';
  end if;
  return p_response;
end;
$function$;
REVOKE ALL ON FUNCTION public.respond_to_meeting_invitation(uuid, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.respond_to_meeting_invitation(uuid, text) TO authenticated;



-- ===== is_meeting_manager (flagged by Agent B; settled rule: leadership by cells.leader_id assignment, never the role label)
CREATE OR REPLACE FUNCTION public.is_meeting_manager(p_meeting_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
  select public.is_active_member() and (
    public.is_admin_or_coordinator()
    or exists (
      select 1
      from public.meetings m
      where m.id = p_meeting_id
        and public.is_cell_leader_of(m.cell_id)
    )
  )
$function$;
REVOKE ALL ON FUNCTION public.is_meeting_manager(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_meeting_manager(uuid) TO authenticated;
