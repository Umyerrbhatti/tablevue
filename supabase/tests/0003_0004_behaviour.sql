\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures (service context). Kilo Jeddah (A) and Cielo (B) in one org; host A, manager A, host B.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a2'),('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','{"business_day_cutoff_hour":4}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','{}');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a2','Mgr A'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Leilani Makoa','+966558809908','20000000-0000-0000-0000-00000000000a');
insert into service_periods (id,restaurant_id,name,first_seating,last_seating) values
 ('80000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','Lunch','12:00','16:00'),
 ('80000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','Dinner','18:00','01:00');

-- ---------- settings validation + business date ----------
do $$ begin update restaurants set settings='{"guest_flags":{"cancel_count":"abc"}}' where slug='cielo';
  raise exception 'B01 FAIL'; exception when check_violation then raise notice 'B01 PASS non-numeric guest_flags setting rejected'; end $$;
do $$ begin update restaurants set settings='{"business_day_cutoff_hour":9}' where slug='cielo';
  raise exception 'B02 FAIL'; exception when check_violation then raise notice 'B02 PASS cut-off hour outside 0-6 rejected'; end $$;
select 'B03 00:30 Riyadh on 28 Nov belongs to business date: ' || app.business_date('20000000-0000-0000-0000-00000000000a','2026-11-27 21:30+00');
select 'B04 same instant with cut-off 0 (Cielo default 4 applies): ' || app.business_date_at('2026-11-27 21:30+00','Asia/Riyadh',0);
do $$ begin insert into service_periods (restaurant_id,name,first_seating,last_seating) values ('20000000-0000-0000-0000-00000000000a','Late lunch','15:00','17:00');
  raise exception 'B05 FAIL'; exception when check_violation then raise notice 'B05 PASS overlapping service period rejected'; end $$;

-- ---------- reservations: period auto-assign ----------
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,'2026-11-27 17:00+00','booked'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000b',null,2,'2026-11-27 17:00+00','booked');
select 'B06 20:00 local booking assigned to: ' || sp.name from reservations r join service_periods sp on sp.id=r.service_period_id where r.id='60000000-0000-0000-0000-000000000001';

-- ---------- deposits: composite FK, versioned terms ----------
insert into deposit_policies (id,restaurant_id,model,amount,terms_text) values
 ('90000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','per_cover',100,'Deposit refundable up to 48 hours before.');
update deposit_policies set terms_text='Deposit refundable up to 24 hours before.' where id='90000000-0000-0000-0000-000000000001';
select 'B07 terms versions stored: ' || count(*) || ', v1 text preserved: ' ||
  bool_or(version=1 and terms_text like '%48 hours%') from deposit_terms_versions;
select 'B08 quote 4 covers: ' || deposit_quote('20000000-0000-0000-0000-00000000000a',null,4,1);
do $$ begin insert into deposits (restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount) values
  ('20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','per_cover',4,100,400);
  raise exception 'B09 FAIL'; exception when check_violation then raise notice 'B09 PASS deposit above zero needs accepted terms'; end $$;
insert into deposits (id,restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,terms_policy_id,terms_version,terms_accepted,terms_accepted_at)
 values ('91000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','per_cover',4,100,400,'90000000-0000-0000-0000-000000000001',1,true,now());
do $$ begin insert into deposits (restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount) values
  ('20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000002','none',0,0,0);
  raise exception 'B10 FAIL'; exception when foreign_key_violation then raise notice 'B10 PASS deposit at A cannot reference a Cielo booking'; end $$;
do $$ begin update deposits set terms_version=2 where id='91000000-0000-0000-0000-000000000001';
  raise exception 'B11 FAIL'; exception when insufficient_privilege then raise notice 'B11 PASS accepted terms version cannot be rewritten'; end $$;
do $$ begin update deposit_terms_versions set terms_text='x';
  raise exception 'B12 FAIL'; exception when insufficient_privilege then raise notice 'B12 PASS terms versions are append-only'; end $$;

-- ---------- allergens drive the Allergy tag ----------
-- 0007l: profile allergies need the "remember for future visits" consent.
insert into consents (guest_id,purpose,granted,source,evidence) values ('50000000-0000-0000-0000-000000000001','health_data_allergy_profile',true,'in_person','0007l: remember for future visits');
insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000001','vegetarian','preference');
select 'B13 dietary preference does not tag Allergy: ' || not exists (select 1 from guest_tags gt join tags t on t.id=gt.tag_id where t.system_key='allergy');
insert into guest_allergens (guest_id,allergen_code,severity,epipen_carried) values ('50000000-0000-0000-0000-000000000001','tree_nuts','anaphylaxis',true);
select 'B14 anaphylaxis tags guest: ' || exists (select 1 from guest_tags gt join tags t on t.id=gt.tag_id where t.system_key='allergy' and gt.guest_id='50000000-0000-0000-0000-000000000001')
    || ', and upcoming booking: ' || exists (select 1 from reservation_tags rt join tags t on t.id=rt.tag_id where t.system_key='allergy' and rt.reservation_id='60000000-0000-0000-0000-000000000001');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at) values
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,'2026-12-05 17:00+00');
select 'B15 new booking inherits Allergy from profile: ' || exists (select 1 from reservation_tags where reservation_id='60000000-0000-0000-0000-000000000003');

-- ---------- POS checks, payments, comps, invoices ----------
insert into pos_checks (id,org_id,restaurant_id,reservation_id,subtotal,vat_amount,total) values
 ('a0000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001',1000,150,1150);
insert into payments (restaurant_id,check_id,amount,method) values ('20000000-0000-0000-0000-00000000000a','a0000000-0000-0000-0000-000000000001',1150,'mada');
do $$ begin update payments set amount=1; raise exception 'B16 FAIL';
exception when insufficient_privilege then raise notice 'B16 PASS payments are append-only (refunds are new rows)'; end $$;
select 'B17 first invoice ICV=' || icv || ', PIH is ZATCA seed: ' ||
  (previous_hash = 'NWZlY2ViNjZmZmM4NmYzOGQ5NTI3ODZjNmQ2OTZjNzljMmRiYzIzOWRkNGU5MWI0NjcyOWQ3M2EyN2ZiNTdlOQ==')
  from reserve_invoice('20000000-0000-0000-0000-00000000000a','a0000000-0000-0000-0000-000000000001','simplified',1000,150);
do $$ begin perform reserve_invoice('20000000-0000-0000-0000-00000000000a',null,'simplified',10,1.5);
  raise exception 'B18 FAIL'; exception when lock_not_available then raise notice 'B18 PASS second invoice blocked until first has its hash'; end $$;
select 'B19 finalized: ' || (invoice_hash='HASH-1') from finalize_invoice((select id from invoices where icv=1),'HASH-1','QR-1');
select 'B20 second invoice ICV=' || icv || ', previous_hash chains to first: ' || (previous_hash='HASH-1')
  from reserve_invoice('20000000-0000-0000-0000-00000000000a',null,'simplified',10,1.5);
do $$ begin update invoices set total=0 where icv=1; raise exception 'B21 FAIL';
exception when insufficient_privilege then raise notice 'B21 PASS issued invoice totals immutable'; end $$;
update invoices set zatca_status='reported' where icv=1;
select 'B22 zatca_status still updatable: ' || zatca_status from invoices where icv=1;

-- ---------- daily covers by business date ----------
insert into reservations (restaurant_id,party_size,starts_at,status) values
 ('20000000-0000-0000-0000-00000000000a',3,'2026-11-27 21:30+00','completed');  -- 00:30 local on 28 Nov
select 'B23 refresh rows: ' || refresh_daily_covers('20000000-0000-0000-0000-00000000000a','2026-11-27');
select 'B24 27 Nov dinner booked covers (4 + 3 after-midnight): ' || booked_covers from daily_covers dc join service_periods sp on sp.id=dc.service_period_id
  where dc.business_date='2026-11-27' and sp.name='Dinner';

-- ---------- guest flags ----------
insert into reservations (restaurant_id,guest_id,party_size,starts_at,status)
select '20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2, now() - (i || ' days')::interval, s
  from (values (10,'cancelled'),(20,'cancelled'),(30,'completed'),(40,'no_show'),(50,'no_show')) v(i,s);
select 'B25 flags (5 closed, 2 cancels, 2 no-shows): canceller=' || frequent_canceller || ' no_show_risk=' || no_show_risk || ' frequent=' || frequent_guest
  from guest_flags('20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001');
select 'B26 unknown guest returns one all-false row: ' || count(*) || '/' || bool_or(frequent_guest or frequent_canceller or no_show_risk)
  from guest_flags('20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-0000000000ff');

-- ========== RLS ==========
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false);
select 'B27 hostB (Cielo) sees Kilo: deposits=' || (select count(*) from deposits) || ' payments=' || (select count(*) from payments)
  || ' allergens=' || (select count(*) from guest_allergens) || ' consents=' || (select count(*) from consents)
  || ' visit_stats=' || (select count(*) from guest_visit_stats) || ' periods=' || (select count(*) from service_periods)
  || ' terms=' || (select count(*) from deposit_terms_versions) || ' (expect all 0)';
select 'B28 hostB flags for Kilo guest via function: ' || count(*) || ' rows of data' from guest_flags_for_restaurant('20000000-0000-0000-0000-00000000000a');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'B29 hostA sees own: deposits=' || (select count(*) from deposits) || ' allergens=' || (select count(*) from guest_allergens) || ' visit_stats=' || (select count(*) from guest_visit_stats);
select 'B30 hostA reads invoices: ' || count(*) || ' (expect 0, manager+)' from invoices;
do $$ begin update deposits set status='waived', waived_reason='VIP' where id='91000000-0000-0000-0000-000000000001';
  raise exception 'B31 FAIL'; exception when insufficient_privilege then raise notice 'B31 PASS host cannot waive a deposit'; end $$;
do $$ begin insert into comps (restaurant_id,check_id,amount,reason,approved_by) values ('20000000-0000-0000-0000-00000000000a','a0000000-0000-0000-0000-000000000001',50,'Late main course','00000000-0000-0000-0000-0000000000a3');
  raise exception 'B32 FAIL'; exception when insufficient_privilege then raise notice 'B32 PASS host cannot comp'; end $$;
with d as (delete from guest_allergens returning 1) select 'B33 hostA deleted allergens: ' || count(*) || ' (expect 0, manager+)' from d;
do $$ begin perform reserve_invoice('20000000-0000-0000-0000-00000000000a',null,'simplified',1,0.15);
  raise exception 'B34 FAIL'; exception when insufficient_privilege then raise notice 'B34 PASS staff cannot issue invoices (server only)'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
insert into comps (restaurant_id,check_id,amount,reason,approved_by) values ('20000000-0000-0000-0000-00000000000a','a0000000-0000-0000-0000-000000000001',50,'Late main course','00000000-0000-0000-0000-0000000000ff');
select 'B35 manager comp recorded with own id as approver: ' || (approved_by='00000000-0000-0000-0000-0000000000a2') from comps;
update deposits set status='waived', waived_reason='VIP courtesy' where id='91000000-0000-0000-0000-000000000001';
select 'B36 manager waived deposit; audit rows: ' || count(*) from audit_log where table_name='deposits';
reset role;
set role anon; select set_config('request.jwt.claim.sub','',false);
do $$ declare t text; n int := 0; begin
  foreach t in array array['service_periods','deposit_policies','deposits','allergen_catalog','guest_allergens','table_session_events',
    'pos_checks','payments','check_splits','comps','invoice_counters','invoices','consents','data_requests','daily_covers','deposit_terms_versions','guest_visit_stats']
  loop begin execute format('select 1 from public.%I limit 1', t); n := n + 1; exception when insufficient_privilege then null; end; end loop;
  if n = 0 then raise notice 'B37 PASS anon blocked on all 17 new tables/views'; else raise exception 'B37 FAIL: % readable by anon', n; end if; end $$;
reset role;
