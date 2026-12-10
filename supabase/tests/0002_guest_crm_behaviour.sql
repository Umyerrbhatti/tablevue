\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
-- ---------- fixtures (as service: auth.uid() is null) ----------
insert into auth.users (id) values
 ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a2'),
 ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),
 ('00000000-0000-0000-0000-0000000000a5') on conflict do nothing;
insert into organizations (id,name,slug) values
 ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
 ('10000000-0000-0000-0000-000000000002','Other Group','other');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo'),
 ('20000000-0000-0000-0000-00000000000c','10000000-0000-0000-0000-000000000002','Elsewhere','else');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a2','Mgr A','member'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a5','Other owner','owner');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-00000000000a','20000000-0000-0000-0000-00000000000a','T1',4),
 ('40000000-0000-0000-0000-00000000000b','20000000-0000-0000-0000-00000000000b','T1',4);
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Leilani Makoa','+966558809908','20000000-0000-0000-0000-00000000000a');

select 'T01 system+default tags seeded per org: ' || count(*) from tags where org_id='10000000-0000-0000-0000-000000000001';

-- ---------- R1 double booking ----------
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',3,'2026-11-27 17:00+00','Severe lactose intolerance, please check all sauces.'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',null,2,'2026-11-27 17:30+00','No special requests');
select 'T02 ends_at defaulted from party size: ' || (ends_at - starts_at) from reservations where id='60000000-0000-0000-0000-000000000001';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-00000000000a');
do $$ begin
  insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-00000000000a');
  raise exception 'T03 FAIL: overlap accepted';
exception when exclusion_violation then raise notice 'T03 PASS overlapping booking on same table rejected'; end $$;
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000001';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-00000000000a');
select 'T04 after cancel, slot reusable; first booking active=' || (select is_active from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000001');
do $$ begin
  update reservations set status='booked' where id='60000000-0000-0000-0000-000000000001';
  raise exception 'T05 FAIL: reactivation into taken slot accepted';
exception when exclusion_violation then raise notice 'T05 PASS re-activating cancelled booking into a taken slot rejected'; end $$;

-- ---------- Allergy auto-tag (EN + AR + negative) ----------
select 'T06 EN allergy -> reservation tag: ' || exists(select 1 from reservation_tags rt join tags t on t.id=rt.tag_id where rt.reservation_id='60000000-0000-0000-0000-000000000001' and t.system_key='allergy' and rt.source='auto')
    || ', guest tag: ' || exists(select 1 from guest_tags gt join tags t on t.id=gt.tag_id where gt.guest_id='50000000-0000-0000-0000-000000000001' and t.system_key='allergy');
select 'T07 "No special requests" not tagged: ' || not exists(select 1 from reservation_tags where reservation_id='60000000-0000-0000-0000-000000000002');
insert into reservations (id,restaurant_id,party_size,starts_at,guest_request) values
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000b',2,'2026-11-27 18:00+00','ابني عنده حساسية من المكسرات');
select 'T08 Arabic allergy tagged: ' || exists(select 1 from reservation_tags where reservation_id='60000000-0000-0000-0000-000000000003');
insert into reservations (id,restaurant_id,party_size,starts_at,guest_request) values
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',2,'2026-11-28 18:00+00','Coconut dessert for my wife please');
select 'T09 "coconut" does not trigger nut rule: ' || not exists(select 1 from reservation_tags where reservation_id='60000000-0000-0000-0000-000000000004');

-- ---------- Reviews + trigger-maintained avg_rating ----------
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',3,'2026-11-20 17:00+00','completed');
insert into reviews (reservation_id,rating,comment,source) values
 ('60000000-0000-0000-0000-000000000005',5,'Wonderful','host'),
 ('60000000-0000-0000-0000-000000000001',2,'Sauce had dairy','guest-whatsapp');
select 'T10 avg_rating=' || avg_rating || ' count=' || review_count from guests where id='50000000-0000-0000-0000-000000000001';
select 'T11 rating<=3 auto follow_up: ' || follow_up from reviews where rating=2;
update reviews set rating=4 where rating=2;
select 'T12 after edit avg_rating=' || avg_rating from guests where id='50000000-0000-0000-0000-000000000001';
do $$ begin
  insert into reviews (reservation_id,rating,source) values ('60000000-0000-0000-0000-000000000005',3,'host');
  raise exception 'T13 FAIL'; exception when unique_violation then raise notice 'T13 PASS one review per reservation'; end $$;
update guests set avg_rating=1.00 where id='50000000-0000-0000-0000-000000000001';
select 'T14 direct write to avg_rating ignored: ' || avg_rating from guests where id='50000000-0000-0000-0000-000000000001';

-- ---------- R5 one open session per table ----------
insert into table_sessions (restaurant_id,table_id,party_size) values ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-00000000000a',2);
do $$ begin
  insert into table_sessions (restaurant_id,table_id,party_size) values ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-00000000000a',2);
  raise exception 'T15 FAIL'; exception when unique_violation then raise notice 'T15 PASS second host cannot seat an occupied table'; end $$;

-- ---------- R4 cross-tenant FK ----------
do $$ begin
  insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-00000000000b');
  raise exception 'T16 FAIL'; exception when foreign_key_violation then raise notice 'T16 PASS reservation at A cannot hold a table at B'; end $$;

-- ---------- R3 outbox ----------
insert into pos_integrations (org_id,restaurant_id,provider,credentials_secret_id) values
 ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','foodics',gen_random_uuid());
update reservations set party_size=4 where id='60000000-0000-0000-0000-000000000004';
select 'T17 outbox: no POS job for a booking not in the venue: ' || count(*) || ' (expect 0; 0006.2 pushes on seating)' from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000004';

-- ========== RLS as Host A (restaurant A only) ==========
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'T18 hostA sees reservations: ' || count(*) || ' (expect 4, all at A)' from reservations;
select 'T19 hostA sees Cielo reservation: ' || count(*) from reservations where restaurant_id='20000000-0000-0000-0000-00000000000b';
select 'T20 hostA sees guest Leilani: ' || count(*) from guests;
update reservations set guest_request='Severe lactose intolerance. No butter.' where id='60000000-0000-0000-0000-000000000001';
reset role;   -- 0007ab (P-2): guest_request columns are not client-readable; check as owner
select 'T21 original frozen: ' || (guest_request_original = 'Severe lactose intolerance, please check all sauces.') || ', edited_by set: ' || (guest_request_edited_by is not null) from reservations where id='60000000-0000-0000-0000-000000000001';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'T22 hostA reads audit_log rows: ' || count(*) || ' (expect 0, manager+)' from audit_log;
with d as (delete from guest_tags where guest_id='50000000-0000-0000-0000-000000000001' returning 1) select 'T23 hostA removed Allergy guest tag rows: ' || count(*) || ' (expect 0)' from d;
do $$ begin
  insert into tags (org_id,name,is_system,system_key) values ('10000000-0000-0000-0000-000000000001','Allergy2',true,'allergy');
  raise exception 'T24 FAIL'; exception when insufficient_privilege then raise notice 'T24 PASS host cannot create system tags'; end $$;
insert into tags (org_id,name,color) values ('10000000-0000-0000-0000-000000000001','Corner booth','#3DB87A');
do $$ begin
  insert into tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','CORNER BOOTH');
  raise exception 'T25 FAIL'; exception when unique_violation then raise notice 'T25 PASS tag names unique per org, case-insensitive'; end $$;
do $$ begin
  perform credentials_secret_id from pos_integrations;
  raise exception 'T26 FAIL'; exception when insufficient_privilege then raise notice 'T26 PASS POS secret column not readable via API role'; end $$;
reset role;

-- ========== Host B (Cielo only) ==========
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
select 'T27 hostB sees reservations: ' || count(*) || ' (expect 1, Cielo only)' from reservations;
select 'T28 hostB sees guest Leilani before she visits Cielo: ' || count(*) || ' (expect 0)' from guests;
select 'T29 hostB reviews visible: ' || count(*) || ' (expect 0)' from reviews;
select 'T30 upsert_guest finds existing org guest by phone: ' || (upsert_guest('20000000-0000-0000-0000-00000000000b','Leilani M','+966 55 880 9908') = '50000000-0000-0000-0000-000000000001');
select 'T31 hostB now sees Leilani (shared CRM): ' || count(*) from guests;
do $$ begin perform upsert_guest('20000000-0000-0000-0000-00000000000a','X','+966500000000');
  raise exception 'T32 FAIL'; exception when insufficient_privilege then raise notice 'T32 PASS hostB cannot use restaurant A'; end $$;
reset role;

-- ========== Manager A ==========
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
select 'T33 managerA audit rows (guest_request edit present): ' || count(*) filter (where table_name='reservations' and changes ? 'guest_request') from audit_log;
with d as (delete from guest_tags gt using tags t where t.id=gt.tag_id and t.system_key='allergy' and gt.guest_id='50000000-0000-0000-0000-000000000001' returning 1)
  select 'T34 managerA can remove Allergy guest tag: ' || count(*);
reset role;

-- ========== Owner / other org ==========
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select 'T35 owner sees reservations across group: ' || count(*) || ' (expect 5)' from reservations;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a5',false);
select 'T36 other org owner sees Kilo data: res=' || (select count(*) from reservations) || ' guests=' || (select count(*) from guests) || ' tags=' || (select count(*) from tags where org_id='10000000-0000-0000-0000-000000000001');
reset role;
set role anon; select set_config('request.jwt.claim.sub','',false);
do $$ begin perform 1 from reservations; raise exception 'T37 FAIL';
exception when insufficient_privilege then raise notice 'T37 PASS anon has no access'; end $$;
reset role;
select 'T38 audit_log append-only: ' || 'checking';
do $$ begin delete from audit_log; raise exception 'T38 FAIL';
exception when insufficient_privilege then raise notice 'T38 PASS audit rows cannot be deleted'; end $$;
