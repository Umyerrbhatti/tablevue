\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ag (L-1): every health-note delete is audited without content.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
update restaurants set timezone = test.midday_tz();
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',2,now()+interval '5 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,now()+interval '6 minutes','confirmed');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 1','peanuts','anaphylaxis',true,'Carries pen in bag','in_person','v1') \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000002','Seat 2','milk','mild',false,null,'in_person','v1') \g /dev/null
do $$ begin delete from reservation_health_notes; raise notice 'HD01 FAIL';
exception when insufficient_privilege then raise notice 'HD01 PASS a client cannot delete health notes'; end $$;
reset role;
do $$ begin delete from reservation_health_notes where reservation_id = '60000000-0000-0000-0000-000000000001'; raise notice 'HD02 FAIL';
exception when insufficient_privilege then raise notice 'HD02 PASS a direct DELETE is refused even for the owner (purge, not delete)'; end $$;
-- Cascade: the booking is deleted.
delete from reservations where id = '60000000-0000-0000-0000-000000000001';
select pg_temp.chk('HD03 cascade delete audited (DELETE, via cascade, seat kept)',
  (select action || '/' || (changes->>'via') || '/' || (changes->>'seat_label') || '/' || (changes->>'reservation_id')
     from audit_log where table_name='reservation_health_notes' and action='DELETE'),
  'DELETE/cascade/Seat 1/60000000-0000-0000-0000-000000000001');
-- Erasure path.
begin;
select set_config('app.erasure', 'on', true) \g /dev/null
delete from reservations where id = '60000000-0000-0000-0000-000000000002';
commit;
select pg_temp.chk('HD04 erasure delete audited as via erasure',
  (select string_agg(changes->>'via', ',' order by id) from audit_log where table_name='reservation_health_notes' and action='DELETE'), 'cascade,erasure');
select pg_temp.chk('HD05 no health content in any health-note audit row',
  (select count(*)::text from audit_log where table_name='reservation_health_notes' and changes::text ~* 'peanut|milk|anaphylaxis|mild|pen in bag'), '0');
select pg_temp.chk('HD06 every note ever created has a matching DELETE row (none lost)',
  (select (count(*) filter (where action='INSERT') = count(*) filter (where action='DELETE'))::text
     from audit_log where table_name='reservation_health_notes'), 'true');
