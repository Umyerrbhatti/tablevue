\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007as: staff lifecycle (owner-only create, privacy, deactivation, owner hand-over, notice gate).
insert into auth.users (id, email) values
 ('00000000-0000-0000-0000-0000000000c1','owner@example.test'),('00000000-0000-0000-0000-0000000000c2','mgr@example.test'),
 ('00000000-0000-0000-0000-0000000000c3','host3@example.test'),('00000000-0000-0000-0000-0000000000c4','host4@example.test'),
 ('00000000-0000-0000-0000-0000000000c5','other@example.test'),('00000000-0000-0000-0000-0000000000c6','new6@example.test'),
 ('00000000-0000-0000-0000-0000000000c7','new7@example.test'),('00000000-0000-0000-0000-0000000000c8','mgr8@example.test')
on conflict do nothing;
insert into organizations (id,name,slug) values ('13000000-0000-0000-0000-000000000001','Staff Org','staff-org'),
                                                ('13000000-0000-0000-0000-000000000002','Other Org','other-org-st');
insert into restaurants (id,org_id,name,slug,timezone) values
 ('23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','Staff A','staff-a','Asia/Riyadh'),
 ('23000000-0000-0000-0000-00000000000b','13000000-0000-0000-0000-000000000002','Other B','other-b','Asia/Riyadh');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('33000000-0000-0000-0000-000000000001','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c1','Owner One','owner'),
 ('33000000-0000-0000-0000-000000000002','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c2','Manager Two','member'),
 ('33000000-0000-0000-0000-000000000003','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c3','Host Three','member'),
 ('33000000-0000-0000-0000-000000000004','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c4','Host Four','member'),
 ('33000000-0000-0000-0000-000000000005','13000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000c5','Other Owner','owner'),
 ('33000000-0000-0000-0000-000000000008','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c8','Manager Eight','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('33000000-0000-0000-0000-000000000002','23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','manager'),
 ('33000000-0000-0000-0000-000000000003','23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','host'),
 ('33000000-0000-0000-0000-000000000004','23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','host'),
 ('33000000-0000-0000-0000-000000000008','23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','manager');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.as_user(u text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || u, false) $$;
create or replace function pg_temp.try(stmt text) returns text language plpgsql as $$
begin execute stmt; return 'ok';
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
create or replace function pg_temp.val(stmt text) returns text language plpgsql as $$
declare v text; begin execute stmt into v; return coalesce(v, '<null>');
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
grant execute on all functions in schema pg_temp to authenticated;
create or replace function test.ready(u text) returns text language sql stable security definer set search_path = '' as $$
  select app.has_role('23000000-0000-0000-0000-00000000000a', 'host')::text $$;
create or replace function test.prov(actor text, u text, name text, phone text, purpose text, role text, handover boolean)
returns text language plpgsql as $$
begin
  return app.provision_staff(('00000000-0000-0000-0000-0000000000' || actor)::uuid, ('00000000-0000-0000-0000-0000000000' || u)::uuid,
                             '23000000-0000-0000-0000-00000000000a', name, phone, purpose, role, handover)::text;
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
-- Service context = the Edge Function (session role not switched, no JWT).
create or replace function pg_temp.svc() returns void language sql as $$ select set_config('request.jwt.claim.sub', '', false) $$;

-- Create: owner only (the Edge Function's pre-check, as the caller)
set role authenticated;
select pg_temp.as_user('c1') \g /dev/null
select pg_temp.chk('ST01 owner passes can_create_staff',
  pg_temp.try($$select public.can_create_staff('23000000-0000-0000-0000-00000000000a','host')$$), 'ok');
select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST02 a manager calling the create pre-check directly is refused',
  pg_temp.try($$select public.can_create_staff('23000000-0000-0000-0000-00000000000a','host')$$), '42501 not_owner');
select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST03 a host is refused too',
  pg_temp.try($$select public.can_create_staff('23000000-0000-0000-0000-00000000000a','host')$$), '42501 not_owner');
select pg_temp.chk('ST04 provision_staff is not callable by clients',
  pg_temp.try($$select app.provision_staff('00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000c6',
                 '23000000-0000-0000-0000-00000000000a','X',null,null,'host',false)$$), '42501 permission denied for function provision_staff');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST05 provision with a manager as the verified caller is refused (server-side owner check)',
  test.prov('c2','c6','New Six',null,null,'host',false), '42501 not_owner');
select pg_temp.chk('ST06 validation: name, phone, purpose, role',
  test.prov('c1','c6','',null,null,'host',false) || ',' || test.prov('c1','c6','New Six','0501234567','shift_contact','host',false) || ',' ||
  test.prov('c1','c6','New Six','+966501234567',null,'host',false) || ',' || test.prov('c1','c6','New Six',null,null,'chef',false),
  '22023 invalid_name,22023 invalid_phone,22023 phone_purpose_required,22023 role_not_allowed');
select pg_temp.chk('ST07 owner creates a host by invite (with an optional phone and purpose)',
  (test.prov('c1','c6','New Six','+966501234567','shift_contact','host',false) ~ '^[0-9a-f-]{36}$')::text, 'true');
select pg_temp.chk('ST08 the new staff member holds the role at creation, no forced change on the invite path',
  (select a.role || '/' || s.must_change_password || '/' || s.phone_last4 from staff_profiles s
     join staff_restaurant_access a on a.staff_id = s.id where s.user_id = '00000000-0000-0000-0000-0000000000c6'), 'host/false/4567');
select pg_temp.chk('ST09 duplicate email (same auth user already staff in this org)',
  test.prov('c1','c6','Again',null,null,'host',false), '23505 duplicate_email');
select pg_temp.chk('ST10 the same person can join another org (its owner, its restaurant)',
  pg_temp.try($$select app.provision_staff('00000000-0000-0000-0000-0000000000c5','00000000-0000-0000-0000-0000000000c6',
                 '23000000-0000-0000-0000-00000000000b','New Six',null,null,'host',false)$$), 'ok');
select pg_temp.chk('ST11 create is audited with presence and length only (no name, no number)',
  (select (changes->>'event') || '/' || (changes->>'has_phone') || '/' || (changes->>'phone_len') || '/' ||
          (changes::text !~ '501234567|New Six')::text
     from audit_log where table_name = 'staff_profiles' and changes->>'event' = 'staff_created'
      and org_id = '13000000-0000-0000-0000-000000000001'), 'staff_created/true/13/true');

-- Hand-over path: no access until the password is changed (no Edge Function needed for the block)
select pg_temp.chk('ST12 owner creates a host by hand-over',
  (test.prov('c1','c7','New Seven',null,null,'host',true) ~ '^[0-9a-f-]{36}$')::text, 'true');
set role authenticated; select pg_temp.as_user('c7') \g /dev/null
select pg_temp.chk('ST13 before the password change: no access, status says so',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  (select must_change_password::text from public.get_my_account_status()), 'false/true');
select pg_temp.chk('ST14 complete_first_login is service-only',
  pg_temp.try($$select app.complete_first_login('00000000-0000-0000-0000-0000000000c7')$$), '42501 permission denied for function complete_first_login');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST15 complete_first_login (service) clears the flag once',
  app.complete_first_login('00000000-0000-0000-0000-0000000000c7')::text || '/' ||
  app.complete_first_login('00000000-0000-0000-0000-0000000000c7')::text, '1/0');
set role authenticated; select pg_temp.as_user('c7') \g /dev/null
select pg_temp.chk('ST16 after the change the host has access',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text, 'true');

-- Privacy: no client writes, phone closed, contact only via an audited reveal
select pg_temp.as_user('c1') \g /dev/null
select pg_temp.chk('ST17 even the owner cannot write staff_profiles directly',
  pg_temp.try($$update staff_profiles set display_name = 'X' where id = '33000000-0000-0000-0000-000000000003'$$),
  '42501 permission denied for table staff_profiles');
select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST18 a host cannot read a colleague''s phone (or last 4) from the table',
  pg_temp.try($$select phone_e164 from staff_profiles$$) || '/' || pg_temp.try($$select phone_last4 from staff_profiles$$),
  '42501 permission denied for table staff_profiles/42501 permission denied for table staff_profiles');
select pg_temp.chk('ST19 a host gets no staff list (no staff.view) and no reveal',
  (select count(*) from public.list_staff('23000000-0000-0000-0000-00000000000a'))::text || '/' ||
  pg_temp.try($$select * from public.reveal_staff_contact((select id from staff_profiles where user_id = '00000000-0000-0000-0000-0000000000c6'), 'shift_contact')$$),
  '0/P0002 not_found');
select pg_temp.chk('ST20 a member can reveal their own contact',
  pg_temp.val($$select email || '/' || coalesce(phone_e164, '-') from public.reveal_staff_contact('33000000-0000-0000-0000-000000000003', 'account_admin')$$),
  'host3@example.test/-');
select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST21 a manager (staff.view + staff.assign) lists names and roles with last 4 only',
  (select string_agg(display_name || ':' || role || ':' || coalesce(phone_last4, '-'), ',' order by display_name)
     from public.list_staff('23000000-0000-0000-0000-00000000000a') where display_name like 'New%'), 'New Seven:host:-,New Six:host:4567');
select pg_temp.chk('ST22 a manager reveals a host''s contact with a reason',
  pg_temp.val($$select email || '/' || phone_e164 from public.reveal_staff_contact((select staff_id from public.list_staff('23000000-0000-0000-0000-00000000000a') where display_name = 'New Six'), 'shift_contact')$$),
  'new6@example.test/+966501234567');
select pg_temp.chk('ST23 a reason code is required',
  pg_temp.try($$select * from public.reveal_staff_contact('33000000-0000-0000-0000-000000000003', 'curious')$$), '22023 invalid_reason');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST24 every reveal is audited with the reason and no values',
  (select string_agg(changes->>'reason' || ':' || (changes->>'self'), ',' order by id) from audit_log
    where changes->>'event' = 'staff_contact_revealed' and changes::text !~ '@|966'), 'account_admin:true,shift_contact:false');

-- Deactivation: immediate, removes assignments, never self, never an owner, never above the caller
set role authenticated; select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST25 a manager deactivates a host',
  pg_temp.try($$select public.deactivate_staff('33000000-0000-0000-0000-000000000004')$$), 'ok');
select pg_temp.as_user('c4') \g /dev/null
select pg_temp.chk('ST26 the deactivated host has no access on the next request (old JWT), and no assignments remain',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  coalesce(array_to_string(public.get_my_permissions('23000000-0000-0000-0000-00000000000a'), ','), '') || '/' ||
  (select count(*) from staff_restaurant_access)::text, 'false//0');
select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST27 a manager cannot deactivate themself, another manager, or the owner',
  pg_temp.try($$select public.deactivate_staff('33000000-0000-0000-0000-000000000002')$$) || ',' ||
  pg_temp.try($$select public.deactivate_staff('33000000-0000-0000-0000-000000000008')$$) || ',' ||
  pg_temp.try($$select public.deactivate_staff('33000000-0000-0000-0000-000000000001')$$),
  '42501 cannot_deactivate_self,42501 cannot_deactivate,42501 cannot_deactivate');
select pg_temp.chk('ST28 only the owner reactivates',
  pg_temp.try($$select public.reactivate_staff('33000000-0000-0000-0000-000000000004')$$), '42501 not_owner');
select pg_temp.as_user('c1') \g /dev/null
select pg_temp.chk('ST29 owner reactivates; no role comes back until assigned',
  pg_temp.try($$select public.reactivate_staff('33000000-0000-0000-0000-000000000004')$$) || '/' ||
  (select count(*) from staff_restaurant_access where staff_id = '33000000-0000-0000-0000-000000000004')::text, 'ok/0');
select pg_temp.chk('ST30 the owner cannot deactivate themself',
  pg_temp.try($$select public.deactivate_staff('33000000-0000-0000-0000-000000000001')$$), '42501 cannot_deactivate_self');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST31 the last active owner cannot be deactivated, even by the service',
  pg_temp.try($$update public.staff_profiles set is_active = false where id = '33000000-0000-0000-0000-000000000001'$$), '42501 last_owner');
select pg_temp.chk('ST32 owner status cannot be changed directly, even by the service',
  pg_temp.try($$update public.staff_profiles set org_role = 'owner' where id = '33000000-0000-0000-0000-000000000002'$$),
  '42501 owner_change_via_handover_only');

-- Rami (Low): even if clients were ever granted UPDATE, the flag cannot be used to self-promote.
begin;
grant update on public.staff_profiles to authenticated;
create policy zz_future_mistake on public.staff_profiles for update to authenticated using (true) with check (true);
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true) \g /dev/null
select set_config('tv.owner_change', 'on', true) \g /dev/null
select pg_temp.chk('ST32b a client role cannot change owner status, even with the flag set and an UPDATE grant',
  pg_temp.try($$update public.staff_profiles set org_role = 'owner' where id = '33000000-0000-0000-0000-000000000003'$$),
  '42501 owner_change_via_handover_only');
select pg_temp.chk('ST32d control: with that grant and policy the same client CAN update other columns (so ST32b reached the guard)',
  pg_temp.try($$update public.staff_profiles set display_name = 'Host Three' where id = '33000000-0000-0000-0000-000000000003'$$), 'ok');
rollback;
select pg_temp.chk('ST32c the temporary grant and policy are gone again',
  has_table_privilege('authenticated', 'public.staff_profiles', 'UPDATE')::text || '/' ||
  (select count(*) from pg_policies where policyname = 'zz_future_mistake')::text, 'false/0');

-- Owner hand-over (two-step)
set role authenticated; select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST33 a manager cannot nominate an owner',
  pg_temp.try($$select public.nominate_owner('33000000-0000-0000-0000-000000000002')$$), '42501 not_owner');
select pg_temp.as_user('c1') \g /dev/null
create temp table nom as select public.nominate_owner('33000000-0000-0000-0000-000000000002') as id;
grant select on nom to authenticated;
select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST34 only the nominee can accept',
  pg_temp.try($$select public.accept_owner_nomination((select id from nom))$$), 'P0002 not_found');
select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST35a the nominee accepts',
  pg_temp.try($$select public.accept_owner_nomination((select id from nom))$$), 'ok');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST35b they become owner, the nominator becomes a member',
  (select string_agg(display_name || '=' || org_role, ',' order by display_name) from staff_profiles
    where id in ('33000000-0000-0000-0000-000000000001','33000000-0000-0000-0000-000000000002')), 'Manager Two=owner,Owner One=member');
set role authenticated; select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST36 a nomination is single-use',
  pg_temp.try($$select public.accept_owner_nomination((select id from nom))$$), '22023 nomination_closed');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST37 both steps are audited',
  (select string_agg(changes->>'event', ',' order by id) from audit_log
    where changes->>'event' like 'owner_%' and org_id = '13000000-0000-0000-0000-000000000001'), 'owner_nominated,owner_handover_accepted');

-- Emergency recovery: service only, ticket required, logged
set role authenticated; select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST38 emergency_set_owner is not callable by clients',
  pg_temp.try($$select app.emergency_set_owner('33000000-0000-0000-0000-000000000008','INC-1')$$),
  '42501 permission denied for function emergency_set_owner');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST39a the service needs a ticket reference',
  pg_temp.try($$select app.emergency_set_owner('33000000-0000-0000-0000-000000000008','')$$) || '/' ||
  pg_temp.try($$select app.emergency_set_owner('33000000-0000-0000-0000-000000000008','INC-2041')$$), '22023 ticket_required/ok');
select pg_temp.chk('ST39b the recovery is logged with its ticket',
  (select changes->>'ticket' from audit_log where changes->>'event' = 'owner_emergency_recovery'), 'INC-2041');

-- Arabic role labels
set role authenticated; select pg_temp.as_user('c2') \g /dev/null
select pg_temp.chk('ST40 owner creates a role with an Arabic label; a rank-like Arabic label is refused',
  pg_temp.try($$select public.create_role('23000000-0000-0000-0000-00000000000a','floor_lead','Floor lead','{covers.view_exceptions}')$$) || '/' ||
  pg_temp.try($$select public.set_role_label_ar('23000000-0000-0000-0000-00000000000a','floor_lead','مسؤول الصالة')$$) || '/' ||
  pg_temp.try($$select public.set_role_label_ar('23000000-0000-0000-0000-00000000000a','floor_lead','المدير')$$) || '/' ||
  pg_temp.try($$select public.set_role_label_ar('23000000-0000-0000-0000-00000000000a','manager','مدير القسم')$$),
  'ok/ok/22023 reserved_role_label/42501 system_role_immutable');
select pg_temp.chk('ST40c create_role keeps its 0007aq signature (clients and QA detect it)',
  (to_regprocedure('public.create_role(uuid,text,text,text[])') is not null
   and to_regprocedure('public.rename_role(uuid,text,text)') is not null)::text, 'true');
select pg_temp.chk('ST40b the Arabic label is stored',
  (select display_name_ar from restaurant_roles where role_key = 'floor_lead'), 'مسؤول الصالة');

-- Notice gate: off until counsel approves and a version is published. Then (Umair, 18 Dec) staff created
-- before publication keep access for 7 days; staff created after it are blocked until they accept.
reset role; select pg_temp.svc() \g /dev/null
insert into staff_notice_versions (version, body_en, body_ar, published_at) values
  ('staff_notice.PENDING_COUNSEL_v0', 'Draft notice', 'مسودة الإشعار', now() - interval '30 days'),
  ('staff_notice.v1', 'Staff privacy notice', 'إشعار خصوصية الموظفين', now());
set role authenticated; select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST41 a published notice has no effect until the legal gate is open',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  coalesce((select notice_version from public.get_my_account_status()), 'none'), 'true/none');
reset role; select pg_temp.svc() \g /dev/null
update legal_gates set approved_at = now(), approved_by = 'counsel (test)' where gate = 'staff_privacy_notice_wording';
-- A host created after publication.
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000c9','new9@example.test');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('33000000-0000-0000-0000-000000000009','13000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000c9','Host Nine');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('33000000-0000-0000-0000-000000000009','23000000-0000-0000-0000-00000000000a','13000000-0000-0000-0000-000000000001','host');
set role authenticated; select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST42a existing staff keep access for 7 days from publication, and see the deadline',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  (select notice_version || ':' || notice_accepted || ':' ||
          (notice_due_by between now() + interval '6 days 23 hours' and now() + interval '7 days')
     from public.get_my_account_status()), 'true/staff_notice.v1:false:true');
select pg_temp.as_user('c9') \g /dev/null
select pg_temp.chk('ST42b staff created after publication are blocked until they accept',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  (select notice_accepted || ':' || (notice_due_by <= now()) from public.get_my_account_status()), 'false/false:true');
select pg_temp.chk('ST42c the new host accepts and gets access',
  pg_temp.try($$select public.accept_staff_notice('staff_notice.v1', 'en')$$), 'ok');
select pg_temp.chk('ST42d access after acceptance; nothing due',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  coalesce((select notice_due_by::text from public.get_my_account_status()), 'none'), 'true/none');
reset role; select pg_temp.svc() \g /dev/null
update staff_notice_versions set published_at = now() - interval '8 days' where version = 'staff_notice.v1';
set role authenticated; select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST42e after the 7-day grace, existing staff who have not accepted are blocked',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text, 'false');
select pg_temp.chk('ST43 only the current (latest published) version can be accepted',
  pg_temp.try($$select public.accept_staff_notice('staff_notice.PENDING_COUNSEL_v0', 'en')$$), '22023 not_current_notice');
select pg_temp.chk('ST44a accept the notice in Arabic',
  pg_temp.try($$select public.accept_staff_notice('staff_notice.v1', 'ar')$$), 'ok');
select pg_temp.chk('ST44b accepting restores access',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text, 'true');
reset role; select pg_temp.svc() \g /dev/null
insert into staff_notice_versions (version, body_en, body_ar, published_at) values
  ('staff_notice.v2', 'Staff privacy notice v2', 'إشعار خصوصية الموظفين ٢', now()),
  ('staff_notice.v3', 'Scheduled', 'مجدول', now() + interval '1 day');
set role authenticated; select pg_temp.as_user('c3') \g /dev/null
select pg_temp.chk('ST44c a new version re-prompts existing staff (within grace); a future-dated one is not yet in force',
  app.has_role('23000000-0000-0000-0000-00000000000a','host')::text || '/' ||
  (select notice_version || ':' || notice_accepted from public.get_my_account_status()), 'true/staff_notice.v2:false');
reset role; select pg_temp.svc() \g /dev/null
select pg_temp.chk('ST45 acceptances are append-only',
  pg_temp.try($$update staff_notice_acceptances set lang = 'en'$$), '42501 staff_notice_acceptances is append-only');

-- Audit stays content-free
select pg_temp.chk('ST46 staff audit rows hold no names, emails or phone numbers',
  (select count(*) from audit_log where table_name = 'staff_profiles'
     and changes::text ~* 'Owner One|Manager|Host (Three|Four)|New (Six|Seven)|@|\+966')::text, '0');
