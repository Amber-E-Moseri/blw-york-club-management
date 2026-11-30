-- 119: signup never links an account to a person by email (forward-only).
--
-- Migration 019 linked a new signup to any existing person with the same normalised email. That is an automatic
-- account-to-person link based on a matching email address alone, which is prohibited.
--
-- Lineage rule (owner directive, governing rule: keep the stronger approved guarantee):
--   * On the certification lineage (Preview), identity_claims exists. Its handle_new_user already refuses the email link
--     and records the match for staff review through the approved identity-claim workflow. That is stronger and more
--     complete, so this migration does NOT replace it there.
--   * On the unified lineage (Production and the candidate chain), identity_claims does not exist. This migration applies
--     the same no-link rule and adds the explicit administrative link.
--
-- Unified behaviour:
--   * A signup whose email matches no person gets a new person record, as before.
--   * A signup whose email matches an existing person gets NO link (person_id stays null). No duplicate is created and
--     nothing is merged. A coordinator links the account explicitly through admin_link_profile_to_person(), after
--     verification.
--   * Existing profiles are not touched. An existing person_id is never overwritten by a signup.

do $outer$
begin
  if to_regclass('public.identity_claims') is not null then
    raise notice '119 skipped: the certification identity-claim workflow is present and is the stronger implementation.';
    return;
  end if;

  execute $handle$
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $body$
declare
  profile_name text := coalesce(nullif(new.raw_user_meta_data->>'full_name', ''), split_part(new.email, '@', 1));
  v_person_id uuid;
begin
  -- An email match is never a link. Only an email with no person on file gets a new person record.
  if not exists (
    select 1 from public.people p
    where public.normalize_identity_email(p.email) = public.normalize_identity_email(new.email)
  ) then
    insert into public.people (full_name, email)
    values (profile_name, new.email)
    returning id into v_person_id;
  end if;

  insert into public.profiles (
    id, email, full_name, role, status, student_number, avatar_url, joined_at, person_id
  )
  values (
    new.id,
    new.email,
    profile_name,
    'member',
    'pending',
    new.raw_user_meta_data->>'student_number',
    new.raw_user_meta_data->>'avatar_url',
    new.created_at,
    v_person_id
  )
  on conflict (id) do update set
    email = excluded.email,
    full_name = coalesce(excluded.full_name, profiles.full_name),
    student_number = coalesce(excluded.student_number, profiles.student_number),
    avatar_url = coalesce(excluded.avatar_url, profiles.avatar_url),
    person_id = coalesce(profiles.person_id, excluded.person_id),
    updated_at = now();

  return new;
end;
$body$;
  $handle$;

  -- Explicit administrative link, after identity verification. Coordinators only. It refuses to re-point a profile that
  -- is already linked to a different person, and refuses a person already linked to another account.
  execute $link$
create or replace function public.admin_link_profile_to_person(p_profile_id uuid, p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $body$
begin
  if not public.is_coordinator() then
    raise exception 'Not authorised to link identities.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.people where id = p_person_id) then
    raise exception 'Person not found.' using errcode = 'P0002';
  end if;
  if exists (
    select 1 from public.profiles
    where id = p_profile_id and person_id is not null and person_id <> p_person_id
  ) then
    raise exception 'Profile is already linked to a different person.' using errcode = '23505';
  end if;
  if exists (select 1 from public.profiles where person_id = p_person_id and id <> p_profile_id) then
    raise exception 'Person is already linked to another account.' using errcode = '23505';
  end if;
  update public.profiles set person_id = p_person_id where id = p_profile_id;
  if not found then
    raise exception 'Profile not found.' using errcode = 'P0002';
  end if;
end;
$body$;
  $link$;

  revoke all on function public.admin_link_profile_to_person(uuid, uuid) from public, anon;
  grant execute on function public.admin_link_profile_to_person(uuid, uuid) to authenticated;
end;
$outer$;
