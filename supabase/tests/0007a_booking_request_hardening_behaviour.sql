\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo (online booking open, cap 10 per 30 min, max 4 pending holds), existing guest Huda.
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
insert into k select 'slot2', (get_booking_page('kilo-jeddah', current_date + 2)->'slots'->2->>'starts_at');
create function pg_temp.req(p_name text, p_phone text, p_party int, p_key text, p_note text default null,
                            p_consent boolean default false, p_slot text default 'slot', p_client text default null)
returns jsonb language sql as $$
  select create_booking_request('kilo-jeddah', (select v from k where name = p_slot)::timestamptz, p_party, p_name,
                                p_phone, null, p_note, p_consent, p_key, coalesce(p_client, 'client-' || p_key)) $$;
grant execute on function pg_temp.req(text,text,int,text,text,boolean,text,text) to service_role;

-- ---------- R-02: an anonymous request never touches an existing profile ----------
set role service_role;
insert into k select 'r1', pg_temp.req('Someone Else','+966 50 111 2233',2,'key-r02-0001','Severe nut allergy',true)->>'request_ref';
reset role;
select 'H01 request with an existing guest''s phone: guest_id on booking=' || coalesce(guest_id::text,'null')
  || ', profile consents=' || (select count(*) from consents where guest_id='50000000-0000-0000-0000-000000000001')
  || ', profile tags=' || (select count(*) from guest_tags where guest_id='50000000-0000-0000-0000-000000000001')
  || ' (expect null, 0, 0)'
  from reservations where confirmation_code = (select v from k where name='r1');
select 'H02 contact details and consent held on the request: ' || (phone_e164 = '+966501112233') || '/' || health_consent
  from booking_requests b join reservations r on r.id = b.reservation_id where r.confirmation_code = (select v from k where name='r1');
select 'H03 guests table unchanged: ' || count(*) || ' (expect 1)' from guests;

-- Host flow
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin update reservations set status='confirmed' where confirmation_code=(select v from k where name='r1'); raise exception 'H04 FAIL';
exception when insufficient_privilege then raise notice 'H04 PASS plain status update cannot accept a web request'; end $$;
select 'H05 match view: ' || (select jsonb_build_object('phone_matches_guest', m->'phone_matches_guest', 'name_matches', m->'name_matches', 'guest_name', m->'guest_name')::text
  from (select booking_request_match(id) m from reservations where confirmation_code=(select v from k where name='r1')) x)
  || ' (expect phone match true, name match false)';
do $$ begin perform confirm_booking_request((select id from reservations where confirmation_code=(select v from k where name='r1')),'new'); raise exception 'H06 FAIL';
exception when invalid_parameter_value then raise notice 'H06 PASS cannot create a duplicate profile for a known phone: %', sqlerrm; end $$;
reset role;
-- Host B (other restaurant) cannot see or confirm Kilo's request
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
do $$ begin perform confirm_booking_request((select id from reservations where confirmation_code=(select v from k where name='r1')),'existing'); raise exception 'H07 FAIL';
exception when no_data_found then raise notice 'H07 PASS host of another restaurant gets not_found'; end $$;
reset role;
-- Host A confirms after checking it is really Huda
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'H08 confirm (existing): ' || (confirm_booking_request((select id from reservations where confirmation_code=(select v from k where name='r1')),'existing')->>'status');
reset role;
select 'H09 after confirm: linked=' || (r.guest_id = '50000000-0000-0000-0000-000000000001')
  || ', consent on profile=' || (select count(*) from consents where guest_id='50000000-0000-0000-0000-000000000001' and purpose='health_data_allergy')
  || ', request copy cleared=' || (b.full_name is null and b.phone_e164 is null)
  from reservations r join booking_requests b on b.reservation_id = r.id where r.confirmation_code=(select v from k where name='r1');

-- New guest path
set role service_role;
insert into k select 'r2', pg_temp.req('Omar Fayez','+966507778899',2,'key-r02-0002')->>'request_ref';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'H10 confirm (new guest): ' || (confirm_booking_request((select id from reservations where confirmation_code=(select v from k where name='r2')),'new','booked')->>'status');
reset role;
select 'H11 new profile created only on confirm: ' || count(*) || ' (expect 1)' from guests where phone_e164='+966507778899';

-- ---------- R-03: idempotency ----------
set role service_role;
select 'H12 replay same payload returns the real status: ' || (pg_temp.req('Omar Fayez','+966507778899',2,'key-r02-0002')->>'status') || ' (expect booked)';
do $$ begin perform pg_temp.req('Omar Fayez','+966507778899',6,'key-r02-0002'); raise exception 'H13 FAIL';
exception when sqlstate 'TV409' then raise notice 'H13 PASS same key, different party size: %', sqlerrm; end $$;
reset role;

-- ---------- R-01: holds expire; open holds capped; per-client limit ----------
set role service_role;
select 'H14 hold 1: ' || (pg_temp.req('Spam One','+966500000001',4,'key-r01-0001',null,false,'slot2')->>'status');
select 'H15 hold 2: ' || (pg_temp.req('Spam Two','+966500000002',4,'key-r01-0002',null,false,'slot2')->>'status');
select 'H16 slot2 offered for 4 more while holds are live (cap 10, 8 held): ' ||
  exists (select 1 from jsonb_array_elements(get_booking_page('kilo-jeddah', current_date + 2, 4)->'slots') s
           where s->>'starts_at' = (select v from k where name='slot2')) || ' (expect false)';
reset role;
update reservations set created_at = now() - interval '21 minutes' where source='website' and status='pending';
set role service_role;
select 'H17 after the 20-min hold the slot is offered again: ' ||
  exists (select 1 from jsonb_array_elements(get_booking_page('kilo-jeddah', current_date + 2, 4)->'slots') s
           where s->>'starts_at' = (select v from k where name='slot2')) || ' (expect true)';
select 'H18 expired holds stay pending for the host to review: ' || count(*) || ' (expect 2)' from reservations where source='website' and status='pending';
select 'H19 holds 3-6: ' || string_agg(pg_temp.req('Spam '||i,'+96650000010'||i,1,'key-r01-01'||i||'xx')->>'status', ',') from generate_series(1,4) i;
do $$ begin perform pg_temp.req('Spam 7','+966500000107',1,'key-r01-0107xx'); raise exception 'H20 FAIL';
exception when sqlstate 'TV429' then raise notice 'H20 PASS open holds capped per restaurant'; end $$;
reset role;
update reservations set created_at = now() - interval '21 minutes' where source='website' and status='pending';
update restaurants set settings = jsonb_set(settings, '{online_booking,max_pending_holds}', '20') where slug='kilo-jed';
set role service_role;
select 'H21 client key 1-5: ' || string_agg(pg_temp.req('Bot '||i,'+96650000020'||i,1,'key-cl-0000'||i,null,false,'slot','203.0.113.7')->>'status', ',') from generate_series(1,5) i;
reset role;
update reservations set created_at = now() - interval '21 minutes' where source='website' and status='pending';
set role service_role;
do $$ begin perform pg_temp.req('Bot 6','+966500000206',1,'key-cl-00006',null,false,'slot','203.0.113.7'); raise exception 'H22 FAIL';
exception when sqlstate 'TV429' then raise notice 'H22 PASS per-client limit (5 per hour) with rotating phones'; end $$;
reset role;
select 'H23 no raw phone or IP in rate-limit buckets: ' ||
  (not exists (select 1 from rpc_rate_limits where bucket ~ '\+?9665|203\.0\.113')) || ' (expect true)';

-- ---------- R-04 / R-05 / R-06 ----------
create table public.zz_future_table (id int);
select 'H24 a table created later has no TRUNCATE for service_role: ' || (not has_table_privilege('service_role','public.zz_future_table','truncate'));
drop table public.zz_future_table;
set role service_role;
do $$ declare t text; begin
  foreach t in array array['reservation_guest_tokens','booking_request_keys','booking_requests','pos_sync_state'] loop
    begin execute format('truncate public.%I', t); raise exception 'H25 FAIL: % truncated', t;
    exception when insufficient_privilege then null; end;
  end loop; raise notice 'H25 PASS service_role cannot TRUNCATE tokens, request keys, requests, POS sync state'; end $$;
reset role;
do $$ begin truncate public.booking_requests; raise exception 'H26 FAIL';
exception when insufficient_privilege then raise notice 'H26 PASS even the owner cannot TRUNCATE booking_requests'; end $$;
select 'H27 every append-only/protected table has a TRUNCATE guard: ' || coalesce(string_agg(c.relname, ','), 'all guarded')
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind = 'r'
   and exists (select 1 from pg_trigger tg join pg_proc p on p.oid = tg.tgfoid
                where tg.tgrelid = c.oid and p.proname in ('forbid_change','guest_tokens_protect'))
   and not exists (select 1 from pg_trigger tg join pg_proc p on p.oid = tg.tgfoid
                    where tg.tgrelid = c.oid and p.proname = 'forbid_truncate');
insert into rpc_rate_limits values ('old-bucket', now() - interval '3 days', 1);
set role service_role;
select 'H28 purge_rate_limits removed old windows: ' || (app.purge_rate_limits() >= 1);
reset role;
update reservations set starts_at = now() - interval '31 days', ends_at = now() - interval '30 days' - interval '22 hours'
 where confirmation_code = (select v from k where name='r1');   -- linked request: nothing to purge
insert into k select 'r3', confirmation_code from reservations r join booking_requests b on b.reservation_id = r.id
 where b.linked_at is null order by r.created_at limit 1;
alter table reservations disable trigger user;
update reservations set starts_at = now() - interval '40 days', ends_at = now() - interval '40 days' + interval '2 hours'
 where confirmation_code = (select v from k where name='r3');
alter table reservations enable trigger user;
set role service_role;
select 'H29 purge_booking_requests clears contact details of stale unconfirmed requests: ' || app.purge_booking_requests() || ' (expect 1)';
reset role;
select 'H30 purged request keeps no contact data: ' || (full_name is null and phone_e164 is null)
  from booking_requests b join reservations r on r.id = b.reservation_id where r.confirmation_code = (select v from k where name='r3');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform app.purge_booking_requests(); raise exception 'H31 FAIL';
exception when insufficient_privilege then raise notice 'H31 PASS staff cannot run purges'; end $$;
do $$ begin perform 1 from booking_requests; raise exception 'H32 FAIL';
exception when insufficient_privilege then raise notice 'H32 PASS staff cannot read raw booking requests'; end $$;
reset role;
