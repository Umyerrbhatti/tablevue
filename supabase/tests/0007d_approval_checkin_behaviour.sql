\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo with Manager M and Host A; Cielo with Host B. One booking starting now (party 4).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a2'),('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a2','Manager M'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',6,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,now(),'confirmed');
create temp table k (name text primary key, v text);
grant all on k to authenticated, service_role;

-- M-3: a code approves one specific change
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
insert into k values ('c5', grant_manager_approval('60000000-0000-0000-0000-000000000001',5)->>'code');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'D01 code approved for 6->5, host tries 6->2: ' || (change_party_size('60000000-0000-0000-0000-000000000001',2,'phone','guests_not_coming',null,(select v from k where name='c5')))::text || ' (expect approval_invalid / wrong_change)';
select 'D02 same code for the approved change: ' || (change_party_size('60000000-0000-0000-0000-000000000001',5,'phone','guests_not_coming',null,(select v from k where name='c5'))->>'result') || ' (expect changed)';

-- M-4: brute force locks the reservation's codes
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
insert into k values ('c3', grant_manager_approval('60000000-0000-0000-0000-000000000001',3)->>'code');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'D03 guesses 2-5: ' || string_agg(change_party_size('60000000-0000-0000-0000-000000000001',3,'phone','guests_not_coming',null,lpad(i::text,6,'0'))->>'result', ',' order by i)
  from generate_series(1,4) i;
select 'D04 the real code after 5 failures: ' || (change_party_size('60000000-0000-0000-0000-000000000001',3,'phone','guests_not_coming',null,(select v from k where name='c3'))->>'result') || ' (expect approval_locked)';
reset role;
select 'D05 open codes voided and audited: ' || (select count(*) from manager_approvals where reservation_id='60000000-0000-0000-0000-000000000001' and used_at is null and expires_at > now())
  || ' open, audit rows=' || (select count(*) from audit_log where table_name='manager_approvals') || ' (expect 0 open, 1 audit)';
select 'D06 failures recorded: ' || count(*) || ' (expect 5: D01 + 4 guesses)' from approval_failures;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform 1 from manager_approvals; raise exception 'D07 FAIL';
exception when insufficient_privilege then raise notice 'D07 PASS no client read path to approval codes'; end $$;
do $$ begin perform 1 from approval_failures; raise exception 'D08 FAIL';
exception when insufficient_privilege then raise notice 'D08 PASS no client read path to approval failures'; end $$;
reset role;

-- L-3: precise reasons in the log, uniform not_found to the client
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into k values ('t2', issue_guest_token('60000000-0000-0000-0000-000000000002'));
reset role;
insert into staff_restaurant_access values ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'D09 scanned at the wrong restaurant: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000b',(select v from k where name='t2'))->>'result');
reset role;
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000002';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'D10 scanned after cancellation: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from k where name='t2'))->>'result');
select 'D11 random code: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a','not-a-real-token-xx')->>'result');
reset role;
select 'D12 log reasons: ' || string_agg(result, ',' order by created_at) || ' (expect wrong_restaurant,revoked,not_found)' from checkin_attempts;
select 'D13 wrong-restaurant row does not reveal the other restaurant''s booking: ' || (reservation_id is null) from checkin_attempts where result='wrong_restaurant';
insert into checkin_attempts (restaurant_id, result, created_at) values ('20000000-0000-0000-0000-00000000000a','not_found', now() - interval '91 days');
do $$ begin delete from checkin_attempts where created_at > now() - interval '1 day'; raise exception 'D14 FAIL';
exception when insufficient_privilege then raise notice 'D14 PASS recent check-in log rows cannot be deleted'; end $$;
set role service_role;
select 'D15 90-day purge: ' || app.purge_checkin_attempts() || ' (expect 1)';
reset role;
