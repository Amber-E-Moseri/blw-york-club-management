-- Preview reconciliation, trigger layer (05). Preview lineage only. Adds the candidate's trigger functions and the helpers they call that
-- Preview lacks, so settled decisions hold on Preview: contact-person linking (073), follow-up assignee guards (072, 081), profile field
-- mirroring (062) and the website role guards (047-059). Functions are copied from the candidate chain and keep its security mode.
SET check_function_bodies = on;

CREATE OR REPLACE FUNCTION public._mirror_profile_to_user_profiles()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.student_number is distinct from old.student_number or new.avatar_url is distinct from old.avatar_url then
    update public.user_profiles up
       set student_number = new.student_number,
           avatar_url = new.avatar_url
     where up.user_id = new.id
       and (up.student_number is distinct from new.student_number or up.avatar_url is distinct from new.avatar_url);
  end if;
  return new;
end;
$function$

;

CREATE OR REPLACE FUNCTION public._mirror_user_profile_to_profiles()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.student_number is distinct from old.student_number or new.avatar_url is distinct from old.avatar_url then
    update public.profiles p
       set student_number = new.student_number,
           avatar_url = new.avatar_url
     where p.id = new.user_id
       and (p.student_number is distinct from new.student_number or p.avatar_url is distinct from new.avatar_url);
  end if;
  return new;
end;
$function$

;

CREATE OR REPLACE FUNCTION public._web_guard_last_website_permission()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_remaining integer;
begin
  -- An UPDATE that keeps the same website key on the same role removes nothing.
  if tg_op = 'UPDATE' and old.permission_key like 'website.%'
     and new.role_id = old.role_id and new.permission_key = old.permission_key then
    return new;
  end if;
  if old.permission_key like 'website.%' then
    if current_setting('blw.retiring_role', true) is distinct from old.role_id::text then
      -- Serialise concurrent removals from the same role. Under READ COMMITTED two transactions that each remove a
      -- different key could otherwise both count the other's key as present and both commit, leaving zero. The row lock
      -- makes the second removal wait for the first to finish, then count again.
      perform 1 from public.admin_roles r where r.id = old.role_id for update;
      select count(*) into v_remaining
      from public.admin_role_permissions p
      where p.role_id = old.role_id
        and p.permission_key like 'website.%'
        and not (p.role_id = old.role_id and p.permission_key = old.permission_key);
      if v_remaining = 0 then
        raise exception 'A role needs at least one website permission. Retire the role instead.' using errcode = '22023';
      end if;
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$function$

;

CREATE OR REPLACE FUNCTION public._web_guard_website_rbac()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_role uuid;
begin
  if tg_table_name = 'admin_role_permissions' then
    if (tg_op <> 'INSERT' and old.permission_key like 'website.%') or (tg_op <> 'DELETE' and new.permission_key like 'website.%') then
      if not public.web_is_core_admin() then
        raise exception 'Only a core administrator can grant or revoke website permissions.' using errcode = '42501';
      end if;
    end if;
  else
    -- admin_role_assignments: any change to a role that carries a website key needs a core administrator.
    for v_role in select distinct x from unnest(array[
        case when tg_op <> 'INSERT' then old.role_id end,
        case when tg_op <> 'DELETE' then new.role_id end]) as x where x is not null loop
      if exists (select 1 from public.admin_role_permissions p where p.role_id = v_role and p.permission_key like 'website.%')
         and not public.web_is_core_admin() then
        raise exception 'Only a core administrator can assign or remove a website role.' using errcode = '42501';
      end if;
    end loop;
  end if;
  return coalesce(new, old);
end;
$function$

;

CREATE OR REPLACE FUNCTION public.assignments_guard_assignee_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if public.is_admin_or_coordinator() then
    return new;
  end if;
  if new.title is distinct from old.title
     or new.description is distinct from old.description
     or new.due_date is distinct from old.due_date
     or new.assigned_to is distinct from old.assigned_to
     or new.assigned_by is distinct from old.assigned_by then
    raise exception 'An assignee may change only the status of an assignment.' using errcode = '42501';
  end if;
  return new;
end;
$function$

;

CREATE OR REPLACE FUNCTION public.contact_follow_ups_guard_assignee()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_cell uuid;
begin
  if v_actor is null then
    return new;  -- service-role and migration writers
  end if;
  if public.is_admin_or_coordinator() or new.assigned_to = v_actor then
    return new;
  end if;
  select c.cell_id into v_cell from public.contacts c where c.id = new.contact_id;
  if v_cell is not null
    and exists (select 1 from public.cells k where k.id = v_cell and k.leader_id = v_actor)
    and exists (select 1 from public.profiles p where p.id = new.assigned_to and p.cell_id = v_cell and p.status = 'active')
  then
    return new;
  end if;
  raise exception 'follow-up may be assigned only to an active member of the contact''s cell' using errcode = '42501';
end;
$function$

;

CREATE OR REPLACE FUNCTION public.contacts_guard_follow_up_assignee()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
begin
  if new.follow_up_assignee is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.follow_up_assignee is not distinct from old.follow_up_assignee then
    return new;
  end if;
  if v_actor is null then
    return new;  -- service-role and migration writers; the functions above carry their own checks
  end if;
  if public.is_admin_or_coordinator() then
    return new;
  end if;
  if new.follow_up_assignee = v_actor then
    return new;
  end if;
  if new.cell_id is not null
    and exists (select 1 from public.cells k where k.id = new.cell_id and k.leader_id = v_actor)
    and exists (
      select 1 from public.profiles p
      where p.id = new.follow_up_assignee and p.cell_id = new.cell_id and p.status = 'active'
    )
  then
    return new;
  end if;
  raise exception 'follow-up may be assigned only to an active member of the contact''s cell' using errcode = '42501';
end;
$function$

;

CREATE OR REPLACE FUNCTION public.contacts_resolve_person()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_staff boolean;
  v_email text := nullif(btrim(new.email), '');
  v_person uuid;
begin
  -- Migration and service writers (no authenticated user) keep the person id they supply.
  if v_actor is null then
    return new;
  end if;

  v_staff := public.is_admin_or_coordinator();
  if not v_staff then
    if tg_op = 'UPDATE' and new.person_id is distinct from old.person_id then
      raise exception 'the person linked to a contact cannot be changed' using errcode = '42501';
    end if;
    -- A client-supplied person id is never trusted from a non-staff writer.
    if tg_op = 'INSERT' then
      new.person_id := null;
    end if;
  end if;

  if new.person_id is not null then
    return new;  -- staff supplied an explicit link
  end if;

  if v_email is not null then
    select p.id into v_person
    from public.people p
    where public.normalize_identity_email(p.email) = public.normalize_identity_email(v_email)
    limit 1;
  end if;

  if v_person is null then
    begin
      insert into public.people (full_name, email, phone)
      values (new.contact_name, v_email, nullif(btrim(new.contact_phone), ''))
      returning id into v_person;
    exception when unique_violation then
      -- A concurrent writer created the same person. Link to that record, never a second one.
      select p.id into v_person
      from public.people p
      where public.normalize_identity_email(p.email) = public.normalize_identity_email(v_email)
      limit 1;
    end;
  end if;

  new.person_id := v_person;
  return new;
end;
$function$

;

DROP TRIGGER IF EXISTS admin_role_permissions_website_guard ON public.admin_role_permissions;
CREATE TRIGGER admin_role_permissions_website_guard BEFORE INSERT OR DELETE OR UPDATE ON public.admin_role_permissions FOR EACH ROW EXECUTE FUNCTION _web_guard_website_rbac();

DROP TRIGGER IF EXISTS admin_role_assignments_website_guard ON public.admin_role_assignments;
CREATE TRIGGER admin_role_assignments_website_guard BEFORE INSERT OR DELETE OR UPDATE ON public.admin_role_assignments FOR EACH ROW EXECUTE FUNCTION _web_guard_website_rbac();

DROP TRIGGER IF EXISTS admin_role_permissions_last_website_guard ON public.admin_role_permissions;
CREATE TRIGGER admin_role_permissions_last_website_guard BEFORE DELETE OR UPDATE ON public.admin_role_permissions FOR EACH ROW EXECUTE FUNCTION _web_guard_last_website_permission();

DROP TRIGGER IF EXISTS profiles_mirror_shared_fields ON public.profiles;
CREATE TRIGGER profiles_mirror_shared_fields AFTER UPDATE OF student_number, avatar_url ON public.profiles FOR EACH ROW EXECUTE FUNCTION _mirror_profile_to_user_profiles();

DROP TRIGGER IF EXISTS user_profiles_mirror_shared_fields ON public.user_profiles;
CREATE TRIGGER user_profiles_mirror_shared_fields AFTER UPDATE OF student_number, avatar_url ON public.user_profiles FOR EACH ROW EXECUTE FUNCTION _mirror_user_profile_to_profiles();

DROP TRIGGER IF EXISTS assignments_guard_assignee_update ON public.assignments;
CREATE TRIGGER assignments_guard_assignee_update BEFORE UPDATE ON public.assignments FOR EACH ROW EXECUTE FUNCTION assignments_guard_assignee_update();

DROP TRIGGER IF EXISTS contacts_guard_follow_up_assignee ON public.contacts;
CREATE TRIGGER contacts_guard_follow_up_assignee BEFORE INSERT OR UPDATE OF follow_up_assignee ON public.contacts FOR EACH ROW EXECUTE FUNCTION contacts_guard_follow_up_assignee();

DROP TRIGGER IF EXISTS contact_follow_ups_guard_assignee ON public.contact_follow_ups;
CREATE TRIGGER contact_follow_ups_guard_assignee BEFORE INSERT ON public.contact_follow_ups FOR EACH ROW EXECUTE FUNCTION contact_follow_ups_guard_assignee();

DROP TRIGGER IF EXISTS contacts_resolve_person ON public.contacts;
CREATE TRIGGER contacts_resolve_person BEFORE INSERT OR UPDATE OF person_id ON public.contacts FOR EACH ROW EXECUTE FUNCTION contacts_resolve_person();

REVOKE ALL ON FUNCTION public._mirror_profile_to_user_profiles() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._mirror_user_profile_to_profiles() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._web_guard_last_website_permission() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._web_guard_website_rbac() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.assignments_guard_assignee_update() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.contact_follow_ups_guard_assignee() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.contacts_guard_follow_up_assignee() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.contacts_resolve_person() FROM PUBLIC, anon, authenticated, service_role;
