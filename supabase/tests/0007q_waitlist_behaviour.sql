\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007q: walk-in waitlist. W1 RPC-only writes, W2 phone purged after 24 h, W3 audit present/len only.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
update restaurants set timezone = test.midday_tz();   -- T-1
-- 0007ap R3: waitlist seating books through create_staff_reservation, so the restaurant needs a period.
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30)
select id, 'All day', '00:00', '23:59', 50 from restaurants;
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4);
create temp table k (n text primary key, v uuid); grant all on k to authenticated, service_role;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into k select 'w1', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Layla',3,'+966 50 000 0001',15);
insert into k select 'w2', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Omar',2,'+966500000002');
insert into k select 'w3', public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Sara',2,null);
select case when (select count(*) from waitlist_entries) = 3 and (select phone_last4 from waitlist_entries where id=(select v from k where n='w1')) = '0001'   -- 0007q2 W-a: hosts read last 4 only
  then 'NOTICE WL01 PASS host adds parties through the RPC; phone normalised' else 'NOTICE WL01 FAIL' end;
-- W1: no direct writes.
do $$ begin insert into waitlist_entries (org_id,restaurant_id,party_name,party_size) values ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','X',2); raise notice 'WL02 FAIL';
exception when insufficient_privilege then raise notice 'WL02 PASS no direct INSERT'; end $$;
do $$ begin update waitlist_entries set status='seated'; raise notice 'WL03 FAIL';
exception when insufficient_privilege then raise notice 'WL03 PASS no direct UPDATE'; end $$;
do $$ begin delete from waitlist_entries; raise notice 'WL04 FAIL';
exception when insufficient_privilege then raise notice 'WL04 PASS no direct DELETE'; end $$;
do $$ begin perform public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','Bad',2,'12345'); raise notice 'WL05 FAIL';
exception when check_violation then raise notice 'WL05 PASS invalid phone refused'; end $$;
-- Other restaurant's host sees nothing and cannot act.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
select case when (select count(*) from waitlist_entries) = 0 then 'NOTICE WL06 PASS host of another restaurant sees no entries' else 'NOTICE WL06 FAIL' end;
do $$ begin perform public.add_to_waitlist('20000000-0000-0000-0000-00000000000a','X',2); raise notice 'WL07 FAIL';
exception when insufficient_privilege then raise notice 'WL07 PASS cannot add to another restaurant''s waitlist'; end $$;
do $$ begin perform public.close_waitlist_entry((select v from pg_temp.k where n='w2'),'left'); raise notice 'WL08 FAIL';
exception when sqlstate 'P0002' then raise notice 'WL08 PASS cannot close another restaurant''s entry'; end $$;
-- Flow.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select case when (public.notify_waitlist_entry((select v from k where n='w1'))->>'result') = 'notified'
  then 'NOTICE WL09 PASS notify' else 'NOTICE WL09 FAIL' end;
select case when (public.seat_waitlist_entry((select v from k where n='w1'), array['40000000-0000-0000-0000-000000000001']::uuid[], 'wl-seat-w1-0001')->>'result') = 'seated'
  then 'NOTICE WL10 PASS seat a waiting party (walk-in booking created, arrivals, seat rules)' else 'NOTICE WL10 FAIL' end;
select case when (public.close_waitlist_entry((select v from k where n='w2'),'left')->>'result') = 'left'
  then 'NOTICE WL11 PASS close an entry as left' else 'NOTICE WL11 FAIL' end;
do $$ begin perform public.seat_waitlist_entry((select v from pg_temp.k where n='w2'), array['40000000-0000-0000-0000-000000000001']::uuid[], 'wl-seat-w2-0001'); raise notice 'WL12 FAIL';
exception when sqlstate '22023' then raise notice 'WL12 PASS a closed entry cannot be seated'; end $$;
reset role;
select case when (select r.source = 'walk_in' and r.status = 'seated' and r.arrived_count = 3
                   and exists (select 1 from table_sessions s where s.reservation_id = r.id and s.waitlist_entry_id = w.id)
                   and w.status = 'seated' and w.closed_at is not null
                   from waitlist_entries w join reservations r on r.id = w.reservation_id where w.id = (select v from k where n='w1'))
  then 'NOTICE WL13 PASS seated entry: walk_in booking seated 3/3, session linked to the entry' else 'NOTICE WL13 FAIL' end;
-- W3: audit holds present/len only.
select case when (select count(*) from audit_log where table_name='waitlist_entries') >= 4
              and (select count(*) from audit_log where table_name='waitlist_entries'
                    and changes::text ~ '(\+9665|Layla|Omar|Sara)') = 0
              and exists (select 1 from audit_log where table_name='waitlist_entries' and changes->'phone_e164'->>'present' = 'true')
  then 'NOTICE WL14 PASS audit records phone and name as present/len only' else 'NOTICE WL14 FAIL' end;
-- W2: 24 h purge.
set role service_role;
select case when app.purge_waitlist_phones() = 0 then 'NOTICE WL15 PASS nothing purged before 24 h' else 'NOTICE WL15 FAIL' end;
reset role;
update waitlist_entries set created_at = now() - interval '25 hours' where id in ((select v from k where n='w1'),(select v from k where n='w2'));
set role service_role;
select case when app.purge_waitlist_phones() = 2 then 'NOTICE WL16 PASS phones older than 24 h purged' else 'NOTICE WL16 FAIL' end;
reset role;
select case when (select count(*) from waitlist_entries where phone_e164 is not null) = 0
             and (select count(*) from waitlist_entries where phone_purged_at is not null) = 2
  then 'NOTICE WL17 PASS no phone kept beyond 24 h; purge time recorded' else 'NOTICE WL17 FAIL' end;
select case when (select count(*) from audit_log where table_name='waitlist_entries' and changes::text ~ '\+9665') = 0
              and exists (select 1 from audit_log where table_name='waitlist_entries' and changes->'phone_e164'->>'changed' = 'true')
  then 'NOTICE WL18 PASS the purge is audited without the number' else 'NOTICE WL18 FAIL' end;
do $$ declare v_ok boolean; begin
  if to_regclass('cron.job') is null then v_ok := exists (select 1 from pg_proc where proname = 'purge_waitlist_phones');
  else execute $q$select exists (select 1 from cron.job where jobname = 'tv_purge_waitlist_phones')$q$ into v_ok; end if;
  raise notice 'WL19 % purge job present (scheduled where pg_cron exists)', case when v_ok then 'PASS' else 'FAIL' end;
end $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform app.purge_waitlist_phones(); raise notice 'WL20 FAIL';
exception when insufficient_privilege then raise notice 'WL20 PASS clients cannot run the purge'; end $$;
reset role;
