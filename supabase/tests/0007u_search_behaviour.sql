\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007u: dashboard search (name, phone suffix, code, table) with masked phones and audited reveal.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Layla Haddad','+966500004321','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Omar Saleh','+966500009876','20000000-0000-0000-0000-00000000000a');
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T12',4);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '1 minute','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',4,now()+interval '2 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '5 days','confirmed');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000001');
create temp table c as select confirmation_code v from reservations where id='60000000-0000-0000-0000-000000000002';
grant select on c to authenticated;
create or replace function pg_temp.s(q text) returns text language sql as $$
  select coalesce(string_agg(guest_name || '/' || phone_masked || '/' || matched_on, ',' order by starts_at), '')
    from public.search_reservations('20000000-0000-0000-0000-00000000000a', q) $$;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('SE01 name (partial, any case), today only', pg_temp.s('layla'), 'Layla Haddad/••••4321/name');
select pg_temp.chk('SE02 phone suffix (last 4)', pg_temp.s('9876'), 'Omar Saleh/••••9876/phone');
select pg_temp.chk('SE03 phone suffix with spaces and +', pg_temp.s('+966 50000 9876'), 'Omar Saleh/••••9876/phone');
select pg_temp.chk('SE04 confirmation code', pg_temp.s((select lower(v) from c)), 'Omar Saleh/••••9876/code');
select pg_temp.chk('SE05 current table label', pg_temp.s('t12'), 'Omar Saleh/••••9876/table');
select pg_temp.chk('SE06 masked phone only: the full number never appears',
  (select count(*)::text from public.search_reservations('20000000-0000-0000-0000-00000000000a','9876')
    where phone_masked ~ '96650'), '0');
select pg_temp.chk('SE07 date range: a later booking is found when the range covers it',
  (select count(*)::text from public.search_reservations('20000000-0000-0000-0000-00000000000a','Layla',
     app.business_date('20000000-0000-0000-0000-00000000000a', now()), app.business_date('20000000-0000-0000-0000-00000000000a', now()) + 7)), '2');
select pg_temp.chk('SE08 fewer than 4 digits is not a phone search', pg_temp.s('321'), '');
select pg_temp.chk('SE09 a wildcard-only query matches nothing (not every guest)', pg_temp.s('%%'), '');
do $$ begin perform public.search_reservations('20000000-0000-0000-0000-00000000000a','a'); raise notice 'SE10 FAIL';
exception when sqlstate '22023' then raise notice 'SE10 PASS query needs at least 2 characters'; end $$;
-- Reveal: hosts refused (logged), manager allowed (logged without the number).
select pg_temp.chk('SE11 host cannot reveal the full phone',
  (public.reveal_guest_phone('60000000-0000-0000-0000-000000000001')->>'result'), 'not_found');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('SE12 manager reveals the full phone',
  (public.reveal_guest_phone('60000000-0000-0000-0000-000000000001')->>'phone'), '+966500004321');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform public.search_reservations('20000000-0000-0000-0000-00000000000a','Layla'); raise notice 'SE13 FAIL';
exception when sqlstate 'P0002' then raise notice 'SE13 PASS host of another restaurant cannot search it'; end $$;
reset role;
select pg_temp.chk('SE14 reveal audited: 1 ACCESS (manager), 1 DENIED (host)',
  (select string_agg(action, ',' order by action) from audit_log where table_name='phone_reveal'), 'ACCESS,DENIED');
select pg_temp.chk('SE15 no phone number in the audit log',
  (select count(*)::text from audit_log where changes::text ~ '96650'), '0');
