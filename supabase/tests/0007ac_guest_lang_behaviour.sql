\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ac: guest_lang set from the booking request, lang/dir returned to the guest page.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,booking_slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','kilo-jeddah',
  '{"online_booking":{"open":true,"max_party":8,"lead_minutes":60,"advance_days":30,"max_pending_holds":4,"pending_hold_minutes":20}}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo',null,'{}');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','Dinner','18:00','23:00',10);
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Huda Saleh','+966501112233');
create temp table k (name text primary key, v text);
grant all on k to authenticated, service_role;
insert into k select 'slot', (get_booking_page('kilo-jeddah', current_date + 2)->'slots'->0->>'starts_at');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
set role service_role;
insert into k select 'ar', public.create_booking_request('kilo-jeddah', (select v from k where name='slot')::timestamptz, 2, 'Noura', '+966501110001',
  null, null, false, 'key-lang-0001', 'client-lang-1', 'ar')->>'request_ref';
insert into k select 'none', public.create_booking_request('kilo-jeddah', (select v from k where name='slot')::timestamptz, 2, 'Sam', '+966501110002',
  null, null, false, 'key-lang-0002', 'client-lang-2')->>'request_ref';
do $$ begin perform public.create_booking_request('kilo-jeddah', (select v from k where name='slot')::timestamptz, 2, 'X', '+966501110003',
  null, null, false, 'key-lang-0003', 'client-lang-3', 'fr'); raise notice 'GL03 FAIL';
exception when sqlstate '22023' then raise notice 'GL03 PASS unsupported language refused'; end $$;
reset role;
select pg_temp.chk('GL01 booking request in Arabic stores guest_lang ar', (select guest_lang from reservations where confirmation_code=(select v from k where name='ar')), 'ar');
select pg_temp.chk('GL02 the 10-argument request is unchanged (no language)', coalesce((select guest_lang from reservations where confirmation_code=(select v from k where name='none')), 'null'), 'null');
update reservations set status='confirmed' where confirmation_code in ((select v from k where name='ar'), (select v from k where name='none'));
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into k select 'tok_ar', public.issue_guest_token((select id from reservations where confirmation_code=(select v from k where name='ar')));
insert into k select 'tok_none', public.issue_guest_token((select id from reservations where confirmation_code=(select v from k where name='none')));
reset role;
set role service_role;
select pg_temp.chk('GL04 guest page gets lang ar / dir rtl', (select (j->>'lang') || '/' || (j->>'dir') || '/' || (j->>'ref' is not null)::text from public.get_guest_reservation((select v from k where name='tok_ar')) j), 'ar/rtl/true');
select pg_temp.chk('GL05 no language: default en / ltr', (select (j->>'lang') || '/' || (j->>'dir') from public.get_guest_reservation((select v from k where name='tok_none')) j), 'en/ltr');
select pg_temp.chk('GL06 invalid token still returns null', coalesce(public.get_guest_reservation('not-a-token')::text, 'null'), 'null');
reset role;
update restaurants set settings = settings || '{"public":{"default_lang":"ar"}}' where slug='kilo-jed';
set role service_role;
select pg_temp.chk('GL07 restaurant default language applies when the booking has none', (select j->>'dir' from public.get_guest_reservation((select v from k where name='tok_none')) j), 'rtl');
reset role;
select pg_temp.chk('GL08 token use is counted once per page load (base not called twice)',
  (select use_count::text from reservation_guest_tokens t join reservations r on r.id=t.reservation_id where r.confirmation_code=(select v from k where name='ar')), '1');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
update reservations set guest_lang='en' where confirmation_code=(select v from k where name='ar');
select pg_temp.chk('GL09 staff can read and correct guest_lang', (select guest_lang from reservations where confirmation_code=(select v from k where name='ar')), 'en');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.get_guest_reservation('x'); raise notice 'GL10 FAIL';
exception when insufficient_privilege then raise notice 'GL10 PASS staff cannot call the guest-page RPC (grants unchanged)'; end $$;
reset role;
select pg_temp.chk('GL11 anon cannot call the guest-page RPC or the lang overload directly',
  (has_function_privilege('anon','public.get_guest_reservation(text)','execute')
   or has_function_privilege('anon','public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text, text)','execute'))::text, 'false');
