-- ============================================================================
-- TableVue · Migration 0007aq · Per-restaurant roles and permission keys
-- Target: Supabase, PostgreSQL 15+. Runs after 0007ap. Idempotent.
--
-- Umair (17 Dec): roles are dynamic per restaurant; each restaurant's team changes them.
-- Tariq's bar (17 Dec), applied in full:
--   * A fixed permission catalogue (FK + format CHECK). Restricted keys are NON-DELEGABLE: they are set by
--     migration only (on the system 'manager' role) and held implicitly by org owners. No RPC, and no
--     direct table write, can add or remove them, owners included.
--   * Only org owners create or delete roles and change permission sets (roles.manage = owner).
--     Holders of staff.assign assign existing roles: never 'manager', never a role holding a restricted
--     key, never a role with a key they lack, never their own access.
--   * No escalation is enforced twice: in the RPCs and in BEFORE triggers on the tables.
--   * Fail closed: no assignment, no role row or an unknown key = no access.
--   * Append-only, content-free audit of every role create/change/delete and every assignment.
-- Day one is identical: 'host' and 'manager' are seeded per restaurant with today's rights. This
-- migration adds the model only; 0007ar re-points the existing checks.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Permission catalogue (fixed; changed by migration only)
-- ---------------------------------------------------------------------------
create table if not exists public.permission_keys (
  key          text primary key check (key ~ '^[a-z]+\.[a-z_]+$'),
  restricted   boolean not null,
  description  text not null
);
insert into public.permission_keys (key, restricted, description) values
  -- Restricted (non-delegable): system manager role by migration, and org owners.
  ('contact.reveal_full',        true,  'Reveal a guest''s full phone or contact (audited, reason-gated)'),
  ('health.read_slip_records',   true,  'Read notes-slip print records'),
  ('health.delete_allergy_data',    true,  'Delete a guest''s allergy entries'),
  ('audit.read_activity',        true,  'Read the audit log and reservation activity'),
  ('roles.manage',               true,  'Create roles and change permission sets (owners only)'),
  -- Operational (owners may grant to any role).
  ('waitlist.reveal_table_ready',false, 'Reveal a waitlist phone with reason table_ready'),
  ('covers.override_cap',        false, 'Book over the cover cap with a recorded reason'),
  ('covers.view_exceptions',     false, 'Covers reports, exceptions and override records'),
  ('approvals.grant',            false, 'Grant manager approval codes (party-size changes)'),
  ('billing.comps',              false, 'Add comps'),
  ('billing.deposits',           false, 'Deposit policies and deposit status changes'),
  ('billing.view_invoices',      false, 'View invoices'),
  ('guests.unblock',             false, 'Unblock a blacklisted guest'),
  ('floor.undo_others_seat',     false, 'Undo a seating made by another staff member'),
  ('floor.manage_tables',        false, 'Edit tables and table joins'),
  ('tags.remove_system',         false, 'Remove system tags (VIP, Allergy)'),
  ('settings.manage',            false, 'Restaurant settings, service periods and tags'),
  ('reviews.respond',            false, 'Update reviews'),
  ('integrations.view',          false, 'View POS, print agents and webhooks'),
  ('staff.view',                 false, 'See colleagues and their roles'),
  ('staff.assign',               false, 'Assign existing roles that hold no restricted key')
on conflict (key) do update set restricted = excluded.restricted, description = excluded.description;

-- ---------------------------------------------------------------------------
-- 2. Roles and role permissions
-- ---------------------------------------------------------------------------
create table if not exists public.restaurant_roles (
  restaurant_id  uuid not null,
  org_id         uuid not null,
  role_key       text not null check (role_key ~ '^[a-z][a-z0-9_]{1,31}$'),
  display_name   text not null check (length(btrim(display_name)) between 1 and 60),
  is_system      boolean not null default false,
  created_at     timestamptz not null default now(),
  primary key (restaurant_id, role_key),
  constraint restaurant_roles_org_uq unique (org_id, restaurant_id, role_key),
  -- Rami RX1 (17 Dec): legacy rank names are system-only. Only host/manager may be system roles, and no
  -- custom role may take a rank-bearing or platform name.
  constraint restaurant_roles_reserved_ck check (
    case when is_system then role_key in ('host','manager')
         else not (role_key = any (array['owner','manager','host','admin','service','service_role',
                                         'authenticated','anon','none','postgres'])) end),
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id) on delete cascade
);

create table if not exists public.restaurant_role_permissions (
  restaurant_id   uuid not null,
  org_id          uuid not null,
  role_key        text not null,
  permission_key  text not null references public.permission_keys (key) on delete restrict,
  primary key (restaurant_id, role_key, permission_key),
  foreign key (org_id, restaurant_id, role_key)
    references public.restaurant_roles (org_id, restaurant_id, role_key) on delete cascade
);
create index if not exists rrp_key_idx on public.restaurant_role_permissions (permission_key, restaurant_id);

-- Default rights = today's behaviour.
create or replace function app.default_role_permissions(p_role text) returns text[]
language sql immutable set search_path = '' as $$
  select case p_role
    when 'host'    then array['waitlist.reveal_table_ready']
    when 'manager' then array['contact.reveal_full','health.read_slip_records','health.delete_allergy_data',
                              'audit.read_activity','waitlist.reveal_table_ready','covers.override_cap',
                              'covers.view_exceptions','approvals.grant','billing.comps','billing.deposits',
                              'billing.view_invoices','guests.unblock','floor.undo_others_seat',
                              'floor.manage_tables','tags.remove_system','settings.manage','reviews.respond',
                              'integrations.view','staff.view','staff.assign']
    else '{}'::text[] end
$$;

create or replace function app.seed_restaurant_roles(p_restaurant uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.restaurant_roles (restaurant_id, org_id, role_key, display_name, is_system)
  select r.id, r.org_id, v.k, v.n, true
    from public.restaurants r, (values ('host','Host'),('manager','Manager')) v(k, n)
   where r.id = p_restaurant
  on conflict do nothing;
  insert into public.restaurant_role_permissions (restaurant_id, org_id, role_key, permission_key)
  select r.id, r.org_id, v.k, unnest(app.default_role_permissions(v.k))
    from public.restaurants r, (values ('host'),('manager')) v(k)
   where r.id = p_restaurant
  on conflict do nothing;
$$;

create or replace function app.restaurants_seed_roles() returns trigger
language plpgsql security definer set search_path = '' as $$
begin perform app.seed_restaurant_roles(new.id); return null; end $$;

-- ---------------------------------------------------------------------------
-- 3. Permission helpers (fail closed)
-- ---------------------------------------------------------------------------
-- Legacy ranks for has_role()/accessible_restaurant_ids() callers (0007ar removes every 'manager' check).
-- Rami RX3 (17 Dec): an assignment never carries owner rank (that comes only from org_role = 'owner'),
-- and only the SYSTEM manager role carries manager rank. Any other assignment is membership (rank 1).
create or replace function app.role_rank(p_role text) returns int
language sql immutable set search_path = '' as $$
  select case when p_role is null or p_role = '' then 0
              when p_role = 'owner' then 3 when p_role = 'manager' then 2 else 1 end
$$;

create or replace function app.accessible_restaurant_ids(p_min text default 'host')
returns setof uuid language sql stable security definer set search_path = '' as $$
  select r.id
  from public.restaurants r
  join public.staff_profiles s
    on s.org_id = r.org_id and s.user_id = (select auth.uid()) and s.is_active
  where s.org_role = 'owner'
  union
  select a.restaurant_id
  from public.staff_restaurant_access a
  join public.staff_profiles s
    on s.id = a.staff_id and s.org_id = a.org_id and s.user_id = (select auth.uid()) and s.is_active
  join public.restaurant_roles rr
    on rr.restaurant_id = a.restaurant_id and rr.role_key = a.role
  where (case when rr.is_system and rr.role_key = 'manager' then 2 else 1 end) >= app.role_rank(p_min)
$$;

create or replace function app.user_has_permission(p_user uuid, p_restaurant uuid, p_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user is not null and p_restaurant is not null and (
    exists (select 1 from public.staff_profiles s join public.restaurants r on r.org_id = s.org_id
             where s.user_id = p_user and s.is_active and s.org_role = 'owner' and r.id = p_restaurant
               and exists (select 1 from public.permission_keys k where k.key = p_key))
    or exists (select 1 from public.staff_restaurant_access a
                 join public.staff_profiles s on s.id = a.staff_id and s.org_id = a.org_id
                 join public.restaurant_role_permissions p
                   on p.restaurant_id = a.restaurant_id and p.role_key = a.role and p.permission_key = p_key
                where s.user_id = p_user and s.is_active and a.restaurant_id = p_restaurant))
$$;

create or replace function app.has_permission(p_restaurant uuid, p_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.user_has_permission((select auth.uid()), p_restaurant, p_key)
$$;

-- For RLS: evaluated once per query, like accessible_restaurant_ids().
create or replace function app.permitted_restaurant_ids(p_key text)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select r.id
    from public.restaurants r
    join public.staff_profiles s on s.org_id = r.org_id and s.user_id = (select auth.uid()) and s.is_active
   where s.org_role = 'owner' and exists (select 1 from public.permission_keys k where k.key = p_key)
  union
  select a.restaurant_id
    from public.staff_restaurant_access a
    join public.staff_profiles s on s.id = a.staff_id and s.org_id = a.org_id
                                 and s.user_id = (select auth.uid()) and s.is_active
    join public.restaurant_role_permissions p
      on p.restaurant_id = a.restaurant_id and p.role_key = a.role and p.permission_key = p_key
$$;

create or replace function app.is_org_owner(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_org in (select app.owned_org_ids())
$$;

-- The caller's keys at a restaurant (owners: the whole catalogue).
create or replace function app.caller_permissions(p_restaurant uuid) returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(k.key order by k.key), '{}')
    from public.permission_keys k where app.has_permission(p_restaurant, k.key)
$$;

create or replace function app.role_permissions(p_restaurant uuid, p_role text) returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(permission_key order by permission_key), '{}')
    from public.restaurant_role_permissions where restaurant_id = p_restaurant and role_key = p_role
$$;

-- May the caller hand out (or take away) this role? Owners: yes. staff.assign holders: only a role that
-- is not 'manager', holds no restricted key, and holds no key the caller lacks.
create or replace function app.can_assign_role(p_restaurant uuid, p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_org_owner((select org_id from public.restaurants where id = p_restaurant))
      or (app.has_permission(p_restaurant, 'staff.assign')
          and p_role <> 'manager'
          and exists (select 1 from public.restaurant_roles where restaurant_id = p_restaurant and role_key = p_role)
          and not exists (select 1 from public.restaurant_role_permissions p join public.permission_keys k
                            on k.key = p.permission_key
                           where p.restaurant_id = p_restaurant and p.role_key = p_role and k.restricted)
          and app.role_permissions(p_restaurant, p_role) <@ app.caller_permissions(p_restaurant))
$$;

-- ---------------------------------------------------------------------------
-- 4. Guards (second line of defence behind the RPCs; also cover direct writes)
--    Service context and nested trigger actions (seeding, cascades) pass: pg_trigger_depth() > 1.
--    Tariq L-i (17 Dec): the depth exemption is safe only while the ONLY trigger code that writes these
--    tables is app.seed_restaurant_roles (restaurant insert) and FK cascades. Any new trigger function
--    that writes restaurant_roles, restaurant_role_permissions or staff_restaurant_access must be
--    reviewed; test RL59 fails until it is added to that test's allowlist.
-- ---------------------------------------------------------------------------
create or replace function app.restaurant_roles_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if app.is_service() or pg_trigger_depth() > 1 then return coalesce(new, old); end if;
  if not app.is_org_owner(coalesce(new.org_id, old.org_id)) then
    raise exception 'roles_owner_only' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' and new.is_system then
    raise exception 'system_role_reserved' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' and (new.restaurant_id, new.org_id, new.role_key, new.is_system)
                          is distinct from (old.restaurant_id, old.org_id, old.role_key, old.is_system) then
    raise exception 'role_identity_immutable' using errcode = '42501';
  end if;
  if tg_op in ('UPDATE','DELETE') and old.is_system then
    raise exception 'system_role_immutable' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;

create or replace function app.role_permissions_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_restricted boolean;
begin
  if app.is_service() or pg_trigger_depth() > 1 then return coalesce(new, old); end if;
  if tg_op = 'UPDATE' then raise exception 'role_permissions_immutable' using errcode = '42501'; end if;
  select restricted into v_restricted from public.permission_keys
   where key = coalesce(new.permission_key, old.permission_key);
  if coalesce(v_restricted, true) then
    raise exception 'restricted_permission: % is set by migration only', coalesce(new.permission_key, old.permission_key)
      using errcode = '42501';
  end if;
  if not app.is_org_owner(coalesce(new.org_id, old.org_id)) then
    raise exception 'roles_owner_only' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;

create or replace function app.staff_access_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_self boolean;
begin
  if app.is_service() or pg_trigger_depth() > 1 then return coalesce(new, old); end if;
  if app.is_org_owner(coalesce(new.org_id, old.org_id)) then return coalesce(new, old); end if;
  select exists (select 1 from public.staff_profiles s
                  where s.id in (coalesce(new.staff_id, old.staff_id), old.staff_id)
                    and s.user_id = (select auth.uid()))
    into v_self;
  if v_self then raise exception 'cannot_change_own_access' using errcode = '42501'; end if;
  if tg_op in ('INSERT','UPDATE') and not app.can_assign_role(new.restaurant_id, new.role) then
    raise exception 'cannot_assign_role' using errcode = '42501';
  end if;
  if tg_op in ('UPDATE','DELETE') and not app.can_assign_role(old.restaurant_id, old.role) then
    raise exception 'cannot_assign_role' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;

-- ---------------------------------------------------------------------------
-- 5. Content-free audit (ids and keys only; display names are never logged)
-- ---------------------------------------------------------------------------
create or replace function app.audit_access_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v jsonb := to_jsonb(coalesce(new, old)); o jsonb := to_jsonb(old); c jsonb; k text;
begin
  c := case tg_table_name
         when 'restaurant_roles' then jsonb_build_object('role_key', v->'role_key', 'is_system', v->'is_system')
         when 'restaurant_role_permissions' then jsonb_build_object('role_key', v->'role_key',
                                                                    'permission_key', v->'permission_key')
         else jsonb_build_object('staff_id', v->'staff_id', 'role', v->'role') end;
  if tg_op = 'UPDATE' then
    if tg_table_name = 'restaurant_roles' then
      if o->'display_name' is not distinct from v->'display_name' then return null; end if;
      c := c || '{"display_name_changed": true}';
    elsif o->'role' is not distinct from v->'role' then return null;
    else c := c || jsonb_build_object('old_role', o->'role');
    end if;
  end if;
  k := concat_ws(':', v->>'restaurant_id', coalesce(v->>'role_key', v->>'staff_id'), v->>'permission_key');
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values ((v->>'org_id')::uuid, (v->>'restaurant_id')::uuid, tg_table_name, k, tg_op, c, (select auth.uid()));
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Wiring: triggers, backfill, assignment FK
-- ---------------------------------------------------------------------------
create or replace trigger restaurant_roles_guard before insert or update or delete on public.restaurant_roles
  for each row execute function app.restaurant_roles_guard();
create or replace trigger role_permissions_guard before insert or update or delete on public.restaurant_role_permissions
  for each row execute function app.role_permissions_guard();
create or replace trigger staff_access_guard before insert or update or delete on public.staff_restaurant_access
  for each row execute function app.staff_access_guard();
create or replace trigger restaurant_roles_audit after insert or update or delete on public.restaurant_roles
  for each row execute function app.audit_access_row();
create or replace trigger role_permissions_audit after insert or delete on public.restaurant_role_permissions
  for each row execute function app.audit_access_row();
create or replace trigger staff_access_audit after insert or update or delete on public.staff_restaurant_access
  for each row execute function app.audit_access_row();
create or replace trigger restaurants_seed_roles after insert on public.restaurants
  for each row execute function app.restaurants_seed_roles();

alter table public.restaurant_roles drop constraint if exists restaurant_roles_reserved_ck;
alter table public.restaurant_roles add constraint restaurant_roles_reserved_ck check (
  case when is_system then role_key in ('host','manager')
       else not (role_key = any (array['owner','manager','host','admin','service','service_role',
                                       'authenticated','anon','none','postgres'])) end);

-- Tariq (17 Dec, hygiene): a custom role's label may not read as a system or rank name, in EN or AR,
-- after NFKC normalisation, trimming and case folding ("Owner", "ＯＷＮＥＲ", " مالك "). Labels never
-- grant anything; this only stops a misleading picker entry. System roles keep their own labels.
create or replace function app.role_label_is_reserved(p_label text) returns boolean
language sql immutable set search_path = '' as $$
  -- Tariq (b) / Rami (17 Dec): after NFKC, strip Arabic tashkeel (U+064B-U+065F, U+0670), tatweel (U+0640)
  -- and invisible format characters (U+200B-U+200F, U+2060, U+FEFF); fold Persian yeh/kaf to Arabic; trim
  -- surrounding punctuation and spaces ("مَالِك", "Own<ZWSP>er", "Owner.", "مدیر"). Homoglyphs from other
  -- scripts and phrases that merely contain a rank word ("General Manager") are not caught: labels grant
  -- nothing, and whole-word refusal is a product choice left to Umair.
  select lower(regexp_replace(translate(regexp_replace(normalize(coalesce(p_label, ''), NFKC),
                                    '[\u064B-\u065F\u0670\u0640\u200B-\u200F\u2060\uFEFF]', '', 'g'),
                                    'یک', 'يك'),
                              '^[[:space:][:punct:]]+|[[:space:][:punct:]]+$', '', 'g')) = any (array[
    'owner','manager','host','admin','administrator','super admin','superadmin',
    'مالك','المالك','مدير','المدير','مضيف','المضيف','مشرف عام'])
$$;
alter table public.restaurant_roles drop constraint if exists restaurant_roles_label_ck;
alter table public.restaurant_roles add constraint restaurant_roles_label_ck
  check (is_system or not app.role_label_is_reserved(display_name));

-- Backfill every existing restaurant, then tie assignments to a role of the same restaurant.
do $$ declare r uuid; begin for r in select id from public.restaurants loop perform app.seed_restaurant_roles(r); end loop; end $$;
alter table public.staff_restaurant_access drop constraint if exists staff_restaurant_access_role_check;
alter table public.staff_restaurant_access drop constraint if exists staff_restaurant_access_role_fk;
alter table public.staff_restaurant_access add constraint staff_restaurant_access_role_fk
  foreign key (org_id, restaurant_id, role) references public.restaurant_roles (org_id, restaurant_id, role_key)
  on delete restrict;

-- ---------------------------------------------------------------------------
-- 7. RLS and grants. Clients read roles of their restaurants; every write goes through the RPCs.
-- ---------------------------------------------------------------------------
alter table public.permission_keys enable row level security;
alter table public.restaurant_roles enable row level security;
alter table public.restaurant_role_permissions enable row level security;
revoke all on public.permission_keys, public.restaurant_roles, public.restaurant_role_permissions
  from anon, authenticated;
grant select on public.permission_keys, public.restaurant_roles, public.restaurant_role_permissions to authenticated;

drop policy if exists permission_keys_select on public.permission_keys;
create policy permission_keys_select on public.permission_keys for select to authenticated using (true);
drop policy if exists restaurant_roles_select on public.restaurant_roles;
create policy restaurant_roles_select on public.restaurant_roles for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists rrp_select on public.restaurant_role_permissions;
create policy rrp_select on public.restaurant_role_permissions for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));

-- Direct assignment writes: owners, or staff.assign holders (the guard applies the fine rules).
drop policy if exists sra_write on public.staff_restaurant_access;
create policy sra_write on public.staff_restaurant_access for all to authenticated
  using (org_id in (select app.owned_org_ids())
         or restaurant_id in (select app.permitted_restaurant_ids('staff.assign')))
  with check (org_id in (select app.owned_org_ids())
         or restaurant_id in (select app.permitted_restaurant_ids('staff.assign')));

-- ---------------------------------------------------------------------------
-- 8. RPCs
-- ---------------------------------------------------------------------------
create or replace function public.get_my_permissions(p_restaurant_id uuid) returns text[]
language sql stable security definer set search_path = '' as $$
  select app.caller_permissions(p_restaurant_id)
$$;

create or replace function app.check_role_keys(p_permissions text[]) returns void
language plpgsql stable set search_path = '' as $$
declare v_bad text;
begin
  select string_agg(x, ',') into v_bad from unnest(coalesce(p_permissions, '{}')) x
   where not exists (select 1 from public.permission_keys k where k.key = x);
  if v_bad is not null then raise exception 'unknown_permission: %', v_bad using errcode = '22023'; end if;
  select string_agg(x, ',') into v_bad from unnest(coalesce(p_permissions, '{}')) x
    join public.permission_keys k on k.key = x where k.restricted;
  if v_bad is not null then
    raise exception 'restricted_permission: % is set by migration only', v_bad using errcode = '42501';
  end if;
end $$;

create or replace function public.create_role(p_restaurant_id uuid, p_role_key text, p_display_name text,
                                              p_permissions text[] default '{}')
returns void language plpgsql security definer set search_path = '' as $$
declare v_org uuid;
begin
  select org_id into v_org from public.restaurants where id = p_restaurant_id;
  if v_org is null or not app.is_org_owner(v_org) then raise exception 'roles_owner_only' using errcode = '42501'; end if;
  if p_role_key = any (array['owner','manager','host','admin','service','service_role','authenticated','anon','none','postgres']) then
    raise exception 'reserved_role_key' using errcode = '22023';
  end if;
  if app.role_label_is_reserved(p_display_name) then raise exception 'reserved_role_label' using errcode = '22023'; end if;
  perform app.check_role_keys(p_permissions);
  insert into public.restaurant_roles (restaurant_id, org_id, role_key, display_name)
  values (p_restaurant_id, v_org, p_role_key, btrim(p_display_name));
  insert into public.restaurant_role_permissions (restaurant_id, org_id, role_key, permission_key)
  select distinct p_restaurant_id, v_org, p_role_key, x from unnest(coalesce(p_permissions, '{}')) x;
end $$;

create or replace function public.set_role_permissions(p_restaurant_id uuid, p_role_key text, p_permissions text[])
returns void language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_cur text[]; v_new text[];
begin
  select org_id into v_org from public.restaurants where id = p_restaurant_id;
  if v_org is null or not app.is_org_owner(v_org) then raise exception 'roles_owner_only' using errcode = '42501'; end if;
  if not exists (select 1 from public.restaurant_roles where restaurant_id = p_restaurant_id and role_key = p_role_key) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  -- Restricted keys already on the role are kept as they are; they cannot be named here.
  perform app.check_role_keys(p_permissions);
  v_cur := app.role_permissions(p_restaurant_id, p_role_key);
  select coalesce(array_agg(distinct x), '{}') into v_new from unnest(coalesce(p_permissions, '{}')) x;
  delete from public.restaurant_role_permissions p using public.permission_keys k
   where p.restaurant_id = p_restaurant_id and p.role_key = p_role_key
     and k.key = p.permission_key and not k.restricted and not (p.permission_key = any (v_new));
  insert into public.restaurant_role_permissions (restaurant_id, org_id, role_key, permission_key)
  select p_restaurant_id, v_org, p_role_key, x from unnest(v_new) x where not (x = any (v_cur));
end $$;

create or replace function public.rename_role(p_restaurant_id uuid, p_role_key text, p_display_name text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_org_owner((select org_id from public.restaurants where id = p_restaurant_id)) then
    raise exception 'roles_owner_only' using errcode = '42501';
  end if;
  if app.role_label_is_reserved(p_display_name) then raise exception 'reserved_role_label' using errcode = '22023'; end if;
  update public.restaurant_roles set display_name = btrim(p_display_name)
   where restaurant_id = p_restaurant_id and role_key = p_role_key;
  if not found then raise exception 'not_found' using errcode = 'P0002'; end if;
end $$;

create or replace function public.delete_role(p_restaurant_id uuid, p_role_key text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_org_owner((select org_id from public.restaurants where id = p_restaurant_id)) then
    raise exception 'roles_owner_only' using errcode = '42501';
  end if;
  if exists (select 1 from public.restaurant_roles where restaurant_id = p_restaurant_id and role_key = p_role_key and is_system) then
    raise exception 'system_role_immutable' using errcode = '42501';
  end if;
  if exists (select 1 from public.staff_restaurant_access where restaurant_id = p_restaurant_id and role = p_role_key) then
    raise exception 'role_in_use' using errcode = '23503';
  end if;
  delete from public.restaurant_roles where restaurant_id = p_restaurant_id and role_key = p_role_key;
  if not found then raise exception 'not_found' using errcode = 'P0002'; end if;
end $$;

create or replace function public.assign_staff_role(p_staff_id uuid, p_restaurant_id uuid, p_role_key text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_old text;
begin
  select r.org_id into v_org from public.restaurants r join public.staff_profiles s on s.org_id = r.org_id
   where r.id = p_restaurant_id and s.id = p_staff_id;
  if v_org is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  select role into v_old from public.staff_restaurant_access where staff_id = p_staff_id and restaurant_id = p_restaurant_id;
  if not app.can_assign_role(p_restaurant_id, p_role_key)
     or (v_old is not null and not app.can_assign_role(p_restaurant_id, v_old)) then
    raise exception 'cannot_assign_role' using errcode = '42501';
  end if;
  insert into public.staff_restaurant_access (staff_id, restaurant_id, org_id, role)
  values (p_staff_id, p_restaurant_id, v_org, p_role_key)
  on conflict (staff_id, restaurant_id) do update set role = excluded.role;
end $$;

create or replace function public.revoke_staff_access(p_staff_id uuid, p_restaurant_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_role text;
begin
  select role into v_role from public.staff_restaurant_access where staff_id = p_staff_id and restaurant_id = p_restaurant_id;
  if v_role is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  if not app.can_assign_role(p_restaurant_id, v_role) then raise exception 'cannot_assign_role' using errcode = '42501'; end if;
  delete from public.staff_restaurant_access where staff_id = p_staff_id and restaurant_id = p_restaurant_id;
end $$;

revoke execute on function public.get_my_permissions(uuid), public.create_role(uuid, text, text, text[]),
  public.set_role_permissions(uuid, text, text[]), public.rename_role(uuid, text, text),
  public.delete_role(uuid, text), public.assign_staff_role(uuid, uuid, text),
  public.revoke_staff_access(uuid, uuid) from public, anon;
grant execute on function public.get_my_permissions(uuid), public.create_role(uuid, text, text, text[]),
  public.set_role_permissions(uuid, text, text[]), public.rename_role(uuid, text, text),
  public.delete_role(uuid, text), public.assign_staff_role(uuid, uuid, text),
  public.revoke_staff_access(uuid, uuid) to authenticated, service_role;
grant execute on function app.has_permission(uuid, text), app.permitted_restaurant_ids(text),
  app.is_org_owner(uuid), app.role_rank(text), app.role_label_is_reserved(text)
  to authenticated, service_role;
-- Tariq L-g (17 Dec): helpers that take another user or any restaurant are not a client oracle. They run
-- only inside SECURITY DEFINER code (has_permission, the RPCs, the guards), which executes as the owner.
revoke execute on function app.user_has_permission(uuid, uuid, text), app.caller_permissions(uuid),
  app.role_permissions(uuid, text), app.can_assign_role(uuid, text) from public, anon, authenticated;
grant execute on function app.user_has_permission(uuid, uuid, text), app.caller_permissions(uuid),
  app.role_permissions(uuid, text), app.can_assign_role(uuid, text) to service_role;

commit;
