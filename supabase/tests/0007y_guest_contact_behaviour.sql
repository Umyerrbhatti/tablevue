\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007y (SR1): guests.phone_e164 / email are not readable by clients; managers reveal through an audited RPC.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Mgr B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('GC01 host creates a guest through upsert_guest',
  (public.upsert_guest('20000000-0000-0000-0000-00000000000a','Layla Haddad','+966500004321','layla@example.com') is not null)::text, 'true');
do $$ begin perform phone_e164 from guests; raise notice 'GC02 FAIL';
exception when insufficient_privilege then raise notice 'GC02 PASS host cannot select guests.phone_e164'; end $$;
do $$ begin perform email from guests; raise notice 'GC03 FAIL';
exception when insufficient_privilege then raise notice 'GC03 PASS host cannot select guests.email'; end $$;
do $$ begin perform 1 from guests where phone_e164 like '+9665%'; raise notice 'GC04 FAIL';
exception when insufficient_privilege then raise notice 'GC04 PASS host cannot filter on the phone (no oracle)'; end $$;
do $$ begin perform * from guests; raise notice 'GC05 FAIL';
exception when insufficient_privilege then raise notice 'GC05 PASS select * is refused (contact columns included)'; end $$;
select pg_temp.chk('GC06 host reads the safe columns: name, last 4, has_email',
  (select full_name || '/' || phone_last4 || '/' || has_email from guests), 'Layla Haddad/4321/true');
update guests set phone_e164 = '+966500009999';
select pg_temp.chk('GC07 host can still correct a phone number (column UPDATE kept)', (select phone_last4 from guests), '9999');
select pg_temp.chk('GC08 host cannot reveal contact', public.reveal_guest_contact((select id from guests), 'call_guest')->>'result', 'not_found');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
select pg_temp.chk('GC09 manager of an unrelated restaurant cannot reveal',
  public.reveal_guest_contact((select id from guests where full_name = 'Layla Haddad' limit 1), 'call_guest')->>'result', 'not_found');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('GC10 manager reveals phone and email',
  (select (j->>'phone') || '/' || (j->>'email') from public.reveal_guest_contact((select id from guests), 'call_guest') j), '+966500009999/layla@example.com');
do $$ begin perform public.reveal_guest_contact((select id from guests), 'curious'); raise notice 'GC13 FAIL';
exception when sqlstate '22023' then raise notice 'GC13 PASS reveal needs a valid reason code'; end $$;
reset role;
select pg_temp.chk('GC14 audit rows carry the reason code', (select string_agg(distinct changes->>'reason_code', ',') from audit_log where table_name='contact_reveal'), 'call_guest');
select pg_temp.chk('GC11 reveals audited (ACCESS 1, DENIED 2) without the values',
  (select count(*) filter (where action='ACCESS') || '/' || count(*) filter (where action='DENIED') || '/' || bool_or(changes::text ~ '96650|layla@')::text
     from audit_log where table_name='contact_reveal'), '1/2/false');
select pg_temp.chk('GC12 anon has no column access to guests',
  (has_column_privilege('anon','public.guests','phone_e164','select') or has_column_privilege('anon','public.guests','full_name','select'))::text, 'false');
