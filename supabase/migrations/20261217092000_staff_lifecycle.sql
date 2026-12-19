-- ============================================================================
-- TableVue · Migration 0007as · Staff lifecycle: create, deactivate, owner hand-over, notice gate
-- Target: Supabase, PostgreSQL 15+. Runs after 0007ar. Idempotent.
--
-- Umair (17-18 Dec): only the org owner creates staff (full name, email, optional phone, role at
-- creation); two account-setup paths (email invite, or in-person hand-over with a one-time temporary
-- password and a forced change); managers keep staff.assign for existing staff.
-- Tariq (17 Dec): minimal data (display name, email in auth only, optional phone with a stated purpose,
-- never ID/DOB/nationality/address/photo); phone closed to client SELECT; contact only via an audited
-- reveal with a reason; hosts never see colleagues' contact data; no directory export; deactivation
-- cuts access in the database at once; the org always keeps an active owner; owner hand-over is
-- two-step (nominate, then the nominee accepts), with a logged service-only emergency path.
--
-- The auth account is created by the staff-invite Edge Function (service role), which calls
-- public.can_create_staff as the caller first, then app.provision_staff. Neither path sets, stores or
-- logs a password. Retention and erasure are 0007at.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Staff profile columns (no new personal data beyond an optional phone with a purpose)
-- ---------------------------------------------------------------------------
alter table public.staff_profiles
  add column if not exists phone_e164            text,
  add column if not exists phone_purpose         text,
  add column if not exists created_by            uuid,
  add column if not exists deactivated_by        uuid,
  add column if not exists must_change_password  boolean not null default false;
alter table public.staff_profiles drop constraint if exists staff_phone_e164_ck;
alter table public.staff_profiles add constraint staff_phone_e164_ck
  check (phone_e164 is null or phone_e164 ~ '^\+[1-9][0-9]{7,14}$');
alter table public.staff_profiles drop constraint if exists staff_phone_purpose_ck;
alter table public.staff_profiles add constraint staff_phone_purpose_ck
  check ((phone_e164 is null and phone_purpose is null)
      or (phone_e164 is not null and phone_purpose in ('shift_contact','emergency_callout')));
alter table public.staff_profiles add column if not exists phone_last4 text
  generated always as (right(phone_e164, 4)) stored;

-- Clients never write staff profiles directly (all writes go through the RPCs below), and read only
-- the non-contact columns. Phone (even the last 4) comes from list_staff / reveal_staff_contact.
revoke insert, update, delete on public.staff_profiles from anon, authenticated;
revoke select on public.staff_profiles from anon, authenticated;
grant select (id, org_id, user_id, display_name, org_role, is_active, deactivated_at, created_at,
              must_change_password) on public.staff_profiles to authenticated;
drop policy if exists staff_owner_write on public.staff_profiles;

-- Arabic label for custom roles (the picker shows AR when present, else EN). Same hygiene rule.
alter table public.restaurant_roles add column if not exists display_name_ar text;
alter table public.restaurant_roles drop constraint if exists restaurant_roles_label_ar_ck;
alter table public.restaurant_roles add constraint restaurant_roles_label_ar_ck
  check (display_name_ar is null or (length(btrim(display_name_ar)) between 1 and 60
         and (is_system or not app.role_label_is_reserved(display_name_ar))));

-- ---------------------------------------------------------------------------
-- 2. Staff privacy notice (bilingual, versioned) and the readiness gate
-- ---------------------------------------------------------------------------
-- Tariq (18 Dec): the version is a catalogue key (e.g. staff_notice.PENDING_COUNSEL_v0, staff_notice.v1).
-- The notice in force is the most recently published one; publishing a new key re-prompts everyone.
create table if not exists public.staff_notice_versions (
  version       text primary key check (version ~ '^staff_notice\.[A-Za-z0-9_]{1,60}$'),
  body_en       text not null check (length(btrim(body_en)) > 0),
  body_ar       text not null check (length(btrim(body_ar)) > 0),
  published_at  timestamptz
);
create table if not exists public.staff_notice_acceptances (
  staff_id     uuid not null references public.staff_profiles (id) on delete cascade,
  version      text not null references public.staff_notice_versions (version),
  lang         text not null check (lang in ('en','ar')),
  accepted_at  timestamptz not null default now(),
  primary key (staff_id, version)
);
create or replace trigger staff_notice_acceptances_append_only
  before update on public.staff_notice_acceptances
  for each row execute function app.forbid_change();
alter table public.staff_notice_versions enable row level security;
alter table public.staff_notice_acceptances enable row level security;
revoke all on public.staff_notice_versions, public.staff_notice_acceptances from anon, authenticated;
grant select on public.staff_notice_versions, public.staff_notice_acceptances to authenticated;
drop policy if exists staff_notice_versions_select on public.staff_notice_versions;
create policy staff_notice_versions_select on public.staff_notice_versions for select to authenticated
  using (published_at is not null);
drop policy if exists staff_notice_acceptances_select on public.staff_notice_acceptances;
create policy staff_notice_acceptances_select on public.staff_notice_acceptances for select to authenticated
  using (staff_id in (select app.my_staff_ids()));

insert into public.legal_gates (gate, description) values
 ('staff_privacy_notice_wording', 'Counsel has approved the staff privacy notice wording (EN and AR) shown at first login')
on conflict (gate) do nothing;

-- The notice in force: the newest published version, once counsel's gate is open. None = no gate yet.
create or replace function app.current_staff_notice_version() returns text
language sql stable security definer set search_path = '' as $$
  select version from public.staff_notice_versions
   where published_at is not null and published_at <= now()
     and app.legal_gate_open('staff_privacy_notice_wording')
   order by published_at desc, version desc limit 1
$$;

-- Umair (18 Dec): staff who joined before the notice in force was published keep access for 7 days
-- from publication; anyone created after it is blocked until they accept. Null = no deadline applies
-- (no notice in force, or already accepted); a past timestamp = blocked now.
create or replace function app.staff_notice_due_by(p_staff_id uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select case when s.created_at < v.published_at then v.published_at + interval '7 days'
              else s.created_at end
    from public.staff_profiles s, public.staff_notice_versions v
   where s.id = p_staff_id and v.version = app.current_staff_notice_version()
     and not exists (select 1 from public.staff_notice_acceptances a
                      where a.staff_id = s.id and a.version = v.version)
$$;

-- A staff profile may act only when active, past any forced password change, and (once a notice is in
-- force) after accepting it or within the grace period. Every access helper below uses this, so the
-- cut-off needs no Edge Function.
create or replace function app.staff_ready(p_staff_id uuid, p_active boolean, p_must_change boolean)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_active and not p_must_change
     and coalesce(app.staff_notice_due_by(p_staff_id) > now(), true)
$$;

create or replace function app.owned_org_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from public.staff_profiles
   where user_id = (select auth.uid()) and org_role = 'owner'
     and app.staff_ready(id, is_active, must_change_password)
$$;

create or replace function app.member_org_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from public.staff_profiles
   where user_id = (select auth.uid()) and app.staff_ready(id, is_active, must_change_password)
$$;

create or replace function app.accessible_restaurant_ids(p_min text default 'host')
returns setof uuid language sql stable security definer set search_path = '' as $$
  select r.id
  from public.restaurants r
  join public.staff_profiles s
    on s.org_id = r.org_id and s.user_id = (select auth.uid())
   and app.staff_ready(s.id, s.is_active, s.must_change_password)
  where s.org_role = 'owner'
  union
  select a.restaurant_id
  from public.staff_restaurant_access a
  join public.staff_profiles s
    on s.id = a.staff_id and s.org_id = a.org_id and s.user_id = (select auth.uid())
   and app.staff_ready(s.id, s.is_active, s.must_change_password)
  join public.restaurant_roles rr
    on rr.restaurant_id = a.restaurant_id and rr.role_key = a.role
  where (case when rr.is_system and rr.role_key = 'manager' then 2 else 1 end) >= app.role_rank(p_min)
$$;

create or replace function app.user_has_permission(p_user uuid, p_restaurant uuid, p_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user is not null and p_restaurant is not null and (
    exists (select 1 from public.staff_profiles s join public.restaurants r on r.org_id = s.org_id
             where s.user_id = p_user and s.org_role = 'owner' and r.id = p_restaurant
               and app.staff_ready(s.id, s.is_active, s.must_change_password)
               and exists (select 1 from public.permission_keys k where k.key = p_key))
    or exists (select 1 from public.staff_restaurant_access a
                 join public.staff_profiles s on s.id = a.staff_id and s.org_id = a.org_id
                 join public.restaurant_role_permissions p
                   on p.restaurant_id = a.restaurant_id and p.role_key = a.role and p.permission_key = p_key
                where s.user_id = p_user and a.restaurant_id = p_restaurant
                  and app.staff_ready(s.id, s.is_active, s.must_change_password)))
$$;

create or replace function app.permitted_restaurant_ids(p_key text)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select r.id
    from public.restaurants r
    join public.staff_profiles s on s.org_id = r.org_id and s.user_id = (select auth.uid())
   where s.org_role = 'owner' and app.staff_ready(s.id, s.is_active, s.must_change_password)
     and exists (select 1 from public.permission_keys k where k.key = p_key)
  union
  select a.restaurant_id
    from public.staff_restaurant_access a
    join public.staff_profiles s on s.id = a.staff_id and s.org_id = a.org_id and s.user_id = (select auth.uid())
    join public.restaurant_role_permissions p
      on p.restaurant_id = a.restaurant_id and p.role_key = a.role and p.permission_key = p_key
   where app.staff_ready(s.id, s.is_active, s.must_change_password)
$$;

-- ---------------------------------------------------------------------------
-- 3. Invariants on staff_profiles (cover every writer, service included)
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER on purpose: current_user is then the role that issued the UPDATE (the table owner
-- inside our SECURITY DEFINER RPCs; 'authenticated'/'anon' for a direct client write).
-- Rami (18 Dec, Low): the tv.owner_change flag alone is not trusted, since a client could set it; a
-- client role is refused even with the flag, so a future grant or RPC cannot reopen self-promotion.
create or replace function app.staff_profiles_guard() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if (new.id, new.org_id) is distinct from (old.id, old.org_id) then
      raise exception 'staff_identity_immutable' using errcode = '42501';
    end if;
    -- Owner status changes only through the hand-over RPCs or the service emergency path.
    if new.org_role is distinct from old.org_role
       and (coalesce(current_setting('tv.owner_change', true), '') <> 'on'
            or current_user::text in ('authenticated', 'anon')) then
      raise exception 'owner_change_via_handover_only' using errcode = '42501';
    end if;
  end if;
  return coalesce(new, old);
end $$;

-- The org always keeps at least one active owner (checked after the statement's row changes).
create or replace function app.staff_keep_an_owner() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_org uuid := coalesce(new.org_id, old.org_id);
begin
  if old.org_role = 'owner' and old.is_active
     and (tg_op = 'DELETE' or new.org_role <> 'owner' or not new.is_active)
     and not exists (select 1 from public.staff_profiles
                      where org_id = v_org and org_role = 'owner' and is_active)
     and exists (select 1 from public.organizations where id = v_org) then
    raise exception 'last_owner' using errcode = '42501';
  end if;
  return null;
end $$;

create or replace trigger staff_profiles_guard before update or delete on public.staff_profiles
  for each row execute function app.staff_profiles_guard();
create or replace trigger staff_keep_an_owner after update or delete on public.staff_profiles
  for each row execute function app.staff_keep_an_owner();

-- ---------------------------------------------------------------------------
-- 4. Content-free audit helper (ids, keys and flags only)
-- ---------------------------------------------------------------------------
create or replace function app.audit_staff_event(p_org uuid, p_restaurant uuid, p_row_key text,
                                                 p_action text, p_changes jsonb)
returns void language sql security definer set search_path = '' as $$
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (p_org, p_restaurant, 'staff_profiles', p_row_key, p_action, p_changes, (select auth.uid()))
$$;
revoke all on function app.audit_staff_event(uuid, uuid, text, text, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Create (owner only). The Edge Function calls can_create_staff as the caller BEFORE creating the
--    auth account, then provision_staff as the service with the verified caller id.
-- ---------------------------------------------------------------------------
create or replace function app.user_is_org_owner(p_user uuid, p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_profiles s
                  where s.user_id = p_user and s.org_id = p_org and s.org_role = 'owner'
                    and app.staff_ready(s.id, s.is_active, s.must_change_password))
$$;
revoke all on function app.user_is_org_owner(uuid, uuid) from public, anon, authenticated;

create or replace function app.check_staff_create(p_actor uuid, p_restaurant_id uuid, p_role text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare v_org uuid;
begin
  select org_id into v_org from public.restaurants where id = p_restaurant_id;
  if v_org is null or not app.user_is_org_owner(p_actor, v_org) then
    raise exception 'not_owner' using errcode = '42501';
  end if;
  if not exists (select 1 from public.restaurant_roles where restaurant_id = p_restaurant_id and role_key = p_role) then
    raise exception 'role_not_allowed' using errcode = '22023';
  end if;
  if (select count(*) from public.staff_profiles where org_id = v_org and created_at > now() - interval '24 hours') >= 50 then
    raise exception 'rate_limited' using errcode = '54000';
  end if;
  return v_org;
end $$;
revoke all on function app.check_staff_create(uuid, uuid, text) from public, anon, authenticated;

create or replace function public.can_create_staff(p_restaurant_id uuid, p_role text) returns void
language plpgsql stable security definer set search_path = '' as $$
begin perform app.check_staff_create((select auth.uid()), p_restaurant_id, p_role); end $$;

-- p_user_id: the auth account the Edge Function created (invite) or found (same person, other org).
create or replace function app.provision_staff(p_actor uuid, p_user_id uuid, p_restaurant_id uuid,
    p_full_name text, p_phone_e164 text, p_phone_purpose text, p_role text, p_handover boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_actor_staff uuid; v_id uuid; v_name text := btrim(coalesce(p_full_name, ''));
begin
  if not app.is_service() then raise exception 'service_only' using errcode = '42501'; end if;
  v_org := app.check_staff_create(p_actor, p_restaurant_id, p_role);
  if length(v_name) not between 1 and 80 then raise exception 'invalid_name' using errcode = '22023'; end if;
  if p_phone_e164 is not null and p_phone_e164 !~ '^\+[1-9][0-9]{7,14}$' then
    raise exception 'invalid_phone' using errcode = '22023';
  end if;
  if p_phone_e164 is not null and coalesce(p_phone_purpose, '') not in ('shift_contact','emergency_callout') then
    raise exception 'phone_purpose_required' using errcode = '22023';
  end if;
  if exists (select 1 from public.staff_profiles where user_id = p_user_id and org_id = v_org) then
    raise exception 'duplicate_email' using errcode = '23505';
  end if;
  select id into v_actor_staff from public.staff_profiles where user_id = p_actor and org_id = v_org;
  insert into public.staff_profiles (org_id, user_id, display_name, org_role, phone_e164, phone_purpose,
                                     created_by, must_change_password)
  values (v_org, p_user_id, v_name, 'member', p_phone_e164,
          case when p_phone_e164 is null then null else p_phone_purpose end, v_actor_staff, coalesce(p_handover, false))
  returning id into v_id;
  insert into public.staff_restaurant_access (staff_id, restaurant_id, org_id, role)
  values (v_id, p_restaurant_id, v_org, p_role);
  perform app.audit_staff_event(v_org, p_restaurant_id, v_id::text, 'INSERT',
    jsonb_build_object('event', 'staff_created', 'by_staff', v_actor_staff, 'role', p_role,
                       'mode', case when p_handover then 'handover' else 'invite' end,
                       'has_phone', p_phone_e164 is not null,
                       'phone_len', coalesce(length(p_phone_e164), 0)));
  return v_id;
end $$;
revoke all on function app.provision_staff(uuid, uuid, uuid, text, text, text, text, boolean) from public, anon, authenticated;
grant execute on function app.provision_staff(uuid, uuid, uuid, text, text, text, text, boolean) to service_role;

-- After the hand-over user sets their own password (complete-first-login, service role).
create or replace function app.complete_first_login(p_user_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int := 0; r record;
begin
  if not app.is_service() then raise exception 'service_only' using errcode = '42501'; end if;
  for r in select id, org_id from public.staff_profiles where user_id = p_user_id and must_change_password loop
    update public.staff_profiles set must_change_password = false where id = r.id;
    perform app.audit_staff_event(r.org_id, null, r.id::text, 'UPDATE', '{"event":"password_changed_first_login"}');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke all on function app.complete_first_login(uuid) from public, anon, authenticated;
grant execute on function app.complete_first_login(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 6. Deactivate / reactivate. Deactivation cuts access in the database at once (staff_ready) and
--    removes every assignment; the Edge Function additionally revokes sessions.
-- ---------------------------------------------------------------------------
create or replace function public.deactivate_staff(p_staff_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.staff_profiles; v_me uuid; a record;
begin
  select * into s from public.staff_profiles where id = p_staff_id;
  if s.id is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  select id into v_me from public.staff_profiles where user_id = (select auth.uid()) and org_id = s.org_id;
  if v_me = s.id then raise exception 'cannot_deactivate_self' using errcode = '42501'; end if;
  if not app.is_org_owner(s.org_id) then
    -- staff.assign holders: never an owner, and only staff whose every role they could hand out.
    if s.org_role = 'owner' or not exists (select 1 from public.staff_restaurant_access where staff_id = s.id) then
      raise exception 'cannot_deactivate' using errcode = '42501';
    end if;
    for a in select restaurant_id, role from public.staff_restaurant_access where staff_id = s.id loop
      if not app.can_assign_role(a.restaurant_id, a.role) then
        raise exception 'cannot_deactivate' using errcode = '42501';
      end if;
    end loop;
  end if;
  if not s.is_active then return; end if;
  delete from public.staff_restaurant_access where staff_id = s.id;
  update public.staff_profiles set is_active = false, deactivated_at = now(), deactivated_by = v_me where id = s.id;
  perform app.audit_staff_event(s.org_id, null, s.id::text, 'UPDATE',
    jsonb_build_object('event', 'staff_deactivated', 'by_staff', v_me));
end $$;

create or replace function public.reactivate_staff(p_staff_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.staff_profiles;
begin
  select * into s from public.staff_profiles where id = p_staff_id;
  if s.id is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  if not app.is_org_owner(s.org_id) then raise exception 'not_owner' using errcode = '42501'; end if;
  if s.is_active then return; end if;
  -- No assignments come back: the owner assigns a role again.
  update public.staff_profiles set is_active = true, deactivated_at = null, deactivated_by = null where id = s.id;
  perform app.audit_staff_event(s.org_id, null, s.id::text, 'UPDATE', '{"event":"staff_reactivated"}');
end $$;

-- ---------------------------------------------------------------------------
-- 7. Visibility: a staff list without contact data; contact only via an audited reveal.
-- ---------------------------------------------------------------------------
create or replace function public.list_staff(p_restaurant_id uuid)
returns table (staff_id uuid, display_name text, role text, is_active boolean, phone_last4 text)
language sql stable security definer set search_path = '' as $$
  select s.id, s.display_name, a.role, s.is_active,
         case when app.has_permission(p_restaurant_id, 'staff.assign') then s.phone_last4 end
    from public.staff_restaurant_access a join public.staff_profiles s on s.id = a.staff_id
   where a.restaurant_id = p_restaurant_id and app.has_permission(p_restaurant_id, 'staff.view')
   order by s.display_name
$$;

create or replace function public.reveal_staff_contact(p_staff_id uuid, p_reason_code text)
returns table (email text, phone_e164 text)
language plpgsql security definer set search_path = '' as $$
declare s public.staff_profiles; v_self boolean; v_ok boolean;
begin
  if p_reason_code not in ('shift_contact','emergency_callout','account_admin') then
    raise exception 'invalid_reason' using errcode = '22023';
  end if;
  select * into s from public.staff_profiles where id = p_staff_id;
  v_self := s.user_id = (select auth.uid());
  v_ok := s.id is not null and (v_self or app.is_org_owner(s.org_id)
          or exists (select 1 from public.staff_restaurant_access a
                      where a.staff_id = s.id and app.has_permission(a.restaurant_id, 'staff.assign')));
  if not v_ok then raise exception 'not_found' using errcode = 'P0002'; end if;
  perform app.audit_staff_event(s.org_id, null, s.id::text, 'ACCESS',
    jsonb_build_object('event', 'staff_contact_revealed', 'reason', p_reason_code, 'self', v_self));
  return query select (select u.email::text from auth.users u where u.id = s.user_id), s.phone_e164;
end $$;

create or replace function public.accept_staff_notice(p_version text, p_lang text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff uuid;
begin
  if p_version is distinct from app.current_staff_notice_version() then
    raise exception 'not_current_notice' using errcode = '22023';
  end if;
  if p_lang not in ('en','ar') then raise exception 'invalid_lang' using errcode = '22023'; end if;
  for v_staff in select id from public.staff_profiles where user_id = (select auth.uid()) and is_active loop
    insert into public.staff_notice_acceptances (staff_id, version, lang) values (v_staff, p_version, p_lang)
    on conflict do nothing;
  end loop;
  if v_staff is null then raise exception 'not_found' using errcode = 'P0002'; end if;
end $$;

drop function if exists public.get_my_account_status();
-- What the client needs before anything else at sign-in (works before the gate is passed).
-- notice_due_by: when access stops without acceptance (in the past = blocked now; null = nothing due).
create or replace function public.get_my_account_status()
returns table (org_id uuid, is_active boolean, must_change_password boolean, notice_version text,
               notice_accepted boolean, notice_due_by timestamptz)
language sql stable security definer set search_path = '' as $$
  select s.org_id, s.is_active, s.must_change_password, app.current_staff_notice_version(),
         app.current_staff_notice_version() is null
           or exists (select 1 from public.staff_notice_acceptances a
                       where a.staff_id = s.id and a.version = app.current_staff_notice_version()),
         app.staff_notice_due_by(s.id)
    from public.staff_profiles s where s.user_id = (select auth.uid())
$$;

-- ---------------------------------------------------------------------------
-- 8. Owner hand-over (two-step) and the service-only emergency path
-- ---------------------------------------------------------------------------
create table if not exists public.owner_nominations (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organizations (id) on delete cascade,
  nominee_staff_id uuid not null,
  nominated_by     uuid not null,
  demote_nominator boolean not null default true,
  created_at       timestamptz not null default now(),
  expires_at       timestamptz not null default now() + interval '72 hours',
  accepted_at      timestamptz,
  cancelled_at     timestamptz,
  foreign key (org_id, nominee_staff_id) references public.staff_profiles (org_id, id) on delete cascade,
  foreign key (org_id, nominated_by) references public.staff_profiles (org_id, id) on delete cascade
);
create unique index if not exists owner_nominations_open_uq on public.owner_nominations (org_id)
  where accepted_at is null and cancelled_at is null;
alter table public.owner_nominations enable row level security;
revoke all on public.owner_nominations from anon, authenticated;
grant select on public.owner_nominations to authenticated;
drop policy if exists owner_nominations_select on public.owner_nominations;
create policy owner_nominations_select on public.owner_nominations for select to authenticated
  using (org_id in (select app.owned_org_ids()) or nominee_staff_id in (select app.my_staff_ids()));

create or replace function public.nominate_owner(p_staff_id uuid, p_demote_self boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s public.staff_profiles; v_me uuid; v_id uuid;
begin
  select * into s from public.staff_profiles where id = p_staff_id;
  if s.id is null or not app.is_org_owner(s.org_id) then raise exception 'not_owner' using errcode = '42501'; end if;
  if not s.is_active or s.org_role = 'owner' then raise exception 'invalid_nominee' using errcode = '22023'; end if;
  select id into v_me from public.staff_profiles where user_id = (select auth.uid()) and org_id = s.org_id;
  update public.owner_nominations set cancelled_at = now()
   where org_id = s.org_id and accepted_at is null and cancelled_at is null;
  insert into public.owner_nominations (org_id, nominee_staff_id, nominated_by, demote_nominator)
  values (s.org_id, s.id, v_me, coalesce(p_demote_self, true)) returning id into v_id;
  perform app.audit_staff_event(s.org_id, null, s.id::text, 'UPDATE',
    jsonb_build_object('event', 'owner_nominated', 'by_staff', v_me, 'demote_nominator', coalesce(p_demote_self, true)));
  return v_id;
end $$;

create or replace function public.cancel_owner_nomination(p_nomination_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.owner_nominations;
begin
  select * into n from public.owner_nominations where id = p_nomination_id;
  if n.id is null or not app.is_org_owner(n.org_id) then raise exception 'not_owner' using errcode = '42501'; end if;
  update public.owner_nominations set cancelled_at = now() where id = n.id and accepted_at is null and cancelled_at is null;
  perform app.audit_staff_event(n.org_id, null, n.nominee_staff_id::text, 'UPDATE', '{"event":"owner_nomination_cancelled"}');
end $$;

-- The nominee accepts while signed in (and past their own readiness gate).
create or replace function public.accept_owner_nomination(p_nomination_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.owner_nominations; s public.staff_profiles; nom public.staff_profiles;
begin
  select * into n from public.owner_nominations where id = p_nomination_id;
  select * into s from public.staff_profiles where id = n.nominee_staff_id;
  if n.id is null or s.user_id is distinct from (select auth.uid()) then raise exception 'not_found' using errcode = 'P0002'; end if;
  if n.accepted_at is not null or n.cancelled_at is not null or n.expires_at < now() then
    raise exception 'nomination_closed' using errcode = '22023';
  end if;
  if not app.staff_ready(s.id, s.is_active, s.must_change_password) then
    raise exception 'nominee_not_ready' using errcode = '42501';
  end if;
  select * into nom from public.staff_profiles where id = n.nominated_by;
  if not (nom.org_role = 'owner' and nom.is_active) then raise exception 'nomination_closed' using errcode = '22023'; end if;
  perform set_config('tv.owner_change', 'on', true);
  update public.staff_profiles set org_role = 'owner' where id = s.id;
  if n.demote_nominator then update public.staff_profiles set org_role = 'member' where id = nom.id; end if;
  perform set_config('tv.owner_change', '', true);
  update public.owner_nominations set accepted_at = now() where id = n.id;
  perform app.audit_staff_event(n.org_id, null, s.id::text, 'UPDATE',
    jsonb_build_object('event', 'owner_handover_accepted', 'from_staff', nom.id, 'nominator_demoted', n.demote_nominator));
end $$;

-- Emergency recovery (documented runbook; service role only, e.g. the sole owner has left).
create or replace function app.emergency_set_owner(p_staff_id uuid, p_ticket text) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.staff_profiles;
begin
  if not app.is_service() then raise exception 'service_only' using errcode = '42501'; end if;
  if coalesce(btrim(p_ticket), '') !~ '^[A-Za-z0-9_-]{3,40}$' then raise exception 'ticket_required' using errcode = '22023'; end if;
  select * into s from public.staff_profiles where id = p_staff_id;
  if s.id is null or not s.is_active then raise exception 'invalid_nominee' using errcode = '22023'; end if;
  perform set_config('tv.owner_change', 'on', true);
  update public.staff_profiles set org_role = 'owner' where id = s.id;
  perform set_config('tv.owner_change', '', true);
  perform app.audit_staff_event(s.org_id, null, s.id::text, 'UPDATE',
    jsonb_build_object('event', 'owner_emergency_recovery', 'ticket', btrim(p_ticket)));
end $$;
revoke all on function app.emergency_set_owner(uuid, text) from public, anon, authenticated;
grant execute on function app.emergency_set_owner(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 9. Arabic role labels. create_role / rename_role keep their 0007aq signatures (clients and QA detect
--    them); the AR label has its own owner-only call.
-- ---------------------------------------------------------------------------
create or replace function public.set_role_label_ar(p_restaurant_id uuid, p_role_key text, p_display_name_ar text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_org_owner((select org_id from public.restaurants where id = p_restaurant_id)) then
    raise exception 'roles_owner_only' using errcode = '42501';
  end if;
  if exists (select 1 from public.restaurant_roles where restaurant_id = p_restaurant_id and role_key = p_role_key and is_system) then
    raise exception 'system_role_immutable' using errcode = '42501';
  end if;
  if app.role_label_is_reserved(p_display_name_ar) then raise exception 'reserved_role_label' using errcode = '22023'; end if;
  update public.restaurant_roles set display_name_ar = nullif(btrim(p_display_name_ar), '')
   where restaurant_id = p_restaurant_id and role_key = p_role_key;
  if not found then raise exception 'not_found' using errcode = 'P0002'; end if;
end $$;

-- ---------------------------------------------------------------------------
-- 10. Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.can_create_staff(uuid, text), public.deactivate_staff(uuid),
  public.reactivate_staff(uuid), public.list_staff(uuid), public.reveal_staff_contact(uuid, text),
  public.accept_staff_notice(text, text), public.get_my_account_status(), public.nominate_owner(uuid, boolean),
  public.cancel_owner_nomination(uuid), public.accept_owner_nomination(uuid),
  public.set_role_label_ar(uuid, text, text)
  from public, anon;
grant execute on function public.can_create_staff(uuid, text), public.deactivate_staff(uuid),
  public.reactivate_staff(uuid), public.list_staff(uuid), public.reveal_staff_contact(uuid, text),
  public.accept_staff_notice(text, text), public.get_my_account_status(), public.nominate_owner(uuid, boolean),
  public.cancel_owner_nomination(uuid), public.accept_owner_nomination(uuid),
  public.set_role_label_ar(uuid, text, text)
  to authenticated, service_role;
revoke execute on function app.current_staff_notice_version(), app.staff_ready(uuid, boolean, boolean),
  app.staff_notice_due_by(uuid) from public, anon, authenticated;
grant execute on function app.current_staff_notice_version(), app.staff_ready(uuid, boolean, boolean),
  app.staff_notice_due_by(uuid) to service_role;

commit;
