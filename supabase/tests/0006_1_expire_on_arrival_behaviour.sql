\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo, Host A, three confirmed bookings today with links.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','{"business_day_cutoff_hour":4}');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now(),'confirmed');
create temp table tok (name text primary key, v text);
grant all on tok to authenticated, service_role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into tok values ('a', issue_guest_token('60000000-0000-0000-0000-000000000001')),
                       ('b', issue_guest_token('60000000-0000-0000-0000-000000000002')),
                       ('c', issue_guest_token('60000000-0000-0000-0000-000000000003'));

-- E01-E04: QR check-in expires the link
select 'E01 first scan: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect arrived)';
reset role;
select 'E02 link revoked on arrival: ' || coalesce(revoke_reason,'ACTIVE') || ' (expect arrived)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001';
set role service_role;
select 'E03 guest page after arrival: ' || coalesce(get_guest_reservation((select v from tok where name='a'))::text,'null') || ' (expect null)';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'E04 host re-scan: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect already_arrived)';

-- E05-E06: host seats the party directly (no scan) -> link expires too
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000002';
reset role;
select 'E05 seated without scan revokes: ' || coalesce(revoke_reason,'ACTIVE') || ' (expect arrived)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000002';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'E06 scan after seating: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='b'))->>'result') || ' (expect seated)';

-- E07-E08: cannot revive; undo arrival needs a fresh link
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000001'); raise exception 'E07 FAIL';
exception when invalid_parameter_value then raise notice 'E07 PASS no new link while party is arrived'; end $$;
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000001';
select 'E08 old link after arrival undone: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='a'))->>'result') || ' (expect not_confirmed)';
reset role;
do $$ begin update reservation_guest_tokens set revoked_at = null where reservation_id='60000000-0000-0000-0000-000000000001'; raise exception 'E09 FAIL';
exception when insufficient_privilege then raise notice 'E09 PASS arrival-revoked link cannot be revived'; end $$;

-- E10: not-yet-arrived booking keeps its link
select 'E10 untouched booking link still active: ' || (revoked_at is null) || ' (expect true)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000003';
-- E11: cancel still revokes with its own reason
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000003';
select 'E11 cancel reason unchanged: ' || revoke_reason || ' (expect cancelled)'
  from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000003';
