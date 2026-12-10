\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo (cap 10 per 30 min), Cielo. Manager M, Host A at Kilo; Host B at Cielo.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a2'),('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','{"business_day_cutoff_hour":4}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','{}');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a2','Manager M'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','T8',4),
 ('40000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000a','T9',4),
 ('40000000-0000-0000-0000-000000000010','20000000-0000-0000-0000-00000000000a','T10',4);   -- r2's table (r2 starts in 20 min: same business day at any hour)
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '3 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '5 days','confirmed'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()-interval '20 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',3,now()+interval '4 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '8 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',3,now()+interval '10 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '12 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '5 minutes','confirmed');
insert into reservation_tables (reservation_id,table_id) values
 ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000008'),
 ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000009'),
 ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000010');
create temp table tok (name text primary key, v text);
grant all on tok to authenticated, service_role;
create function pg_temp.st(r text) returns text language sql security definer as $$
  select status || ' ' || arrived_count || '/' || party_size || ' link=' ||
         coalesce((select coalesce(revoke_reason, 'active') from reservation_guest_tokens g where g.reservation_id = x.id
                    order by created_at desc limit 1), 'none')
    from reservations x where id = r::uuid $$;
grant execute on function pg_temp.st(text) to authenticated, service_role;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
insert into tok values ('r1', issue_guest_token('60000000-0000-0000-0000-000000000001')),
                       ('r2', issue_guest_token('60000000-0000-0000-0000-000000000002')),
                       ('r4', issue_guest_token('60000000-0000-0000-0000-000000000004')),
                       ('r7', issue_guest_token('60000000-0000-0000-0000-000000000007'));

-- ---------- check-in counting (Rami A1-A6) ----------
select 'P01 scan is a lookup: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'result')
  || ' remaining=' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'remaining')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect ready 6 / confirmed 0/6 active)';
select 'P02 2 of 6 arrive: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),2,'key-p02-0001','ipad-door')->>'result')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect partial / arrived 2/6 link active)';
select 'P03 over the remaining (5 of 4): ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),5,'key-p03-0001')->>'result')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect over_party / unchanged 2/6)';
select 'P04 zero count: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),0,'key-p04-0001')->>'result') || ' (expect over_party)';
do $$ begin perform check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),2,null); raise exception 'P05 FAIL';
exception when invalid_parameter_value then raise notice 'P05 PASS confirm without idempotency key rejected'; end $$;
select 'P06 retry of the same confirm: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),2,'key-p02-0001')->>'arrived_count') || ' (expect 2, not 4)';
select 'P07 same key, different count: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),3,'key-p02-0001')->>'result') || ' (expect idempotency_conflict)';
reset role;
select 'P08 guest page after the first arrival: ' || (select string_agg(k, ',' order by k) from jsonb_object_keys(
  (select get_guest_reservation(v) from tok where name='r1')) k) || ' (expect date,restaurant,state,time)';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'P09 the remaining 4 arrive later: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),4,'key-p09-0001')->>'result')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect arrived / arrived 6/6 link=arrived)';
select 'P10 re-scan when full (lookup): ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'result') || ' (expect already_arrived)';
select 'P11 re-scan cannot add: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),1,'key-p11-0001')->>'result') || ' (expect over_party)';
reset role;
select 'P12 guest page when full: ' || coalesce((select get_guest_reservation(v)::text from tok where name='r1'), 'null') || ' (expect null)';
select 'P13 failed attempts logged (over_party, idempotency_conflict): ' ||
  (select string_agg(result || '=' || n, ',' order by result) from (select result, count(*) n from checkin_attempts group by result) x)
  || ', with device and 8-char token prefix: ' || bool_and(token_prefix ~ '^[0-9a-f]{8}$') from checkin_attempts;
select 'P14 arrival log: ' || string_agg(method || ' ' || delta || ' (' || before_count || '->' || after_count || ')', ', ' order by created_at)
  from reservation_arrivals where reservation_id='60000000-0000-0000-0000-000000000001';

-- ---------- partial party stays valid through seating; desk path (A9, A10) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'P15 1 of 4 by QR: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r2'),1,'key-p15-0001')->>'result');
select test.seat('60000000-0000-0000-0000-000000000002') \g /dev/null   -- 0007n: seating goes through seat_reservation()
select 'P16 seated with 1 of 4: ' || pg_temp.st('60000000-0000-0000-0000-000000000002') || ' (expect seated 1/4 link active)';
select 'P17 1 more at the desk (no QR): ' || (record_arrival('60000000-0000-0000-0000-000000000002',1,'key-p17-0001','ipad-desk')->>'arrived_count') || ' (expect 2)';
select 'P18 last 2 scan after seating: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r2'),2,'key-p18-0001')->>'result')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000002') || ' (expect arrived / seated 4/4 link=arrived)';

-- ---------- undo (D3, D4) ----------
select 'P19 desk +1 then undo: ' || (record_arrival('60000000-0000-0000-0000-000000000007',1,'key-p19-0001')->>'arrived_count') || '->'
  || (record_arrival('60000000-0000-0000-0000-000000000007',-1,'key-p19-0002',null,'host_error')->>'arrived_count')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000007') || ' (expect 1->0 / confirmed 0/3 link active)';
do $$ begin perform record_arrival('60000000-0000-0000-0000-000000000007',1,'key-p20-0001'); perform record_arrival('60000000-0000-0000-0000-000000000007',-1,'key-p20-0002'); raise exception 'P20 FAIL';
exception when invalid_parameter_value then raise notice 'P20 PASS undo needs a reason'; end $$;
select 'P21 undo after full: ' || (record_arrival('60000000-0000-0000-0000-000000000001',-2,'key-p21-0001',null,'guest_left')->>'arrived_count')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect 4 / arrived 4/6 link stays arrived - no revival)';
select 'P22 they come back at the desk: ' || (record_arrival('60000000-0000-0000-0000-000000000001',2,'key-p22-0001')->>'result') || ' (expect already_arrived)';
do $$ begin perform record_arrival('60000000-0000-0000-0000-000000000001',1,'key-p23-0001'); raise exception 'P23 FAIL';
exception when invalid_parameter_value then raise notice 'P23 PASS desk cannot exceed the party size'; end $$;

-- ---------- protected columns and status rules ----------
do $$ begin update reservations set arrived_count = 1 where id='60000000-0000-0000-0000-000000000006'; raise exception 'P24 FAIL';
exception when insufficient_privilege then raise notice 'P24 PASS arrived_count not writable directly'; end $$;
do $$ begin update reservations set party_size = 5 where id='60000000-0000-0000-0000-000000000006'; raise exception 'P25 FAIL';
exception when insufficient_privilege then raise notice 'P25 PASS party_size only via change_party_size'; end $$;
reset role;
insert into tables (id,restaurant_id,label,seats_max) values   -- 0007n: free tables so r09 and r05 can be seated
 ('40000000-0000-0000-0000-000000000019','20000000-0000-0000-0000-00000000000a','T19',4),
 ('40000000-0000-0000-0000-000000000015','20000000-0000-0000-0000-00000000000a','T15',4);
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select test.seat('60000000-0000-0000-0000-000000000009') \g /dev/null   -- 0007n: seating goes through seat_reservation()
select 'P26 seated with nothing counted = whole party: ' || pg_temp.st('60000000-0000-0000-0000-000000000009')
  || ' logged as ' || (select method from reservation_arrivals where reservation_id='60000000-0000-0000-0000-000000000009');
do $$ begin update reservations set status='completed' where id='60000000-0000-0000-0000-000000000008'; raise exception 'P27 FAIL';
exception when invalid_parameter_value then raise notice 'P27 PASS completing with 0 arrivals refused (use no_show)'; end $$;
select 'P28 2 of 3 then completed: ' || (record_arrival('60000000-0000-0000-0000-000000000005',2,'key-p28-0001')->>'arrived_count');
select test.seat('60000000-0000-0000-0000-000000000005') \g /dev/null   -- 0007n: seating goes through seat_reservation()
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000005';
reset role;
select 'P29 completion (no link was issued for this booking): ' || status || ' arrived=' || arrived_count || ' no_show_count=' || no_show_count
  || ' link=' || (select revoke_reason from reservation_guest_tokens where reservation_id = r.id union all select 'none' limit 1)
  from reservations r where id='60000000-0000-0000-0000-000000000005';
select 'P30 partial no-show does not mark the guest as no-show risk: ' || no_show_risk
  from guest_flags('20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001');

-- ---------- after the business-day cutoff (D1) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'P31 first scan of yesterday''s booking: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r4'))->>'result') || ' (expect wrong_day)';
select 'P32 2 of 4 recorded at the desk last night: ' || (record_arrival('60000000-0000-0000-0000-000000000004',2,'key-p32-0001')->>'arrived_count');
select 'P33 stragglers scan after the cutoff: ' || (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r4'),2,'key-p33-0001')->>'result') || ' (expect arrived)';

-- ---------- party size changes (B1-B5) ----------
select 'P34 change days ahead, no approval: ' || (change_party_size('60000000-0000-0000-0000-000000000003',5,'phone','guests_added')->>'result');
select 'P35 change after arrival: ' || (change_party_size('60000000-0000-0000-0000-000000000001',7,'desk','guests_added'))::text;
do $$ begin perform grant_manager_approval('60000000-0000-0000-0000-000000000001',7); raise exception 'P36 FAIL';
exception when insufficient_privilege then raise notice 'P36 PASS a host cannot create approval codes'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
insert into tok values ('code', grant_manager_approval('60000000-0000-0000-0000-000000000001',7)->>'code');
select 'P37 manager redeeming their own code: ' || (change_party_size('60000000-0000-0000-0000-000000000001',7,'desk','guests_added',null,(select v from tok where name='code')))::text || ' (expect approval_invalid / self_approval)';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'P38 host applies with the manager''s code: ' || (change_party_size('60000000-0000-0000-0000-000000000001',7,'desk','guests_added',null,(select v from tok where name='code'))->>'result')
  || ' / ' || pg_temp.st('60000000-0000-0000-0000-000000000001') || ' (expect changed / arrived 6/7 link stays revoked)';
select 'P39 used code again: ' || (change_party_size('60000000-0000-0000-0000-000000000001',8,'desk','guests_added',null,(select v from tok where name='code'))->>'result') || ' (expect approval_invalid)';
reset role;
select 'P40 guest page after increase on a full party: ' || coalesce((select get_guest_reservation(v)::text from tok where name='r1'), 'null') || ' (expect null)';
select 'P41 change log: ' || old_size || '->' || new_size || ' reasons=' || array_to_string(approval_reasons, ',')
  || ' approver is manager=' || (approver = '00000000-0000-0000-0000-0000000000a2') || ' actor is host=' || (actor = '00000000-0000-0000-0000-0000000000a3')
  from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000001';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform change_party_size('60000000-0000-0000-0000-000000000001',5,'desk','guests_not_coming'); raise exception 'P42 FAIL';
exception when invalid_parameter_value then raise notice 'P42 PASS cannot go below arrived (6)'; end $$;
select 'P43 more than the tables seat: ' || (change_party_size('60000000-0000-0000-0000-000000000001',9,'desk','guests_added')->'reasons')::text || ' (expect over_seats among reasons)';
reset role;
insert into deposits (restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,status)
 values ('20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000003','per_cover',5,100,0,'collected');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'P44 decrease with a collected deposit needs a manager: ' || (change_party_size('60000000-0000-0000-0000-000000000003',3,'phone','guests_not_coming')->'reasons')::text;
select 'P45 increase with a collected per-cover deposit: ' || (x->>'deposit_action') || ' ' || (x->>'deposit_delta') || ' (expect topup_due 100.00)'
  from (select change_party_size('60000000-0000-0000-0000-000000000003',6,'phone','guests_added') x) q;
reset role;

-- ---------- tenancy and logs (E1, E3) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
do $$ begin perform record_arrival('60000000-0000-0000-0000-000000000006',1,'key-p46-0001'); raise exception 'P46 FAIL';
exception when no_data_found then raise notice 'P46 PASS host of another restaurant cannot record arrivals'; end $$;
do $$ begin perform change_party_size('60000000-0000-0000-0000-000000000006',3,'phone','guests_added'); raise exception 'P47 FAIL';
exception when no_data_found then raise notice 'P47 PASS host of another restaurant cannot change party size'; end $$;
select 'P48 host B sees Kilo arrival/change logs: ' || (select count(*) from reservation_arrivals) + (select count(*) from party_size_changes) || ' (expect 0)';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin insert into reservation_arrivals (reservation_id,restaurant_id,delta,before_count,after_count,method)
  values ('60000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a',1,0,1,'desk'); raise exception 'P49 FAIL';
exception when insufficient_privilege then raise notice 'P49 PASS staff cannot write the arrival log directly'; end $$;
do $$ begin perform 1 from checkin_attempts; raise exception 'P50 FAIL';
exception when insufficient_privilege then raise notice 'P50 PASS failed check-in log is server-only'; end $$;
reset role;
do $$ begin update reservation_arrivals set delta = 9; raise exception 'P51 FAIL';
exception when insufficient_privilege then raise notice 'P51 PASS arrival log is append-only, even for the owner'; end $$;
do $$ begin delete from party_size_changes; raise exception 'P52 FAIL';
exception when insufficient_privilege then raise notice 'P52 PASS party size log is append-only'; end $$;

-- ---------- health notes for companions (D9) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform add_health_note('60000000-0000-0000-0000-000000000006','Guest 2','peanuts','severe',true,null,'phone','v1'); raise exception 'P53 FAIL';
exception when invalid_parameter_value then raise notice 'P53 PASS consent must be in person from the guest concerned'; end $$;
do $$ begin perform add_health_note('60000000-0000-0000-0000-000000000006','Sara Ali','peanuts','severe',true,null,'in_person','v1'); raise exception 'P54 FAIL';
exception when check_violation then raise notice 'P54 PASS a name cannot be used as the seat label'; end $$;
select 'P55 note added: ' || (add_health_note('60000000-0000-0000-0000-000000000006','Guest 2','peanuts','severe',true,'carries EpiPen','in_person','v1') is not null);
select 'P56 host sees it: ' || count(*) from reservation_health_notes;
do $$ begin update reservation_health_notes set severity = 'mild'; raise exception 'P57 FAIL';
exception when insufficient_privilege then raise notice 'P57 PASS staff cannot edit health notes'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
select 'P58 host of another restaurant sees it: ' || count(*) || ' (expect 0)' from reservation_health_notes;
reset role;
select 'P59 consent recorded against the booking and seat: ' || (reservation_id is not null and guest_id is null and subject_label = 'Guest 2' and source = 'in_person')
  from consents where reservation_id = '60000000-0000-0000-0000-000000000006';
select 'P60 audit row has no health content: ' || (changes::text !~* 'peanut|severe|epipen') from audit_log where table_name = 'reservation_health_notes';
alter table reservations disable trigger user;
update reservations set starts_at = now() - interval '40 days', ends_at = now() - interval '40 days' + interval '2 hours'
 where id='60000000-0000-0000-0000-000000000006';
alter table reservations enable trigger user;
set role service_role;
select 'P61 purge after 30 days: ' || app.purge_health_notes() || ' (expect 1)';
reset role;
select 'P62 tombstone kept, content gone: ' || (allergen_code is null and severity is null and note is null and purged_at is not null and seat_label = 'Guest 2')
  from reservation_health_notes;

-- ---------- regression from 0006.1 (Q07, Q09, Q10, Q11) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform issue_guest_token('60000000-0000-0000-0000-000000000002'); raise exception 'P63 FAIL';
exception when invalid_parameter_value then raise notice 'P63 PASS no new link while the party is in'; end $$;
reset role;
do $$ begin update reservation_guest_tokens set revoked_at = null where reservation_id='60000000-0000-0000-0000-000000000001'; raise exception 'P64 FAIL';
exception when insufficient_privilege then raise notice 'P64 PASS revoked link cannot be revived'; end $$;
select 'P65 untouched booking keeps its link: ' || pg_temp.st('60000000-0000-0000-0000-000000000007');
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000007';
select 'P66 cancel: ' || pg_temp.st('60000000-0000-0000-0000-000000000007') || ' (expect link=cancelled)';

-- ---------- covers (actual vs booked) ----------
insert into service_periods (id,restaurant_id,name,first_seating,last_seating,covers_cap_per_30)
 values ('80000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','All day','00:00','23:45',10);
update reservations set service_period_id='80000000-0000-0000-0000-000000000001' where id='60000000-0000-0000-0000-000000000005';
set role service_role;
select 'P67a refresh: ' || refresh_daily_covers('20000000-0000-0000-0000-00000000000a', app.business_date('20000000-0000-0000-0000-00000000000a', (select starts_at from reservations where id='60000000-0000-0000-0000-000000000005')));
select 'P67 daily covers for the 2-of-3 completed booking: completed=' || completed_covers || ' no_show_covers=' || no_show_covers || ' booked=' || booked_covers
  || ' (expect completed=2 no_show_covers=1 booked=3)'
  from daily_covers where restaurant_id='20000000-0000-0000-0000-00000000000a' and service_period_id='80000000-0000-0000-0000-000000000001';
reset role;
