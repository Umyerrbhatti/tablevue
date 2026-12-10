\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo (A, online booking open) and Cielo (B). Host A, host B, owner.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,booking_slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','kilo-jeddah',
  '{"business_day_cutoff_hour":4,"guest_link_ttl_hours":24,
    "online_booking":{"open":true,"max_party":8,"lead_minutes":60,"advance_days":30,"contact":"phone","large_msg":"Call us for {max}+"},
    "public":{"address":"King Abdullah Rd","phone":"+966120000000","email":"book@kilo.example","maps_query":"Kilo Jeddah"}}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','cielo','{"online_booking":{"open":false}}');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','Dinner','18:00','01:00',10);
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-00000000000a','20000000-0000-0000-0000-00000000000a','T8',4);
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'booked'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '2 days','confirmed');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-00000000000a');
create temp table tok (name text primary key, v text);
grant all on tok to authenticated, service_role;

-- ---------- contract ----------
do $$ begin update reservations set status='left' where id='60000000-0000-0000-0000-000000000002'; raise exception 'G01 FAIL';
exception when check_violation then raise notice 'G01 PASS legacy status "left" rejected'; end $$;
do $$ begin update reservations set status='done' where id='60000000-0000-0000-0000-000000000002'; raise exception 'G02 FAIL';
exception when check_violation then raise notice 'G02 PASS "done" rejected, canonical is completed'; end $$;
do $$ begin insert into reviews (reservation_id,rating,source) values ('60000000-0000-0000-0000-000000000002',4,'guest-sms'); raise exception 'G03 FAIL';
exception when check_violation then raise notice 'G03 PASS SMS channel rejected'; end $$;
do $$ begin update restaurants set settings = settings || '{"online_booking":{"contact":"sms"}}' where slug='cielo'; raise exception 'G04 FAIL';
exception when check_violation then raise notice 'G04 PASS online_booking.contact=sms rejected'; end $$;
do $$ begin update restaurants set settings = settings || '{"guest_link_ttl_hours":500}' where slug='cielo'; raise exception 'G05 FAIL';
exception when check_violation then raise notice 'G05 PASS link lifetime above 168 h rejected'; end $$;

-- ---------- issue ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000001'); raise exception 'G06 FAIL';
exception when invalid_parameter_value then raise notice 'G06 PASS no link for an unconfirmed booking'; end $$;
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000001';
insert into tok values ('t1', issue_guest_token('60000000-0000-0000-0000-000000000001'));
select 'G07 token is 22-char base64url: ' || (v ~ '^[A-Za-z0-9_-]{22}$') from tok where name='t1';
insert into tok values ('t2', issue_guest_token('60000000-0000-0000-0000-000000000001'));
reset role;
select 'G08 reissue leaves exactly one active token: ' || count(*) from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001' and revoked_at is null;
select 'G09 only the hash is stored (no text column, hash matches): ' ||
  (not exists (select 1 from information_schema.columns where table_name='reservation_guest_tokens' and data_type in ('text','character varying') and column_name <> 'revoke_reason'))
  || '/' || exists (select 1 from reservation_guest_tokens g, tok where tok.name='t2' and g.token_hash = sha256(convert_to(tok.v,'UTF8')));
select 'G10 expiry = end of the booking''s business day (0007af N3): ' || (expires_at = app.business_day_end(r.restaurant_id, r.starts_at)) from reservation_guest_tokens g join reservations r on r.id=g.reservation_id where g.revoked_at is null and r.id='60000000-0000-0000-0000-000000000001';

-- ---------- check-in ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'G11 old (reissued) token: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='t1'))->>'result');
select 'G12 case-altered token: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select upper(v) from tok where name='t2'))->>'result');
select 'G13 valid token, host confirms 4 arriving (0007b: count is explicit): ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='t2'),4,'key-g13-0001'))::text;
select 'G14 second scan (lookup): ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='t2'))->>'result');
insert into tok values ('t3', issue_guest_token('60000000-0000-0000-0000-000000000002'));
select 'G15 booking in 2 days: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='t3'))->>'result');
do $$ begin perform check_in_by_token('20000000-0000-0000-0000-00000000000b','x'); raise exception 'G16 FAIL';
exception when insufficient_privilege then raise notice 'G16 PASS host A cannot scan for Cielo'; end $$;
do $$ begin perform 1 from reservation_guest_tokens; raise exception 'G17 FAIL';
exception when insufficient_privilege then raise notice 'G17 PASS staff cannot read the token table'; end $$;
do $$ begin perform get_guest_reservation('x'); raise exception 'G18 FAIL';
exception when insufficient_privilege then raise notice 'G18 PASS staff cannot call the guest-page RPC'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
select 'G19 host B scanning Kilo code at Cielo: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000b',(select v from tok where name='t2'))->>'result');
reset role;

-- ---------- guest page ----------
set role service_role;
select 'G20 guest page keys: ' || (select string_agg(k, ',' order by k) from jsonb_object_keys(get_guest_reservation((select v from tok where name='t3'))) k);
select 'G21 status of a confirmed booking: ' || (get_guest_reservation((select v from tok where name='t3'))->>'status')
  || ', ref is TV- code not token: ' || ((get_guest_reservation((select v from tok where name='t3'))->>'ref') ~ '^TV-' );
select 'G22 no contact PII in payload: ' || (get_guest_reservation((select v from tok where name='t3'))::text !~ '504405504|Al-Rashidi');
reset role;

-- ---------- revocation ----------
update reservations set starts_at = starts_at + interval '1 hour', ends_at = ends_at + interval '1 hour' where id='60000000-0000-0000-0000-000000000002';
select 'G23 time change recomputes expiry: ' || (g.expires_at = app.business_day_end(r.restaurant_id, r.starts_at)) from reservation_guest_tokens g join reservations r on r.id=g.reservation_id where g.revoked_at is null and r.id='60000000-0000-0000-0000-000000000002';
update reservations set status='booked' where id='60000000-0000-0000-0000-000000000002';
select 'G24 un-confirm revokes: ' || (select revoke_reason from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000002' order by created_at desc limit 1);
set role service_role;
select 'G25 revoked token on guest page: ' || coalesce(get_guest_reservation((select v from tok where name='t3'))::text, 'null');
reset role;
do $$ begin update reservation_guest_tokens set revoked_at = null, expires_at = now() + interval '1 year' where reservation_id='60000000-0000-0000-0000-000000000002';
  raise exception 'G26 FAIL'; exception when insufficient_privilege then raise notice 'G26 PASS revoked token cannot be revived (tombstone)'; end $$;
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000001';
set role service_role;
select 'G27 cancelled booking: guest page=' || coalesce(get_guest_reservation((select v from tok where name='t2'))::text,'null');
reset role;

-- ---------- rate limit ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ declare i int; begin
  for i in 1..40 loop perform check_in_by_token('20000000-0000-0000-0000-00000000000a','guess-' || i); end loop;
  raise exception 'G28 FAIL: no limit';
exception when sqlstate 'TV429' then raise notice 'G28 PASS check-in guessing is rate-limited'; end $$;
reset role;

-- ---------- booking page + request ----------
set role service_role;
select 'G29 Cielo closed: open=' || (get_booking_page('cielo', current_date + 2)->>'open') || ' slots=' || jsonb_array_length(get_booking_page('cielo', current_date + 2)->'slots');
select 'G30 Kilo in 2 days: slots=' || jsonb_array_length(get_booking_page('kilo-jeddah', current_date + 2)->'slots')
  || ' first=' || (get_booking_page('kilo-jeddah', current_date + 2)->'slots'->0->>'time')
  || ' last=' || (get_booking_page('kilo-jeddah', current_date + 2)->'slots'->-1->>'time')
  || ' contact phone/email=' || coalesce(get_booking_page('kilo-jeddah', current_date + 2)->'restaurant'->>'phone','-') || '/' || coalesce(get_booking_page('kilo-jeddah', current_date + 2)->'restaurant'->>'email','hidden');
insert into tok values ('slot', get_booking_page('kilo-jeddah', current_date + 2)->'slots'->4->>'starts_at');
select 'G31 request: ' || create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz,4,'Maya Chen','+966 56 156 7715',null,'Window please',false,'idem-key-0001','client-idem-key-0001')::text;
select 'G32 same idempotency key, no duplicate: ' || (create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz,4,'Maya Chen','+966561567715',null,'Window please',false,'idem-key-0001','client-idem-key-0001')->>'request_ref')
  || ' rows=' || (select count(*) from reservations where source='website');
do $$ begin perform create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz,2,'X','+966561111111',null,'Severe nut allergy',false,'idem-key-0002','client-idem-key-0002'); raise exception 'G33 FAIL';
exception when invalid_parameter_value then raise notice 'G33 PASS allergy text without consent: %', sqlerrm; end $$;
select 'G34 with consent: ' || (create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz,2,'Sara','+966562222222',null,'Severe nut allergy',true,'idem-key-0003','client-idem-key-0003')->>'status');
select 'G34b consent recorded on the request, not on any profile: ' || count(*) || ' (expect 0 profile consents; 0007a keeps it on booking_requests until a host confirms)' from consents where purpose='health_data_allergy';
do $$ begin perform create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz,12,'Big','+966563333333',null,null,false,'idem-key-0004','client-idem-key-0004'); raise exception 'G35 FAIL';
exception when invalid_parameter_value then raise notice 'G35 PASS party above max rejected: %', sqlerrm; end $$;
do $$ begin perform create_booking_request('kilo-jeddah',(select v from tok where name='slot')::timestamptz + interval '7 minutes',2,'Odd','+966564444444',null,null,false,'idem-key-0005','client-idem-key-0005'); raise exception 'G36 FAIL';
exception when invalid_parameter_value then raise notice 'G36 PASS off-grid time rejected: %', sqlerrm; end $$;
do $$ begin perform create_booking_request('cielo',now()+interval '3 days',2,'Closed','+966565555555',null,null,false,'idem-key-0006','client-idem-key-0006'); raise exception 'G37 FAIL';
exception when invalid_parameter_value then raise notice 'G37 PASS closed restaurant rejected: %', sqlerrm; end $$;
select 'G38 pacing: covers in slot=' || (select sum(party_size) from reservations where source='website') || ', slot offered for 6 more (cap 10, expect false): '
  || exists (select 1 from jsonb_array_elements(get_booking_page('kilo-jeddah', current_date + 2, 6)->'slots') s where s->>'starts_at' = (select v from tok where name='slot'));
select 'G39 stored as pending/website, status not settable by guest: ' || bool_and(status='pending' and source='website') from reservations where source='website';
reset role;

-- ---------- erasure, truncate, grants ----------
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000002';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into tok values ('t4', issue_guest_token('60000000-0000-0000-0000-000000000002'));
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select 'G40 erase_guest: ' || (erase_guest('50000000-0000-0000-0000-000000000001') ? 'audit_rows_redacted');
reset role;
select 'G41 erasure revoked the link: ' || (select revoke_reason from reservation_guest_tokens where token_hash = sha256(convert_to((select v from tok where name='t4'),'UTF8')));
set role service_role;
do $$ begin truncate public.audit_log; raise exception 'G42 FAIL';
exception when insufficient_privilege then raise notice 'G42 PASS service_role cannot TRUNCATE audit_log'; end $$;
reset role;
do $$ begin truncate public.payments cascade; raise exception 'G43 FAIL';
exception when insufficient_privilege then raise notice 'G43 PASS even the owner role cannot TRUNCATE payments'; end $$;
select 'G44 authenticated INSERT on server-only tables (audit_log, invoices, pos_checks, guest_tokens, rate limits): '
  || bool_or(has_table_privilege('authenticated', t, 'insert')) || ' (expect false)'
  from unnest(array['public.audit_log','public.invoices','public.pos_checks','public.reservation_guest_tokens','public.rpc_rate_limits']) t;
select 'G45 authenticated UPDATE on guests.avg_rating: ' || has_column_privilege('authenticated','public.guests','avg_rating','update') || ' (expect false)';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into table_session_events (restaurant_id, event) values ('20000000-0000-0000-0000-00000000000a','seated');
select 'G46 host can still write allowed tables (session event inserted): ' || count(*) from table_session_events;
reset role;
-- ---------- cross-restaurant SECURITY DEFINER checks (definer-context audit) ----------
update reservations set status='confirmed', guest_id=null where id='60000000-0000-0000-0000-000000000002';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000002'); raise exception 'G47 FAIL';
exception when no_data_found then raise notice 'G47 PASS host B cannot issue a link for a Kilo booking (reported as not found)'; end $$;
do $$ begin perform erase_guest('50000000-0000-0000-0000-000000000001'); raise exception 'G48 FAIL';
exception when insufficient_privilege or no_data_found then raise notice 'G48 PASS host cannot erase guests'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','',false);
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000002'); raise exception 'G49 FAIL';
exception when no_data_found then raise notice 'G49 PASS authenticated role with no user id is not treated as the server'; end $$;
reset role;
