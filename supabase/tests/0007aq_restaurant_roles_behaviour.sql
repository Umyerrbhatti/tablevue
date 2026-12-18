\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007aq/0007ar: per-restaurant roles, permission keys, no escalation, fail closed, content-free audit.
insert into auth.users (id) values
 ('00000000-0000-0000-0000-0000000000b1'),('00000000-0000-0000-0000-0000000000b2'),('00000000-0000-0000-0000-0000000000b3'),
 ('00000000-0000-0000-0000-0000000000b4'),('00000000-0000-0000-0000-0000000000b5'),('00000000-0000-0000-0000-0000000000b6'),
 ('00000000-0000-0000-0000-0000000000b7'),('00000000-0000-0000-0000-0000000000b8') on conflict do nothing;
insert into organizations (id,name,slug) values ('11000000-0000-0000-0000-000000000001','Roles Org','roles-org'),
                                                ('11000000-0000-0000-0000-000000000002','Other Org','other-org');
insert into restaurants (id,org_id,name,slug,timezone) values
 ('21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','Roles A','roles-a','Asia/Riyadh'),
 ('21000000-0000-0000-0000-00000000000b','11000000-0000-0000-0000-000000000001','Roles B','roles-b','Asia/Riyadh');
-- b1 owner, b2 manager A, b3 host A, b4 manager B, b5 owner of another org, b6 deactivated manager A,
-- b7 new staff (no access yet), b8 shift lead A (custom role).
insert into staff_profiles (id,org_id,user_id,display_name,org_role,is_active) values
 ('31000000-0000-0000-0000-000000000001','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b1','Owner','owner',true),
 ('31000000-0000-0000-0000-000000000002','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b2','Mgr A','member',true),
 ('31000000-0000-0000-0000-000000000003','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b3','Host A','member',true),
 ('31000000-0000-0000-0000-000000000004','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b4','Mgr B','member',true),
 ('31000000-0000-0000-0000-000000000005','11000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000b5','Other owner','owner',true),
 ('31000000-0000-0000-0000-000000000006','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b6','Gone','member',false),
 ('31000000-0000-0000-0000-000000000007','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b7','New','member',true),
 ('31000000-0000-0000-0000-000000000008','11000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000b8','Lead','member',true);
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('31000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','manager'),
 ('31000000-0000-0000-0000-000000000003','21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','host'),
 ('31000000-0000-0000-0000-000000000004','21000000-0000-0000-0000-00000000000b','11000000-0000-0000-0000-000000000001','manager'),
 ('31000000-0000-0000-0000-000000000006','21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','manager');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.as_user(u text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || u, false) $$;
-- Runs a statement as the current user and reports the SQLSTATE and message (or 'ok').
create or replace function pg_temp.try(stmt text) returns text language plpgsql as $$
begin execute stmt; return 'ok';
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
grant execute on all functions in schema pg_temp to authenticated;
-- Simulates a future SECURITY DEFINER RPC that forgets its checks: runs as the table owner, while the
-- session role stays 'authenticated' (as in production), so only the triggers stand in the way.
create or replace function test.raw_exec(stmt text) returns text language plpgsql security definer set search_path = '' as $$
begin execute stmt; return 'ok';
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
grant usage on schema test to authenticated;
grant execute on function test.raw_exec(text) to authenticated;
-- Test-only readers (L-g revoked the app helpers from clients): inspect any user's keys from a client session.
create or replace function test.uhp(u uuid, r uuid, k text) returns boolean language sql stable security definer
  set search_path = '' as $$ select app.user_has_permission(u, r, k) $$;
create or replace function test.rp(r uuid, k text) returns text[] language sql stable security definer
  set search_path = '' as $$ select app.role_permissions(r, k) $$;
grant execute on function test.uhp(uuid, uuid, text), test.rp(uuid, text) to authenticated;

-- Seeding
select pg_temp.chk('RL01 every restaurant gets the system roles host and manager',
  (select string_agg(role_key || '/' || is_system, ',' order by role_key) from restaurant_roles
    where restaurant_id = '21000000-0000-0000-0000-00000000000a'), 'host/true,manager/true');
select pg_temp.chk('RL02 defaults: host holds only the table_ready waitlist reveal',
  array_to_string(test.rp('21000000-0000-0000-0000-00000000000a','host'), ','), 'waitlist.reveal_table_ready');
select pg_temp.chk('RL03 defaults: manager holds every key except roles.manage',
  (select string_agg(key, ',' order by key) from permission_keys
    where not (key = any (app.role_permissions('21000000-0000-0000-0000-00000000000a','manager')))), 'roles.manage');

-- Equivalence with today (manager / owner = old has_role 'manager'; host = membership only).
create temp table m as
select u.u, k.key, test.uhp(('00000000-0000-0000-0000-0000000000' || u.u)::uuid,
                                            '21000000-0000-0000-0000-00000000000a', k.key) as got
  from (values ('b1'),('b2'),('b3'),('b4'),('b5'),('b6'),('b7')) u(u), permission_keys k;
select pg_temp.chk('RL04 owner holds every key at every restaurant of the org',
  (select bool_and(got)::text from m where u = 'b1'), 'true');
select pg_temp.chk('RL05 manager A holds every key but roles.manage (same as has_role manager today)',
  (select string_agg(key, ',') from m where u = 'b2' and not got), 'roles.manage');
select pg_temp.chk('RL06 host holds only the table_ready reveal',
  (select string_agg(key, ',') from m where u = 'b3' and got), 'waitlist.reveal_table_ready');
select pg_temp.chk('RL07 fail closed: manager of B, other org owner, deactivated manager and unassigned staff hold nothing at A',
  (select count(*) filter (where got)::text from m where u in ('b4','b5','b6','b7')), '0');
select pg_temp.chk('RL08 fail closed: an unknown key is false, even for the owner',
  test.uhp('00000000-0000-0000-0000-0000000000b1','21000000-0000-0000-0000-00000000000a','contact.reveal_al')::text, 'false');
select pg_temp.chk('RL09 every key used by a function or policy exists in the catalogue',
  coalesce((select string_agg(distinct k, ',') from (
     select (regexp_matches(p.prosrc, '(?:has_permission|permitted_restaurant_ids|user_has_permission)\([^)]*''([a-z]+\.[a-z_]+)''', 'g'))[1] k
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('app','public')
     union all
     select (regexp_matches(coalesce(qual,'') || coalesce(with_check,''), '''([a-z]+\.[a-z_]+)''::text', 'g'))[1]
       from pg_policies) x where k not in (select key from permission_keys)), 'none'), 'none');
select pg_temp.chk('RL10b no function or policy checks a role rank other than host (membership)',
  ((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace, 
          regexp_matches(p.prosrc, '(?:has_role|accessible_restaurant_ids)\(([^)]*)\)', 'g') m
     where n.nspname in ('app','public') and m[1] !~ '''host''' and m[1] !~ 'p_min')
   + (select count(*) from pg_policies, regexp_matches(coalesce(qual,'') || ' ' || coalesce(with_check,''),
          '(?:has_role|accessible_restaurant_ids)\(([^)]*)\)', 'g') m where m[1] !~ '''host'''))::text, '0');
select pg_temp.chk('RL10 no function or policy checks the manager role by name any more',
  ((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('app','public')
     and p.prosrc ~ 'has_role\([^)]*''manager''|accessible_restaurant_ids\(''manager''|a\.role = ''manager''')
   + (select count(*) from pg_policies where coalesce(qual,'') || coalesce(with_check,'') ~ '''manager''::text'))::text, '0');

set role authenticated;
-- Tariq's cases
select pg_temp.as_user('b3') \g /dev/null
select pg_temp.chk('RL11 host cannot self-grant (RPC)',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','host',
                 array['waitlist.reveal_table_ready','covers.override_cap'])$$), '42501 roles_owner_only');
select pg_temp.chk('RL12 host cannot self-grant (direct table write)',
  pg_temp.try($$insert into restaurant_role_permissions values ('21000000-0000-0000-0000-00000000000a',
                 '11000000-0000-0000-0000-000000000001','host','covers.override_cap')$$), '42501 permission denied for table restaurant_role_permissions');
select pg_temp.chk('RL13 host cannot promote themself to manager',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000003','21000000-0000-0000-0000-00000000000a','manager')$$),
  '42501 cannot_assign_role');
select pg_temp.as_user('b2') \g /dev/null
select pg_temp.chk('RL14 manager cannot grant contact.reveal_full to the host role',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','host',
                 array['waitlist.reveal_table_ready','contact.reveal_full'])$$), '42501 roles_owner_only');
select pg_temp.chk('RL15 manager cannot edit permission sets, even with operational keys',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','host',
                 array['waitlist.reveal_table_ready','staff.view'])$$), '42501 roles_owner_only');
select pg_temp.chk('RL16 manager cannot create a role',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','lead','Lead','{}')$$), '42501 roles_owner_only');
select pg_temp.chk('RL17 cross-restaurant: manager of A cannot assign at B',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000b','host')$$),
  '42501 cannot_assign_role');
select pg_temp.chk('RL18 manager cannot make another manager',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000a','manager')$$),
  '42501 cannot_assign_role');
select pg_temp.chk('RL19 manager cannot change their own access',
  pg_temp.try($$update staff_restaurant_access set role = 'host' where staff_id = '31000000-0000-0000-0000-000000000002'$$),
  '42501 cannot_change_own_access');
select pg_temp.chk('RL20 manager can assign the host role to new staff (today''s right)',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000a','host')$$), 'ok');
select pg_temp.chk('RL21 the new host is a member and holds the host defaults',
  (select test.uhp('00000000-0000-0000-0000-0000000000b7','21000000-0000-0000-0000-00000000000a','waitlist.reveal_table_ready')::text
       || '/' || ('21000000-0000-0000-0000-00000000000a' in (select r from (select app.accessible_restaurant_ids('host') r) x))::text), 'true/true');

-- Owner: custom roles, restricted keys stay migration-only
select pg_temp.as_user('b1') \g /dev/null
select pg_temp.chk('RL22 owner cannot put a restricted key on a custom role',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','floor_manager','Floor manager',
                 array['covers.override_cap','health.read_slip_records'])$$), '42501 restricted_permission');
select pg_temp.chk('RL23 owner cannot add a restricted key to the host role',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','host',
                 array['waitlist.reveal_table_ready','contact.reveal_full'])$$), '42501 restricted_permission');
select pg_temp.chk('RL24 unknown keys are refused',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','x1','X',array['covers.everything'])$$),
  '22023 unknown_permission');
select pg_temp.chk('RL25 owner creates floor_manager with operational keys',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','floor_manager','Floor manager',
                 array['covers.override_cap','covers.view_exceptions','floor.undo_others_seat','waitlist.reveal_table_ready'])$$), 'ok');
select pg_temp.chk('RL26 owner creates shift_lead (staff.assign + staff.view only)',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','shift_lead','Shift lead',
                 array['staff.assign','staff.view'])$$), 'ok');
select pg_temp.chk('RL27 owner assigns shift_lead',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000008','21000000-0000-0000-0000-00000000000a','shift_lead')$$), 'ok');
select pg_temp.chk('RL28 a role of restaurant A cannot be assigned at B (no such role there)',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000b','floor_manager')$$),
  '23503 insert or update on table "staff_restaurant_access" violates foreign key constraint "staff_restaurant_access_role_fk"');
select pg_temp.chk('RL29 system roles cannot be deleted',
  pg_temp.try($$select public.delete_role('21000000-0000-0000-0000-00000000000a','host')$$), '42501 system_role_immutable');
select pg_temp.chk('RL30 a role in use cannot be deleted',
  pg_temp.try($$select public.delete_role('21000000-0000-0000-0000-00000000000a','shift_lead')$$), '23503 role_in_use');
select pg_temp.chk('RL31 owner can rename a custom role',
  pg_temp.try($$select public.rename_role('21000000-0000-0000-0000-00000000000a','shift_lead','Shift supervisor')$$), 'ok');
select pg_temp.as_user('b5') \g /dev/null
select pg_temp.chk('RL32 owner of another org cannot touch these roles',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','host','{}')$$), '42501 roles_owner_only');

-- Assigning with a subset of keys
select pg_temp.as_user('b8') \g /dev/null
select pg_temp.chk('RL33 shift lead cannot hand out a role holding keys they lack (floor_manager)',
  pg_temp.try($$select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000a','floor_manager')$$),
  '42501 cannot_assign_role');
select pg_temp.chk('RL34 shift lead cannot demote a manager',
  pg_temp.try($$select public.revoke_staff_access('31000000-0000-0000-0000-000000000002','21000000-0000-0000-0000-00000000000a')$$),
  '42501 cannot_assign_role');
select pg_temp.chk('RL35 get_my_permissions for the shift lead',
  array_to_string(public.get_my_permissions('21000000-0000-0000-0000-00000000000a'), ','), 'staff.assign,staff.view');
select pg_temp.chk('RL36 get_my_permissions at a restaurant with no access is empty',
  coalesce(array_to_string(public.get_my_permissions('21000000-0000-0000-0000-00000000000b'), ','), '<null>'), '');

-- Floor manager in practice
select pg_temp.as_user('b1') \g /dev/null
select public.assign_staff_role('31000000-0000-0000-0000-000000000007','21000000-0000-0000-0000-00000000000a','floor_manager') \g /dev/null
select pg_temp.chk('RL37 floor_manager: cover override yes, phone reveal and slip records no',
  test.uhp('00000000-0000-0000-0000-0000000000b7','21000000-0000-0000-0000-00000000000a','covers.override_cap')::text || '/' ||
  test.uhp('00000000-0000-0000-0000-0000000000b7','21000000-0000-0000-0000-00000000000a','contact.reveal_full')::text || '/' ||
  test.uhp('00000000-0000-0000-0000-0000000000b7','21000000-0000-0000-0000-00000000000a','health.read_slip_records')::text,
  'true/false/false');
select pg_temp.chk('RL38a owner takes covers.override_cap back from floor_manager',
  pg_temp.try($$select public.set_role_permissions('21000000-0000-0000-0000-00000000000a','floor_manager',
                 array['covers.view_exceptions'])$$), 'ok');
select pg_temp.chk('RL38b the holder loses it at once; restricted keys on manager are untouched',
  test.uhp('00000000-0000-0000-0000-0000000000b7','21000000-0000-0000-0000-00000000000a','covers.override_cap')::text || '/' ||
  test.uhp('00000000-0000-0000-0000-0000000000b2','21000000-0000-0000-0000-00000000000a','contact.reveal_full')::text,
  'false/true');

-- The triggers bite even when an RPC's own checks are bypassed (test.raw_exec, session role authenticated).
select pg_temp.chk('RL39 trigger: owner cannot write a restricted key directly',
  test.raw_exec($$insert into public.restaurant_role_permissions values ('21000000-0000-0000-0000-00000000000a',
                 '11000000-0000-0000-0000-000000000001','floor_manager','contact.reveal_full')$$), '42501 restricted_permission');
select pg_temp.chk('RL40 trigger: owner cannot strip a restricted key from manager',
  test.raw_exec($$delete from public.restaurant_role_permissions where restaurant_id = '21000000-0000-0000-0000-00000000000a'
                 and role_key = 'manager' and permission_key = 'contact.reveal_full'$$), '42501 restricted_permission');
select pg_temp.as_user('b2') \g /dev/null
select pg_temp.chk('RL41 trigger: manager cannot write an operational key directly',
  test.raw_exec($$insert into public.restaurant_role_permissions values ('21000000-0000-0000-0000-00000000000a',
                 '11000000-0000-0000-0000-000000000001','host','staff.view')$$), '42501 roles_owner_only');
select pg_temp.chk('RL42 trigger: manager cannot assign manager directly (RLS allows the row)',
  pg_temp.try($$update staff_restaurant_access set role = 'manager' where staff_id = '31000000-0000-0000-0000-000000000003'$$),
  '42501 cannot_assign_role');
select pg_temp.chk('RL42b trigger: manager cannot assign manager even past RLS',
  test.raw_exec($$insert into public.staff_restaurant_access values ('31000000-0000-0000-0000-000000000007',
                 '21000000-0000-0000-0000-00000000000b','11000000-0000-0000-0000-000000000001','manager')$$), '42501 cannot_assign_role');
select pg_temp.chk('RL42c a member can read their own access row (policy recursion fixed)',
  (select count(*) from staff_restaurant_access where staff_id = '31000000-0000-0000-0000-000000000002')::text, '1');
select pg_temp.as_user('b3') \g /dev/null
select pg_temp.chk('RL42d a host sees only their own access row (no staff.view)',
  (select string_agg(staff_id::text, ',') from staff_restaurant_access), '31000000-0000-0000-0000-000000000003');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null

-- New restaurants are seeded; deactivation cuts access.
insert into restaurants (id,org_id,name,slug,timezone) values
 ('21000000-0000-0000-0000-00000000000c','11000000-0000-0000-0000-000000000001','Roles C','roles-c','Asia/Riyadh');
select pg_temp.chk('RL43 a new restaurant is seeded with host and manager and their defaults',
  (select count(*) from restaurant_role_permissions where restaurant_id = '21000000-0000-0000-0000-00000000000c')::text,
  (cardinality(app.default_role_permissions('host')) + cardinality(app.default_role_permissions('manager')))::text);
update staff_profiles set is_active = false where id = '31000000-0000-0000-0000-000000000002';
select pg_temp.chk('RL44 a deactivated manager holds no key',
  test.uhp('00000000-0000-0000-0000-0000000000b2','21000000-0000-0000-0000-00000000000a','covers.view_exceptions')::text, 'false');
update staff_profiles set is_active = true where id = '31000000-0000-0000-0000-000000000002';

-- Rami RX (17 Dec): no escalation through rank-bearing role names.
set role authenticated;
select pg_temp.as_user('b1') \g /dev/null
select pg_temp.chk('RL48 owner cannot create a custom role keyed owner / manager / host / admin',
  (select string_agg(pg_temp.try(format($$select public.create_role('21000000-0000-0000-0000-00000000000a',%L,'X','{}')$$, k)), ',')
     from unnest(array['owner','manager','host','admin']) k),
  '22023 reserved_role_key,22023 reserved_role_key,22023 reserved_role_key,22023 reserved_role_key');
select pg_temp.chk('RL49 the CHECK holds even past the RPC (custom role keyed owner)',
  test.raw_exec($$insert into public.restaurant_roles (restaurant_id, org_id, role_key, display_name)
                 values ('21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','owner','Neutral label')$$),
  '23514 new row for relation "restaurant_roles" violates check constraint "restaurant_roles_reserved_ck"');
select pg_temp.chk('RL50 a client cannot create a system role (trigger)',
  test.raw_exec($$insert into public.restaurant_roles (restaurant_id, org_id, role_key, display_name, is_system)
                 values ('21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','boss','Boss',true)$$),
  '42501 system_role_reserved');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null
select pg_temp.chk('RL50b even the service cannot make a system role other than host or manager (CHECK)',
  pg_temp.try($$insert into public.restaurant_roles (restaurant_id, org_id, role_key, display_name, is_system)
                values ('21000000-0000-0000-0000-00000000000a','11000000-0000-0000-0000-000000000001','boss','Boss',true)$$),
  '23514 new row for relation "restaurant_roles" violates check constraint "restaurant_roles_reserved_ck"');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b7', false) \g /dev/null
select pg_temp.chk('RL51 a custom-role member (floor_manager) is a member but never manager or owner rank',
  ('21000000-0000-0000-0000-00000000000a' in (select app.accessible_restaurant_ids('host')))::text || '/' ||
  app.has_role('21000000-0000-0000-0000-00000000000a','manager')::text || '/' ||
  ('21000000-0000-0000-0000-00000000000a' in (select app.accessible_restaurant_ids('owner')))::text, 'true/false/false');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', false) \g /dev/null
select pg_temp.chk('RL52 the system manager keeps manager rank, never owner rank',
  app.has_role('21000000-0000-0000-0000-00000000000a','manager')::text || '/' ||
  ('21000000-0000-0000-0000-00000000000a' in (select app.accessible_restaurant_ids('owner')))::text, 'true/false');
select set_config('request.jwt.claim.sub', '', false) \g /dev/null
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
 ('61000000-0000-0000-0000-000000000001','21000000-0000-0000-0000-00000000000a',2,now() + interval '5 days','confirmed','phone');
set role authenticated;
select pg_temp.as_user('b2') \g /dev/null
select pg_temp.chk('RL53 a manager cannot delete a reservation (owner-only, unchanged)',
  pg_temp.try($$delete from reservations where id = '61000000-0000-0000-0000-000000000001'$$) || '/' ||
  (select count(*) from reservations where id = '61000000-0000-0000-0000-000000000001')::text, 'ok/1');
select pg_temp.as_user('b1') \g /dev/null
select pg_temp.chk('RL54 the owner still can',
  pg_temp.try($$delete from reservations where id = '61000000-0000-0000-0000-000000000001'$$), 'ok');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null

-- Tariq (17 Dec): reserved labels (NFKC, EN/AR), immutable role keys, deactivation needs no Edge Function.
set role authenticated;
select pg_temp.as_user('b1') \g /dev/null
select pg_temp.chk('RL55 labels that read as a rank are refused (EN, full-width, AR, padded)',
  (select string_agg(pg_temp.try(format($$select public.create_role('21000000-0000-0000-0000-00000000000a','lbl_%s',%L,'{}')$$, i, l)), ',')
     from unnest(array['Owner','ＭＡＮＡＧＥＲ',' مالك ','المدير','مَالِك','مـديـر',
                       'Own' || chr(8203) || 'er','Owner.','مدیر','مُدير']) with ordinality t(l, i)),
  '22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label,22023 reserved_role_label');
select pg_temp.chk('RL55b ordinary labels containing a rank word are allowed (Senior host, مدير وردية)',
  pg_temp.try($$select public.create_role('21000000-0000-0000-0000-00000000000a','senior_host','Senior host','{}')$$), 'ok');
select pg_temp.chk('RL56 rename cannot turn a custom label into a rank name; the CHECK holds past the RPC',
  pg_temp.try($$select public.rename_role('21000000-0000-0000-0000-00000000000a','shift_lead','Owner')$$) || '/' ||
  test.raw_exec($$update public.restaurant_roles set display_name = 'مالك'
                  where restaurant_id = '21000000-0000-0000-0000-00000000000a' and role_key = 'shift_lead'$$),
  '22023 reserved_role_label/23514 new row for relation "restaurant_roles" violates check constraint "restaurant_roles_label_ck"');
select pg_temp.chk('RL57 a role key cannot be renamed (identity immutable)',
  test.raw_exec($$update public.restaurant_roles set role_key = 'shift_boss'
                  where restaurant_id = '21000000-0000-0000-0000-00000000000a' and role_key = 'shift_lead'$$),
  '42501 role_identity_immutable');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null
update staff_profiles set is_active = false where id = '31000000-0000-0000-0000-000000000002';
set role authenticated;
select pg_temp.as_user('b2') \g /dev/null
select pg_temp.chk('RL58 deactivation alone (old JWT still presented, assignments still present) cuts all access at once',
  app.has_role('21000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  (select count(*) from (select app.accessible_restaurant_ids('host')) x)::text || '/' ||
  (select count(*) from (select app.permitted_restaurant_ids('covers.view_exceptions')) x)::text || '/' ||
  coalesce(array_to_string(public.get_my_permissions('21000000-0000-0000-0000-00000000000a'), ','), '') || '/' ||
  (select count(*) from restaurants)::text, 'false/0/0//0');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null
update staff_profiles set is_active = true where id = '31000000-0000-0000-0000-000000000002';

-- Tariq L-g / L-i (17 Dec)
set role authenticated;
select pg_temp.as_user('b3') \g /dev/null
select pg_temp.chk('RL59a a client cannot query another user''s permissions (no oracle)',
  pg_temp.try($$select app.user_has_permission('00000000-0000-0000-0000-0000000000b1','21000000-0000-0000-0000-00000000000a','contact.reveal_full')$$)
  || '/' || pg_temp.try($$select app.role_permissions('21000000-0000-0000-0000-00000000000b','manager')$$),
  '42501 permission denied for function user_has_permission/42501 permission denied for function role_permissions');
select pg_temp.chk('RL59b get_my_permissions still works for the caller',
  array_to_string(public.get_my_permissions('21000000-0000-0000-0000-00000000000a'), ','), 'waitlist.reveal_table_ready');
reset role;
select set_config('request.jwt.claim.sub', '', false) \g /dev/null
select pg_temp.chk('RL59c the guards'' trigger-depth exemption: only the reviewed seed writes the roles tables from trigger code',
  coalesce((select string_agg(p.proname, ',' order by p.proname)
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('app','public')
      and p.prosrc ~* '(insert\s+into|update|delete\s+from)\s+(public\.)?(restaurant_roles|restaurant_role_permissions|staff_restaurant_access)\M'
      and p.proname not in ('seed_restaurant_roles',               -- restaurant insert trigger (reviewed)
                            'create_role','set_role_permissions','rename_role','delete_role',
                            'assign_staff_role','revoke_staff_access',
                            'provision_staff','deactivate_staff','set_role_label_ar')), -- RPCs: depth 0, fully guarded (0007as)
     'none'), 'none');

-- Audit: every change is logged, append-only, with ids and keys only.
select pg_temp.chk('RL45 audit rows for role create, permission change and assignment',
  (select string_agg(distinct table_name || ':' || action, ',' order by table_name || ':' || action) from audit_log
    where restaurant_id = '21000000-0000-0000-0000-00000000000a'
      and table_name in ('restaurant_roles','restaurant_role_permissions','staff_restaurant_access')
      and actor_user_id is not null),
  'restaurant_role_permissions:DELETE,restaurant_role_permissions:INSERT,restaurant_roles:INSERT,restaurant_roles:UPDATE,staff_restaurant_access:INSERT,staff_restaurant_access:UPDATE');
select pg_temp.chk('RL46 audit holds no display names or free text (keys and ids only)',
  (select count(*) from audit_log where table_name in ('restaurant_roles','restaurant_role_permissions','staff_restaurant_access')
     and (changes::text ~* 'shift (lead|supervisor)|floor manager|Host A|Mgr A'
          or exists (select 1 from jsonb_object_keys(changes) k
                      where k not in ('role_key','is_system','permission_key','staff_id','role','old_role','display_name_changed'))))::text, '0');
select pg_temp.chk('RL47 the audit log stays append-only',
  pg_temp.try($$delete from audit_log where table_name = 'restaurant_roles'$$), '42501 audit_log is append-only');
