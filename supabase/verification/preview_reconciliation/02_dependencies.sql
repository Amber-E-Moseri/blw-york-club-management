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
$function$
;
;
CREATE OR REPLACE FUNCTION public._web_refuse_audit_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  raise exception 'Website audit records cannot be changed or removed.' using errcode = '42501';
end;
$function$
;
;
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
$function$
;
;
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
$function$
;
;
CREATE OR REPLACE FUNCTION public.member_roster_key(p_user_id uuid)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select encode(sha256(convert_to('roster-v1:' || p_user_id::text, 'UTF8')), 'hex')
$function$
;
;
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
$function$
;
;
