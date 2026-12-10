\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007t: floor operations through RPCs only (move_reservation_tables, combine_tables,
-- assign_reservation_tables, seat_reservation join rule, no raw DML for staff).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_min,seats_max,config_status) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',2,4,'active'),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',2,4,'active'),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','T3',1,2,'active'),
 ('40000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','T5',1,6,'active'),
 ('40000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','T6',1,6,'blocked'),
 ('40000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000a','T7',1,4,'active'),
 ('40000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','T8',1,6,'active');
insert into table_joins (restaurant_id,table_a,table_b) values
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000002'),
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000003');
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,now()+interval '5 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,now()+interval '5 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',4,now()+interval '15 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',2,now()+interval '5 minutes','confirmed');
update reservations set status='arrived' where id in ('60000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000002','60000000-0000-0000-0000-000000000004');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000008');
create or replace function pg_temp.mv(p_res int, p_t int[], p_key text, p_reason text default 'guest_request') returns text language plpgsql as $$
begin return public.move_reservation_tables(('60000000-0000-0000-0000-'||lpad(p_res::text,12,'0'))::uuid,
  (select array_agg(('40000000-0000-0000-0000-'||lpad(x::text,12,'0'))::uuid) from unnest(p_t) x), p_key, p_reason)->>'result';
exception when others then return sqlerrm; end $$;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got ~ want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.seat_reservation('60000000-0000-0000-0000-000000000001', array['40000000-0000-0000-0000-000000000001']::uuid[], 'seat-r1-00001') \g /dev/null
select public.seat_reservation('60000000-0000-0000-0000-000000000002', array['40000000-0000-0000-0000-000000000007']::uuid[], 'seat-r2-00001') \g /dev/null
-- Refusals, in the lead's order.
select pg_temp.chk('MV01 not seated -> not_seated', pg_temp.mv(4,'{5}','mv-01-000001'), '^not_seated$');
select pg_temp.chk('MV02 blocked table -> table_blocked', pg_temp.mv(1,'{6}','mv-02-000001'), '^table_blocked$');
select pg_temp.chk('MV03 table with another party -> table_occupied', pg_temp.mv(1,'{7}','mv-03-000001'), '^table_occupied$');
select pg_temp.chk('MV04 tables not joined -> tables_not_joined', pg_temp.mv(1,'{1,3}','mv-04-000001'), '^tables_not_joined$');
select pg_temp.chk('MV05 too few seats -> not_enough_seats', pg_temp.mv(1,'{3}','mv-05-000001'), '^not_enough_seats$');
select pg_temp.chk('MV06 table booked for an overlapping slot -> table_conflict', pg_temp.mv(1,'{8}','mv-06-000001'), '^table_conflict$');
select pg_temp.chk('MV07 reason code required', pg_temp.mv(1,'{5}','mv-07-000001','because'), '^invalid_reason_code$');
select pg_temp.chk('MV08 blocked checked before seats (T6 blocked and big enough is still blocked)', pg_temp.mv(1,'{6,3}','mv-08-000001'), '^table_blocked$');
-- Success, replay, conflicting replay.
select pg_temp.chk('MV09 move T1 -> T5', pg_temp.mv(1,'{5}','mv-ok-000001'), '^moved$');
select pg_temp.chk('MV10 same key, same request -> replay', pg_temp.mv(1,'{5}','mv-ok-000001'), '^replay$');
select pg_temp.chk('MV11 same key, different tables -> idempotency_conflict', pg_temp.mv(1,'{2}','mv-ok-000001'), 'idempotency_conflict');
reset role;
select pg_temp.chk('MV12 after the move: T1 dirty and its session closed, T5 open, assignment is T5 only',
  (select ((select service_state from tables where label='T1') = 'dirty'
       and not exists (select 1 from table_sessions where table_id='40000000-0000-0000-0000-000000000001' and cleared_at is null)
       and exists (select 1 from table_sessions where table_id='40000000-0000-0000-0000-000000000005' and cleared_at is null
                     and reservation_id='60000000-0000-0000-0000-000000000001')
       and (select array_agg(table_id) from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000001')
           = array['40000000-0000-0000-0000-000000000005']::uuid[])::text), 'true');
select pg_temp.chk('MV13 one out and one in moved event; the replay added none',
  (select count(*)::text from table_session_events where reservation_id='60000000-0000-0000-0000-000000000001' and event='moved'), '^2$');
select pg_temp.chk('MV14 the move is audited with from, to and the reason code',
  (select (changes->>'action') || '/' || (changes->>'reason_code') from audit_log
    where table_name='reservation_tables' and row_key='60000000-0000-0000-0000-000000000001' and changes->>'action'='move'), '^move/guest_request$');
-- Other restaurant, raw DML, mark ready.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
select pg_temp.chk('MV15 host of another restaurant -> not_found', pg_temp.mv(1,'{2}','mv-15-000001'), '^not_found$');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000003'); raise notice 'MV16 FAIL';
exception when insufficient_privilege then raise notice 'MV16 PASS staff cannot write reservation_tables directly'; end $$;
do $$ begin update table_sessions set cleared_at = now(); raise notice 'MV17 FAIL';
exception when insufficient_privilege then raise notice 'MV17 PASS staff cannot write table_sessions directly'; end $$;
select public.mark_table_ready('40000000-0000-0000-0000-000000000001') \g /dev/null
select pg_temp.chk('MV18 mark_table_ready resets a dirty table', (select service_state from tables where label='T1'), '^ready$');
-- Combine: move R1 back to T1, then join T2.
select pg_temp.chk('MV19 move back to T1', pg_temp.mv(1,'{1}','mv-19-000001','table_issue'), '^moved$');
select pg_temp.chk('MV20 combine_tables adds the joined table T2',
  (public.combine_tables('60000000-0000-0000-0000-000000000001', array['40000000-0000-0000-0000-000000000002']::uuid[])->>'result'), '^combined$');
do $$ begin perform public.combine_tables('60000000-0000-0000-0000-000000000001', array['40000000-0000-0000-0000-000000000005']::uuid[]); raise notice 'MV21 FAIL';
exception when sqlstate '22023' then raise notice 'MV21 PASS combine refuses a table not joined to the party''s tables (%)', sqlerrm; end $$;
-- Seating with several tables needs them joined; assignment before seating goes through the RPC.
do $$ begin perform public.seat_reservation('60000000-0000-0000-0000-000000000004', array['40000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000005']::uuid[], 'seat-r4-00001'); raise notice 'MV22 FAIL';
exception when sqlstate '22023' then raise notice 'MV22 PASS seat_reservation refuses tables that are not joined'; end $$;
select pg_temp.chk('MV23 assign_reservation_tables for a booking not yet seated',
  (public.assign_reservation_tables('60000000-0000-0000-0000-000000000004', array['40000000-0000-0000-0000-000000000003']::uuid[])->>'result'), '^assigned$');
do $$ begin perform public.assign_reservation_tables('60000000-0000-0000-0000-000000000001', array['40000000-0000-0000-0000-000000000003']::uuid[]); raise notice 'MV24 FAIL';
exception when sqlstate '22023' then raise notice 'MV24 PASS a seated party is moved, not re-assigned'; end $$;
reset role;
select pg_temp.chk('MV25 combined party holds T1 and T2 with two open sessions',
  (select count(*)::text from table_sessions where reservation_id='60000000-0000-0000-0000-000000000001' and cleared_at is null), '^2$');
