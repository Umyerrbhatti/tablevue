\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007q2: waitlist W-a (no client read of the phone, audited manager reveal), W-b (name cleared at 24 h), W-c (rate limit).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
create temp table k (n text primary key, v uuid); grant all on k to authenticated, service_role;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into k select 'w1', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Layla Haddad',3,'+966500004321',15);
insert into k select 'w2', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Omar Saleh',2,'+966500009876');
do $$ begin perform phone_e164 from waitlist_entries; raise notice 'WP01 FAIL';
exception when insufficient_privilege then raise notice 'WP01 PASS host cannot select waitlist phone_e164'; end $$;
do $$ begin perform * from waitlist_entries; raise notice 'WP02 FAIL';
exception when insufficient_privilege then raise notice 'WP02 PASS select * refused (phone included)'; end $$;
do $$ begin perform 1 from waitlist_entries where phone_e164 like '+9665%'; raise notice 'WP03 FAIL';
exception when insufficient_privilege then raise notice 'WP03 PASS host cannot filter on the phone'; end $$;
select pg_temp.chk('WP04 host reads name and last 4', (select party_name || '/' || phone_last4 from waitlist_entries where id=(select v from k where n='w1')), 'Layla Haddad/4321');
select pg_temp.chk('WP05 host reveal with call_guest refused (not_found)', public.reveal_waitlist_phone((select v from k where n='w1'), 'call_guest')->>'result', 'not_found');
select pg_temp.chk('WP05b host reveals with table_ready', public.reveal_waitlist_phone((select v from k where n='w2'), 'table_ready')->>'phone', '+966500009876');
do $$ begin perform public.reveal_waitlist_phone((select v from k where n='w1'), 'curious'); raise notice 'WP06 FAIL';
exception when sqlstate '22023' then raise notice 'WP06 PASS reveal needs a reason code'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('WP07 manager reveals the full number', public.reveal_waitlist_phone((select v from k where n='w1'), 'table_ready')->>'phone', '+966500004321');
reset role;
select pg_temp.chk('WP08 reveals audited ACCESS/DENIED with reason, never the number',
  (select count(*) filter (where action='ACCESS') || '/' || count(*) filter (where action='DENIED') || '/' || bool_or(changes::text ~ '96650')::text
     || '/' || string_agg(distinct changes->>'reason_code', ',') from audit_log where table_name='waitlist_phone_reveal'), '2/1/false/call_guest,table_ready');
-- W-b: 24 h purge clears the phone and the name.
update waitlist_entries set created_at = now() - interval '25 hours' where id=(select v from k where n='w1');
select pg_temp.chk('WP09 purge touches only entries older than 24 h', app.purge_waitlist_phones()::text, '1');
select pg_temp.chk('WP10 old entry: name Walk-in, phone and last 4 cleared, both stamps set',
  (select party_name || '/' || coalesce(phone_e164,'null') || '/' || coalesce(phone_last4,'null') || '/' || (phone_purged_at is not null) || '/' || (party_name_purged_at is not null)
     from waitlist_entries where id=(select v from k where n='w1')), 'Walk-in/null/null/true/true');
select pg_temp.chk('WP11 recent entry untouched', (select party_name || '/' || phone_last4 from waitlist_entries where id=(select v from k where n='w2')), 'Omar Saleh/9876');
select pg_temp.chk('WP12 purge is idempotent', app.purge_waitlist_phones()::text, '0');
select pg_temp.chk('WP13 audit keeps no name or phone text',
  (select count(*)::text from audit_log where table_name='waitlist_entries' and changes::text ~* 'layla|96650'), '0');
-- W-c: rate limit.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ declare i int; begin
  for i in 1..40 loop perform public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Party '||i,2); end loop;
  raise notice 'WP14 FAIL';
exception when sqlstate 'TV429' then raise notice 'WP14 PASS add_to_waitlist is rate limited (30/min per user)'; end $$;
reset role;
-- 0007ap R3: waitlist seating obeys the cover cap like every staff booking.
update service_periods set covers_cap_per_30 = 1;
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30)
select id, 'All day', '00:00', '23:59', 1 from restaurants where not exists (select 1 from service_periods);
update restaurants set timezone = test.midday_tz();
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-0000000000f1','20000000-0000-0000-0000-00000000000a','TF1',6) on conflict do nothing;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into k select 'w9', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Cap Test',4,null);
do $$ begin perform public.seat_waitlist_entry((select v from pg_temp.k where n='w9'), array['40000000-0000-0000-0000-0000000000f1']::uuid[], 'wp-seat-w9-0001');
  raise notice 'WP15 FAIL';
exception when sqlstate '22023' then raise notice 'WP15 % ', case when sqlerrm ~ 'over_cover_cap' then 'PASS a host cannot seat a waitlist party over the cover cap (0007ap R3)' else 'FAIL got: ' || sqlerrm end; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('WP16 a manager seats it with an override reason (recorded)',
  public.seat_waitlist_entry((select v from k where n='w9'), array['40000000-0000-0000-0000-0000000000f1']::uuid[], 'wp-seat-w9-0002', 'large_party_agreed')->>'result', 'seated');
reset role;
select pg_temp.chk('WP17 the seated walk-in is a walk_in booking with an override row',
  (select r.source || '/' || o.reason_code from waitlist_entries w join reservations r on r.id = w.reservation_id
     join reservation_overrides o on o.reservation_id = r.id where w.party_name = 'Cap Test'), 'walk_in/large_party_agreed');
