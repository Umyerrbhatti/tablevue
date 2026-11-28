-- UNREVIEWED DRAFT. Behaviour tests for 20261127220000_allergy_profile_retention_draft.sql (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Recent Visitor','+966500000001'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Old Visitor','+966500000002'),
 ('50000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','No Consent','+966500000003'),
 ('50000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','Withdraws','+966500000004'),
 ('50000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','Legacy Row','+966500000005');

do $$ begin insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000001','health_data_allergy_profiles',true,'in_person');
raise exception 'A01 FAIL'; exception when check_violation then raise notice 'A01 PASS unknown consent purpose rejected'; end $$;
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000003','tree_nuts','allergy');
raise exception 'A02 FAIL'; exception when check_violation then raise notice 'A02 PASS no profile allergy without the remember consent'; end $$;
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000003','health_data_allergy',true,'in_person');
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000003','tree_nuts','allergy');
raise exception 'A03 FAIL'; exception when check_violation then raise notice 'A03 PASS visit-only allergy consent does not allow profile storage'; end $$;

insert into consents (guest_id,purpose,granted,source)
select g, 'health_data_allergy_profile', true, 'in_person' from unnest(array[
 '50000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000002','50000000-0000-0000-0000-000000000004','50000000-0000-0000-0000-000000000005']::uuid[]) g;
insert into guest_allergens (guest_id,allergen_code,severity,notes) values
 ('50000000-0000-0000-0000-000000000001','tree_nuts','allergy','old free text'),
 ('50000000-0000-0000-0000-000000000002','tree_nuts','allergy',null),
 ('50000000-0000-0000-0000-000000000004','tree_nuts','allergy',null),
 ('50000000-0000-0000-0000-000000000005','tree_nuts','allergy',null);
select 'A04 rows stored with consent: ' || count(*) from guest_allergens;

-- Withdrawal deletes at once
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000004','health_data_allergy_profile',false,'phone');
select 'A05 withdrawal deleted the profile allergy data: ' || not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000004');
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000004','tree_nuts','allergy');
raise exception 'A06 FAIL'; exception when check_violation then raise notice 'A06 PASS cannot re-add after withdrawal'; end $$;
select 'A07 withdrawal kept in consent history: ' || count(*) || ' rows' from consents
 where guest_id='50000000-0000-0000-0000-000000000004' and purpose='health_data_allergy_profile';

-- Ageing: Old Visitor last visited 25 months ago, Recent Visitor 3 months ago (rows backdated)
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()-interval '3 months','completed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',2,now()-interval '25 months','completed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',2,now()-interval '1 month','cancelled');
update guest_allergens set created_at = now()-interval '30 months'
 where guest_id in ('50000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000002');
-- Legacy row: consent row missing (simulate data from before 0008b by removing it as superuser)
alter table consents disable trigger consents_append_only;
delete from consents where guest_id='50000000-0000-0000-0000-000000000005';
alter table consents enable trigger consents_append_only;

set role authenticated;
do $$ begin perform app.purge_allergy_profiles(); raise exception 'A08 FAIL';
exception when insufficient_privilege then raise notice 'A08 PASS staff cannot run the purge'; end $$;
reset role;
set role service_role;
select 'A09 purge summary: ' || app.purge_allergy_profiles()::text;
reset role;
select 'A10 recent visitor kept (visit 3 months ago): ' || exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001');
select 'A11 old visitor deleted (last visit 25 months; a cancelled booking is not a visit): ' || not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000002');
select 'A12 legacy row without consent deleted: ' || not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000005');
select 'A13 free text cleared after 30 days, structured data kept: ' || (notes is null) || '/' || allergen_code
  from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001';
set role service_role;
select 'A14 second purge is a no-op: ' || app.purge_allergy_profiles()::text;
reset role;
delete from guests where id='50000000-0000-0000-0000-000000000001';
select 'A15 erasure removes allergy data and consents: ' || (not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001'))
  || '/' || (not exists (select 1 from consents where guest_id='50000000-0000-0000-0000-000000000001'));
select 'A16 functions security definer with fixed search_path: ' || bool_and(p.prosecdef and p.proconfig @> array['search_path=""'])
  from pg_proc p where p.proname in ('guest_allergens_consent_guard','consents_allergy_withdrawal','purge_allergy_profiles');
