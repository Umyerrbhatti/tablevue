\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007n: server-enforced seating and 60-second seat undo (READY FOR QA, NOT LIVE).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a5'),
 ('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','{"business_day_cutoff_hour":4}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','{"business_day_cutoff_hour":4}');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a5','Host A2','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:45',50);
insert into tables (id,restaurant_id,label,seats_min,seats_max,config_status) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',2,4,'active'),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',1,2,'active'),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','T3',4,6,'active'),
 ('40000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','T4',1,4,'blocked'),
 ('40000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','T5',1,6,'active'),
 ('40000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','T6',1,6,'active'),
 ('40000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000a','T7',1,6,'active'),
 ('40000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000b','C9',1,6,'active');
-- 0007t: combined seating needs the tables joined (T2-T3 can be pushed together).
insert into table_joins (restaurant_id,table_a,table_b) values
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000003');
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,now()+interval '10 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','confirmed'),
 ('60000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 minutes','confirmed');
-- Arrivals (service path: whole party). R3 stays at 0 arrivals; R5 holds T1 for an overlapping slot.
update reservations set status='arrived' where id in ('60000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000002',
 '60000000-0000-0000-0000-000000000004','60000000-0000-0000-0000-000000000006');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000001');
create or replace function pg_temp.as_(u text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000'||u,false); execute 'set role authenticated'; end $$;
create or replace function pg_temp.seat(r int, t int[], k text) returns text language plpgsql as $$
begin return public.seat_reservation(('60000000-0000-0000-0000-'||lpad(r::text,12,'0'))::uuid,
  (select array_agg(('40000000-0000-0000-0000-'||lpad(x::text,12,'0'))::uuid) from unnest(t) x), k)->>'result';
exception when others then return sqlerrm; end $$;
create or replace function pg_temp.undo(r int, c text) returns text language plpgsql as $$
begin return public.undo_seat(('60000000-0000-0000-0000-'||lpad(r::text,12,'0'))::uuid, c)->>'result';
exception when others then return sqlerrm; end $$;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got ~ want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

select pg_temp.as_('a3') \g /dev/null
-- S1: raw client seat refused.
select pg_temp.chk('SR01 raw UPDATE to seated refused for a host',
  (select pg_temp.seat(0,'{}','x')) ,'no tables');  -- guard proof below
do $$ begin update reservations set status='seated' where id='60000000-0000-0000-0000-000000000002'; raise notice 'SR01b FAIL';
exception when insufficient_privilege then raise notice 'SR01b PASS raw UPDATE status=seated refused (use seat_reservation)'; end $$;
-- S2 rules.
select pg_temp.chk('SR02 capacity: 4 arrived on a 2-seat table', pg_temp.seat(1,'{2}','k-sr02-000001'), 'not_enough_seats');
select pg_temp.chk('SR03 single table seats_min > party refused', pg_temp.seat(2,'{3}','k-sr03-000001'), 'party_below_table_minimum');
select pg_temp.chk('SR04 blocked table refused', pg_temp.seat(1,'{4}','k-sr04-000001'), 'table_blocked');
select pg_temp.chk('SR05 table at another restaurant refused', pg_temp.seat(1,'{9}','k-sr05-000001'), 'not found');
-- (0 arrivals = whole party, ADR D15: covered by SR16 at the end.)
select pg_temp.chk('SR07 booking not for today refused', pg_temp.seat(4,'{5}','k-sr07-000001'), 'not for today');
select pg_temp.chk('SR08 conflicting booking on the table refused', pg_temp.seat(1,'{1}','k-sr08-000001'), 'table_conflict');
select pg_temp.chk('SR09 combined tables skip seats_min (T3 min 4 + T2 for a party of 2)', pg_temp.seat(2,'{3,2}','k-sr09-000001'), '^seated$');
select pg_temp.chk('SR10 occupied table refused', pg_temp.seat(1,'{2}','k-sr10-000001'), 'table_occupied');
select pg_temp.chk('SR11 valid seat', pg_temp.seat(1,'{5}','k-sr11-000001'), '^seated$');
select pg_temp.chk('SR12 replay with same key and tables', pg_temp.seat(1,'{5}','k-sr11-000001'), '^replay$');
select pg_temp.chk('SR13 same key, different tables -> 409', pg_temp.seat(1,'{6}','k-sr11-000001'), 'idempotency_conflict');
reset role;
select pg_temp.chk('SR14 seated atomically: status, open session, seated event, table assigned',
  (select (r.status = 'seated'
           and exists (select 1 from table_sessions s where s.reservation_id=r.id and s.table_id='40000000-0000-0000-0000-000000000005' and s.cleared_at is null)
           and exists (select 1 from table_session_events e where e.reservation_id=r.id and e.event='seated')
           and exists (select 1 from reservation_tables t where t.reservation_id=r.id and t.table_id='40000000-0000-0000-0000-000000000005' and t.is_active))::text
     from reservations r where r.id='60000000-0000-0000-0000-000000000001'), 'true');
set role service_role;
select public.refresh_daily_covers('20000000-0000-0000-0000-00000000000a', app.business_date('20000000-0000-0000-0000-00000000000a', now())) \g /dev/null
reset role;
select pg_temp.chk('SR15 daily_covers counts both seated parties (4+2)',
  (select sum(seated_covers)::text from daily_covers where restaurant_id='20000000-0000-0000-0000-00000000000a'), '^6$');

-- S3 undo.
select pg_temp.as_('a3') \g /dev/null
do $$ begin update reservations set status='arrived' where id='60000000-0000-0000-0000-000000000001'; raise notice 'SU01 FAIL';
exception when insufficient_privilege then raise notice 'SU01 PASS raw UPDATE seated -> arrived refused (use undo_seat)'; end $$;
select pg_temp.chk('SU02 undo needs a valid reason code', pg_temp.undo(1,'because'), 'invalid_reason_code');
select pg_temp.as_('a5') \g /dev/null
select pg_temp.chk('SU03 a different host cannot undo', pg_temp.undo(1,'wrong_table'), 'only the staff member who seated');
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SU04 same host undoes within 60 s', pg_temp.undo(1,'wrong_table'), '^undone$');
reset role;
select pg_temp.chk('SU05 after undo: arrived, count kept, session cleared, seat_voided appended, added table removed',
  (select (r.status = 'arrived' and r.arrived_count = 4
           and not exists (select 1 from table_sessions s where s.reservation_id=r.id and s.cleared_at is null)
           and exists (select 1 from table_session_events e where e.reservation_id=r.id and e.event='seat_voided' and e.meta->>'reason_code'='wrong_table')
           and exists (select 1 from table_session_events e where e.reservation_id=r.id and e.event='seated')
           and not exists (select 1 from reservation_tables t where t.reservation_id=r.id and t.table_id='40000000-0000-0000-0000-000000000005'))::text
     from reservations r where r.id='60000000-0000-0000-0000-000000000001'), 'true');
select pg_temp.chk('SU06 daily_covers refreshed by the undo: seated covers back to 2',
  (select sum(seated_covers)::text from daily_covers where restaurant_id='20000000-0000-0000-0000-00000000000a'), '^2$');
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SU07 table is free again after the undo', pg_temp.seat(1,'{5}','k-su07-000001'), '^seated$');
reset role;
-- Age the new seating past 60 s.
alter table table_session_events disable trigger user;
update table_session_events set occurred_at = occurred_at - interval '2 minutes'
 where reservation_id='60000000-0000-0000-0000-000000000001' and id = (select max(id) from table_session_events where reservation_id='60000000-0000-0000-0000-000000000001' and event='seated');
alter table table_session_events enable trigger user;
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SU08 undo after 60 s refused', pg_temp.undo(1,'wrong_table'), '60 s');
select pg_temp.as_('a6') \g /dev/null
select pg_temp.chk('SU09 manager override still bound by the 60 s window', pg_temp.undo(1,'staff_error'), '60 s');
select pg_temp.chk('SU10 manager can undo a host''s seating within 60 s', pg_temp.undo(2,'guest_moved'), '^undone$');
reset role;
select pg_temp.chk('SU11 manager undo recorded as by_manager',
  (select (meta->>'by_manager') from table_session_events where reservation_id='60000000-0000-0000-0000-000000000002' and event='seat_voided' limit 1), 'true');
-- Service started: no undo.
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SU12a seat R6', pg_temp.seat(6,'{7}','k-su12-000001'), '^seated$');
reset role;
insert into table_session_events (restaurant_id,table_session_id,reservation_id,table_id,event,course_no,actor_user_id)
select restaurant_id, id, reservation_id, table_id, 'course_fired', 1, '00000000-0000-0000-0000-0000000000a3'
  from table_sessions where reservation_id='60000000-0000-0000-0000-000000000006' and cleared_at is null;
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SU12 undo refused once a course was fired', pg_temp.undo(6,'wrong_table'), 'service has started');
reset role;
select pg_temp.chk('SU13 events are still append-only (no seat event deleted)',
  (select count(*)::text from table_session_events where event='seated'), '^5$');
-- D15 through the seating function: nothing counted = the whole party, logged as status_default.
select pg_temp.as_('a3') \g /dev/null
select pg_temp.chk('SR16a seat with nothing counted', pg_temp.seat(3,'{6}','k-sr16-000001'), '^seated$');
reset role;
select pg_temp.chk('SR16 nothing counted = whole party (D15, status_default)',
  (select r.arrived_count || '/' || (select method from reservation_arrivals a where a.reservation_id=r.id order by created_at desc limit 1)
     from reservations r where r.id='60000000-0000-0000-0000-000000000003'), '^2/status_default$');
-- 0007o/0007z: raw client INSERT is closed; staff (walk-ins included) book through create_staff_reservation.
select pg_temp.as_('a3') \g /dev/null
create or replace function pg_temp.ins(p_status text, p_arrived int default 0) returns text language plpgsql as $$
begin
  insert into public.reservations (restaurant_id,party_size,starts_at,status,arrived_count)
  values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '5 minutes',p_status,p_arrived);
  return 'inserted';
exception when others then return sqlerrm; end $$;
select pg_temp.chk('IG01 host cannot insert a booking already seated', pg_temp.ins('seated'), 'permission denied for table reservations');
select pg_temp.chk('IG02 host cannot insert a booking already completed', pg_temp.ins('completed'), 'permission denied for table reservations');
select pg_temp.chk('IG03 host cannot insert a booking already arrived', pg_temp.ins('arrived'), 'permission denied for table reservations');
select pg_temp.chk('IG04 host cannot insert a confirmed booking with arrivals', pg_temp.ins('confirmed', 2), 'permission denied for table reservations');
select pg_temp.chk('IG05 host cannot raw-insert even a confirmed booking (0007z)', pg_temp.ins('confirmed'), 'permission denied for table reservations');
-- Walk-in: create_staff_reservation(source walk_in) -> record_arrival(2) -> seat_reservation.
create temp table wi (id uuid);
insert into wi select (public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', now(), 2, 'walkin-ig06-0001', null, 'walk_in')->>'reservation_id')::uuid;
select pg_temp.chk('IG05b walk-in created through the RPC as confirmed / walk_in',
  (select r.status || '/' || r.source from reservations r join wi on wi.id = r.id), '^confirmed/walk_in$');
select pg_temp.chk('IG06a walk-in arrival recorded',
  (public.record_arrival((select id from wi),2,'walkin-r70-0001')->>'arrived_count'), '^2$');
create or replace function pg_temp.seatw(t int, k text) returns text language plpgsql as $$
begin return public.seat_reservation((select id from wi), array[('40000000-0000-0000-0000-'||lpad(t::text,12,'0'))::uuid], k)->>'result';
exception when others then return sqlerrm; end $$;
select pg_temp.chk('IG06 walk-in path still works (create, arrive, seat): blocked table refused', pg_temp.seatw(4,'k-ig06-000001'), 'table_blocked');
select pg_temp.chk('IG07 walk-in seated on a free table', pg_temp.seatw(2,'k-ig07-000001'), '^seated$');
reset role;
set role service_role;
select pg_temp.chk('IG08 service_role (imports) may insert any state', pg_temp.ins('completed', 2), '^inserted$');
reset role;
