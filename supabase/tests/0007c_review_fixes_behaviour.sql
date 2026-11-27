\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo (online booking open), Fatima (existing guest at Kilo), Leila (guest at Cielo only).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,booking_slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','kilo-jeddah',
  '{"online_booking":{"open":true,"max_party":8,"lead_minutes":60,"advance_days":30}}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo',null,'{}');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','Dinner','18:00','23:00',10);
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Fatima Al-Harbi','+966501112233','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Leila Nasser','+966507776655','20000000-0000-0000-0000-00000000000b');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()-interval '30 days','completed'),
 ('60000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '2 hours','confirmed');
create temp table k (name text primary key, v text);
grant all on k to authenticated, service_role;
insert into k select 'slot', (get_booking_page('kilo-jeddah', current_date + 2)->'slots'->0->>'starts_at');
create function pg_temp.req(p_name text, p_phone text, p_key text, p_client text, p_note text default null, p_consent boolean default false)
returns jsonb language sql as $$
  select create_booking_request('kilo-jeddah', (select v from k where name='slot')::timestamptz, 2, p_name, p_phone, null,
                                p_note, p_consent, p_key, p_client) $$;
grant execute on function pg_temp.req(text,text,text,text,text,boolean) to service_role;

set role service_role;
insert into k select 'r1', pg_temp.req('Impostor','+966501112233','key-c-0001','198.51.100.1','Severe peanut allergy',true)->>'request_ref';
insert into k select 'r2', pg_temp.req('Someone','+966507776655','key-c-0002','198.51.100.2')->>'request_ref';
do $$ begin perform pg_temp.req('NoClient','+966500000999','key-c-0003',null); raise exception 'C01 FAIL';
exception when invalid_parameter_value then raise notice 'C01 PASS client key is required (N-4): %', sqlerrm; end $$;
reset role;

-- N-1: assigning the guest directly is refused while the request is unlinked
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin update reservations set guest_id='50000000-0000-0000-0000-000000000001' where confirmation_code=(select v from k where name='r1'); raise exception 'C02 FAIL';
exception when insufficient_privilege then raise notice 'C02 PASS plain guest_id assignment on a web request refused (N-1)'; end $$;
-- N-2: setting the old bypass flag does nothing
do $$ begin perform set_config('app.confirming_request','on',false); end $$;
do $$ begin update reservations set status='confirmed' where confirmation_code=(select v from k where name='r1'); raise exception 'C03 FAIL';
exception when insufficient_privilege then raise notice 'C03 PASS client-set app.confirming_request is ignored (N-2)'; end $$;
do $$ begin perform set_config('app.arrival_rpc','on',false); end $$;
do $$ begin update reservations set arrived_count = 2 where id='60000000-0000-0000-0000-000000000009'; raise exception 'C04 FAIL';
exception when insufficient_privilege then raise notice 'C04 PASS client-set app.arrival_rpc is ignored (N-2)'; end $$;
do $$ begin update reservations set party_size = 6 where id='60000000-0000-0000-0000-000000000009'; raise exception 'C05 FAIL';
exception when insufficient_privilege then raise notice 'C05 PASS party_size still protected with the flag set'; end $$;
do $$ begin perform set_config('app.arrival_rpc','',false); end $$;
do $$ begin perform set_config('app.confirming_request','',false); end $$;

-- Match view: full name only for guests already linked to this restaurant
select 'C06 match, guest of this restaurant: ' || (booking_request_match((select id from reservations where confirmation_code=(select v from k where name='r1'))) - 'request_name' - 'guest_id' - 'health_consent')::text;
select 'C07 match, guest only at another property: ' || (booking_request_match((select id from reservations where confirmation_code=(select v from k where name='r2'))) - 'request_name' - 'guest_id' - 'health_consent')::text;
reset role;
select 'C08 match lookups audited without PII: ' || count(*) || ' rows, PII-free=' || bool_and(changes::text !~* 'fatima|leila|9665') from audit_log where table_name='booking_request_match';

-- L-1: consent keeps the request time
update booking_requests set created_at = now() - interval '2 hours' where reservation_id = (select id from reservations where confirmation_code=(select v from k where name='r1'));
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'C09 confirm via RPC still works: ' || (confirm_booking_request((select id from reservations where confirmation_code=(select v from k where name='r1')),'existing')->>'status');
reset role;
select 'C10 consent dated at the request, not at confirmation: ' || (c.recorded_at = b.created_at) || ', references the request: ' || (c.evidence like '%request ' || b.reservation_id || '%')
  from consents c join booking_requests b on b.linked_guest_id = c.guest_id where c.purpose='health_data_allergy';

-- M-1: peppered bucket keys
select 'C11 bucket key is not a plain SHA-256 of the phone: ' ||
  (not exists (select 1 from rpc_rate_limits where bucket like '%' || encode(sha256(convert_to('+966507776655','UTF8')),'hex')))
  || ', uses the HMAC: ' || exists (select 1 from rpc_rate_limits where bucket like '%' || app.hash_key('+966507776655'));
set role service_role;
do $$ begin perform 1 from app.secrets; raise exception 'C12 FAIL';
exception when insufficient_privilege then raise notice 'C12 PASS even service_role cannot read the pepper'; end $$;
reset role;

-- no_show after arrivals refused
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'C13 1 of 4 arrive: ' || (record_arrival('60000000-0000-0000-0000-000000000009',1,'key-c13-0001')->>'arrived_count');
do $$ begin update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000009'; raise exception 'C14 FAIL';
exception when invalid_parameter_value then raise notice 'C14 PASS no_show refused once a guest has arrived'; end $$;
reset role;

-- N-5: purge scheduling present when pg_cron exists
do $$ declare n int; begin
  if exists (select 1 from pg_extension where extname='pg_cron') then
    execute 'select count(*) from cron.job where jobname like ''tv_purge_%''' into n;
    raise notice 'C15 % cron purge jobs scheduled (expect 3)', n;
  else
    raise notice 'C15 pg_cron not installed here: purges are a deploy checklist item';
  end if; end $$;
