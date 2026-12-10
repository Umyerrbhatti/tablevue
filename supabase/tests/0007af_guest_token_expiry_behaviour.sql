\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007af: guest token ends at all-scans-used or end of business day; fresh token for added guests.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug,timezone,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','Asia/Riyadh','{"business_day_cutoff_hour":4}');
update restaurants set timezone = test.midday_tz();
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',8);
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,now()+interval '5 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 minutes','confirmed');
create temp table tok (n text primary key, v text); grant all on tok to authenticated, service_role;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.live(r text) returns int language sql as $$
  select count(*)::int from reservation_guest_tokens where reservation_id = ('60000000-0000-0000-0000-'||r)::uuid and revoked_at is null and expires_at > now() $$;
grant execute on function pg_temp.live(text) to authenticated;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok select 'a', public.issue_guest_token('60000000-0000-0000-0000-000000000001');
reset role;
select pg_temp.chk('QE01 token expires at the end of the business day (cutoff 04:00 local)',
  (select (expires_at = ((app.business_date(r.restaurant_id, r.starts_at) + 1)::timestamp + interval '4 hours') at time zone rs.timezone)::text
     from reservation_guest_tokens t join reservations r on r.id = t.reservation_id join restaurants rs on rs.id = r.restaurant_id
    where t.reservation_id = '60000000-0000-0000-0000-000000000001'), 'true');
update restaurants set settings = settings || '{"guest_link_ttl_hours":168}';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok select 'b', public.issue_guest_token('60000000-0000-0000-0000-000000000002');
reset role;
select pg_temp.chk('QE02 guest_link_ttl_hours is no longer read (deprecated)',
  (select (t.expires_at = app.business_day_end(r.restaurant_id, r.starts_at))::text from reservation_guest_tokens t join reservations r on r.id=t.reservation_id
    where t.reservation_id = '60000000-0000-0000-0000-000000000002'), 'true');
update reservations set starts_at = starts_at + interval '1 day', ends_at = ends_at + interval '1 day' where id = '60000000-0000-0000-0000-000000000002';
select pg_temp.chk('QE03 moving the booking to another day moves the expiry',
  (select (t.expires_at = app.business_day_end(r.restaurant_id, r.starts_at))::text from reservation_guest_tokens t join reservations r on r.id=t.reservation_id
    where t.reservation_id = '60000000-0000-0000-0000-000000000002' and t.revoked_at is null), 'true');
-- All scans used -> link ends.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.check_in_by_token('20000000-0000-0000-0000-00000000000a', (select v from tok where n='a'), 4, 'qe-scan-00001') \g /dev/null
reset role;
select pg_temp.chk('QE04 all scans used -> no live link', pg_temp.live('000000000001')::text, '0');
-- Two more guests are added: a fresh token for the same booking.
reset role;
update reservations set party_size = 6 where id = '60000000-0000-0000-0000-000000000001';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok select 'a2', public.issue_guest_token('60000000-0000-0000-0000-000000000001');
reset role;
select pg_temp.chk('QE05 added guests get a fresh link (status arrived, 4 of 6)', pg_temp.live('000000000001')::text, '1');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('QE06 the added guests scan against the same booking allowance',
  public.check_in_by_token('20000000-0000-0000-0000-00000000000a', (select v from tok where n='a2'), 2, 'qe-scan-00002')->>'result', 'arrived');
select pg_temp.chk('QE07 a third guest on the fresh link is over the party', 
  coalesce(public.check_in_by_token('20000000-0000-0000-0000-00000000000a', (select v from tok where n='a2'), 1, 'qe-scan-00003')->>'result', 'null'), 'over_party');
reset role;
select pg_temp.chk('QE08 arrived count 6/6 and no live link', (select arrived_count || '/' || party_size from reservations where id='60000000-0000-0000-0000-000000000001') || '/' || pg_temp.live('000000000001'), '6/6/0');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.issue_guest_token('60000000-0000-0000-0000-000000000001'); raise notice 'QE09 FAIL';
exception when sqlstate '22023' then raise notice 'QE09 PASS no new link once the whole party has arrived'; end $$;
reset role;
-- Partly arrived: a fresh link for added guests does not cut off the link still in use.
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',4,now()+interval '6 minutes','confirmed');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok select 'c', public.issue_guest_token('60000000-0000-0000-0000-000000000003');
select public.check_in_by_token('20000000-0000-0000-0000-00000000000a', (select v from tok where n='c'), 2, 'qe-scan-00004') \g /dev/null
insert into tok select 'c2', public.issue_guest_token('60000000-0000-0000-0000-000000000003');
reset role;
select pg_temp.chk('QE10 partly arrived: the fresh link replaces the old one (one live link)', pg_temp.live('000000000003')::text, '1');
select pg_temp.chk('QE11 the replaced link is revoked as reissued',
  (select revoke_reason from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000003' and revoked_at is not null), 'reissued');
reset role;
-- Lead ruling (a), 10 Dec: N3 supersedes Q12. Late guests after the cutoff use the desk.
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',6,now()-interval '20 hours','confirmed');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok select 'd', public.issue_guest_token('60000000-0000-0000-0000-000000000004');
reset role;
update reservations set arrived_count = 4 where id = '60000000-0000-0000-0000-000000000004';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('QE12 late guests after the cutoff: the QR link no longer works (N3 over Q12)',
  coalesce(public.check_in_by_token('20000000-0000-0000-0000-00000000000a', (select v from tok where n='d'), 2, 'qe-scan-00005')->>'result', 'null'), 'not_found');
select pg_temp.chk('QE13 ... and the desk records them (record_arrival)',
  public.record_arrival('60000000-0000-0000-0000-000000000004', 2, 'qe-desk-000001')->>'arrived_count', '6');
reset role;
