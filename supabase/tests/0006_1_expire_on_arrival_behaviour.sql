\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo, Host A, three confirmed bookings today with links.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','{"business_day_cutoff_hour":4}');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now(),'confirmed');
insert into tables (id,restaurant_id,label,seats_max) values   -- 0007n: seating needs a table
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4);
create temp table tok (name text primary key, v text);
grant all on tok to authenticated, service_role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()-interval '20 hours','confirmed');
insert into tok values ('a', issue_guest_token('60000000-0000-0000-0000-000000000001')),
                       ('b', issue_guest_token('60000000-0000-0000-0000-000000000002')),
                       ('c', issue_guest_token('60000000-0000-0000-0000-000000000003'));

-- Q01-Q04: QR check-in expires the link
select 'Q01 first scan: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect arrived)';
reset role;
select 'Q02 link revoked on arrival: ' || coalesce(revoke_reason,'ACTIVE') || ' (expect arrived)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001';
set role service_role;
select 'Q03 guest page after arrival: ' || coalesce(get_guest_reservation((select v from tok where name='a'))::text,'null') || ' (expect null)';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'Q04 host re-scan: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect already_arrived)';

-- Q05-Q06: host seats the party directly (no scan) -> link expires too
select test.seat('60000000-0000-0000-0000-000000000002') \g /dev/null   -- 0007n: seating goes through seat_reservation()
reset role;
select 'Q05 seated without scan revokes: ' || coalesce(revoke_reason,'ACTIVE') || ' (expect arrived)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000002';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'Q06 scan after seating: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='b'))->>'result') || ' (expect seated)';

-- Q07-Q08: cannot revive; undo arrival needs a fresh link
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000001'); raise exception 'Q07 FAIL';
exception when invalid_parameter_value then raise notice 'Q07 PASS no new link while party is arrived'; end $$;
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000001';
select 'Q08 old link after arrival undone: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect not_confirmed)';
reset role;
do $$ begin update reservation_guest_tokens set revoked_at = null where reservation_id='60000000-0000-0000-0000-000000000001'; raise exception 'Q09 FAIL';
exception when insufficient_privilege then raise notice 'Q09 PASS arrival-revoked link cannot be revived'; end $$;

-- Q10: not-yet-arrived booking keeps its link
select 'Q10 untouched booking link still active: ' || (revoked_at is null) || ' (expect true)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000003';
-- Q11: cancel still revokes with its own reason
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000003';
select 'Q11 cancel reason unchanged: ' || revoke_reason || ' (expect cancelled)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000003';

-- Q12: party arrived yesterday evening, re-scanned after the business-day cutoff (QA Y1)
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into tok values ('d', issue_guest_token('60000000-0000-0000-0000-000000000004'));
update reservations set status='arrived' where id='60000000-0000-0000-0000-000000000004';
select 'Q12 re-scan after cutoff: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='d'))->>'result') || ' (expect already_arrived)';
select 'Q13 link of a cancelled booking: ' ||
  (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='c'))->>'result') || ' (expect not_found)';
reset role;
