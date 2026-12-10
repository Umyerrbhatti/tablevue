\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007l: health-data retention (Saudi-law rule). One or more checks per rule P1-P4.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
update legal_gates set approved_at = now(), approved_by = 'test fixture (counsel sign-off simulated)' where gate = 'slip_consent_wording';   -- 0007r2 N4
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Guest One','+966500000001','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Guest Two','+966500000002','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','Guest Three','+966500000003','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','Guest Four','+966500000004','20000000-0000-0000-0000-00000000000a');

-- P1: no profile allergy without the "remember for future visits" consent.
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000001','peanuts','allergy');
  raise exception 'RT01 FAIL';
exception when insufficient_privilege then raise notice 'RT01 PASS profile allergy refused without remember consent'; end $$;
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000001','health_data_allergy',true,'web');
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000001','peanuts','allergy');
  raise exception 'RT02 FAIL';
exception when insufficient_privilege then raise notice 'RT02 PASS a booking-time health consent is not a remember consent'; end $$;
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000020','20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','confirmed');
do $$ begin insert into consents (reservation_id,subject_label,purpose,granted,source)
  values ('60000000-0000-0000-0000-000000000020','Seat 1','health_data_allergy_profile',true,'in_person');
  raise exception 'RT03 FAIL';
exception when check_violation then raise notice 'RT03 PASS remember consent must belong to a guest, not a booking seat'; end $$;
insert into consents (guest_id,purpose,granted,source,evidence)
select g, 'health_data_allergy_profile', true, 'in_person', 'remember for future visits v1'
  from unnest(array['50000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000002',
                    '50000000-0000-0000-0000-000000000003','50000000-0000-0000-0000-000000000004']::uuid[]) g;
insert into guest_allergens (guest_id,allergen_code,severity,epipen_carried,notes) values
 ('50000000-0000-0000-0000-000000000001','peanuts','anaphylaxis',true,'pen in bag'),
 ('50000000-0000-0000-0000-000000000002','milk','intolerance',false,null),
 ('50000000-0000-0000-0000-000000000003','sesame','allergy',false,null),
 ('50000000-0000-0000-0000-000000000004','gluten','intolerance',false,null);
select case when (select count(*) from guest_allergens) = 4 and (select notes_recorded_at is not null from guest_allergens
                   where guest_id='50000000-0000-0000-0000-000000000001')
  then 'NOTICE RT04 PASS with consent the profile keeps code, severity, EpiPen and stamps the free text' else 'NOTICE RT04 FAIL' end;

-- P2: withdrawal deletes at once.
insert into consents (guest_id,purpose,granted,source,evidence)
values ('50000000-0000-0000-0000-000000000002','health_data_allergy_profile',false,'phone','guest asked to forget');
select case when not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000002')
  then 'NOTICE RT05 PASS consent withdrawal deletes profile allergies immediately' else 'NOTICE RT05 FAIL' end;
do $$ begin insert into guest_allergens (guest_id,allergen_code,severity) values ('50000000-0000-0000-0000-000000000002','milk','intolerance');
  raise exception 'RT06 FAIL';
exception when insufficient_privilege then raise notice 'RT06 PASS no new profile allergy after withdrawal'; end $$;

-- Age records: G1 created 13 months ago with a visit 1 month ago; G3 created 30 months ago, last visit 25 months ago;
-- G4 created 30 months ago, visit 6 months ago.
alter table guest_allergens disable trigger user;
update guest_allergens set created_at = now() - interval '13 months', notes_recorded_at = now() - interval '40 days'
 where guest_id='50000000-0000-0000-0000-000000000001';
update guest_allergens set created_at = now() - interval '30 months' where guest_id in
 ('50000000-0000-0000-0000-000000000003','50000000-0000-0000-0000-000000000004');
alter table guest_allergens enable trigger user;
alter table reservations disable trigger user;
insert into reservations (id,org_id,restaurant_id,guest_id,party_size,starts_at,ends_at,status) values
 ('60000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()-interval '1 month',now()-interval '1 month'+interval '2 hours','completed'),
 ('60000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000003',2,now()-interval '25 months',now()-interval '25 months'+interval '2 hours','completed'),
 ('60000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000004',2,now()-interval '6 months',now()-interval '6 months'+interval '2 hours','completed');
alter table reservations enable trigger user;
set role service_role;
select 'RT07 retention run: ' || app.retain_allergy_profiles()::text;
reset role;
select case when not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000003')
  then 'NOTICE RT08 PASS deleted after 24 months without a visit' else 'NOTICE RT08 FAIL' end;
select case when exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000004')
  then 'NOTICE RT09 PASS old record kept while the guest still visits (visit within 24 months)' else 'NOTICE RT09 FAIL' end;
select case when (select notes = 'pen in bag' and allergen_code = 'peanuts' and severity = 'anaphylaxis' and epipen_carried
                    from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001')
  then 'NOTICE RT10 PASS [LEGAL-BLOCKED P5] profile free text kept past 30 days (until guest deletion)' else 'NOTICE RT10 FAIL' end;
-- Visit definition (Option A): arrived counts; cancelled and no-show do not.
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','Guest Five','+966500000005','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','Guest Six','+966500000006','20000000-0000-0000-0000-00000000000a');
insert into consents (guest_id,purpose,granted,source) values
 ('50000000-0000-0000-0000-000000000005','health_data_allergy_profile',true,'in_person'),
 ('50000000-0000-0000-0000-000000000006','health_data_allergy_profile',true,'in_person');
insert into guest_allergens (guest_id,allergen_code,severity) values
 ('50000000-0000-0000-0000-000000000005','milk','allergy'),('50000000-0000-0000-0000-000000000006','milk','allergy');
alter table guest_allergens disable trigger user;
update guest_allergens set created_at = now() - interval '30 months' where guest_id in
 ('50000000-0000-0000-0000-000000000005','50000000-0000-0000-0000-000000000006');
alter table guest_allergens enable trigger user;
alter table reservations disable trigger user;
insert into reservations (id,org_id,restaurant_id,guest_id,party_size,starts_at,ends_at,status) values
 ('60000000-0000-0000-0000-000000000051','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000005',2,now()-interval '2 months',now()-interval '2 months'+interval '2 hours','no_show'),
 ('60000000-0000-0000-0000-000000000052','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000005',2,now()-interval '1 month',now()-interval '1 month'+interval '2 hours','cancelled'),
 ('60000000-0000-0000-0000-000000000061','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000006',2,now()-interval '3 months',now()-interval '3 months'+interval '2 hours','arrived');
alter table reservations enable trigger user;
set role service_role; select app.retain_allergy_profiles() \g /dev/null
reset role;
select case when not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000005')
  then 'NOTICE RT09a PASS cancelled and no-show bookings are not visits (deleted after 24 months)' else 'NOTICE RT09a FAIL' end;
select case when exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000006')
  then 'NOTICE RT09b PASS an arrived booking counts as a visit (kept)' else 'NOTICE RT09b FAIL' end;
delete from guest_allergens where guest_id='50000000-0000-0000-0000-000000000006';
select case when (select bool_and(reconfirm_due) from guest_allergens) and (select count(*) from guest_allergens) = 2
  then 'NOTICE RT11 PASS records older than 12 months flagged for re-confirmation' else 'NOTICE RT11 FAIL' end;
-- P4: re-confirmation by a host clears the flag.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
select public.reconfirm_guest_allergy((select id from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001')) \g /dev/null
reset role;
set role service_role; select app.retain_allergy_profiles() \g /dev/null
reset role;
select case when not (select reconfirm_due from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001')
  then 'NOTICE RT12 PASS re-confirmation clears the flag and the next run leaves it clear' else 'NOTICE RT12 FAIL' end;
-- P1 safety net: a record without current consent is removed by the nightly run.
alter table consents disable trigger user;
insert into consents (org_id,guest_id,purpose,granted,source) values ('10000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000004','health_data_allergy_profile',false,'phone');
alter table consents enable trigger user;
set role service_role; select app.retain_allergy_profiles() \g /dev/null
reset role;
select case when not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000004')
  then 'NOTICE RT13 PASS nightly run removes any profile allergy without current consent' else 'NOTICE RT13 FAIL' end;

-- P3: booking notes and slip content are purged after 30 days, guest or guestless.
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-00000000000a','20000000-0000-0000-0000-00000000000a','T1',4);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000011','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '2 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000012','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '2 hours','confirmed');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000011','Seat 1','peanuts','severe',true,'pen in bag','in_person','v1') \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000012','Seat 1','milk','mild',false,'no cream','in_person','v1') \g /dev/null
select public.enqueue_notes_slip('60000000-0000-0000-0000-000000000011','p1') \g /dev/null
select public.enqueue_notes_slip('60000000-0000-0000-0000-000000000012','p1') \g /dev/null
reset role;
set role service_role;
select case when app.purge_health_notes() = 0 then 'NOTICE RT14 PASS nothing purged inside the 30-day window' else 'NOTICE RT14 FAIL' end;
reset role;
alter table reservations disable trigger user;
update reservations set starts_at = now() - interval '31 days', ends_at = now() - interval '31 days' + interval '2 hours'
 where id in ('60000000-0000-0000-0000-000000000011','60000000-0000-0000-0000-000000000012');
alter table reservations enable trigger user;
set role service_role;
select case when app.purge_health_notes() = 3 then 'NOTICE RT15 PASS purge covers the 2 booking notes and the guestless slip (0007r2 S-a)' else 'NOTICE RT15 FAIL' end;
reset role;
select case when (select count(*) from reservation_health_notes where reservation_id in
                   ('60000000-0000-0000-0000-000000000011','60000000-0000-0000-0000-000000000012')
                   and purged_at is not null and allergen_code is null and note is null) = 2
  then 'NOTICE RT16 PASS booking health notes purged after 30 days for guest AND guestless bookings' else 'NOTICE RT16 FAIL' end;
select case when (select count(*) from notes_slip_records where content ? 'notes' and content_purged_at is null) = 1
              and exists (select 1 from notes_slip_records where reservation_id='60000000-0000-0000-0000-000000000011' and content ? 'notes')
  then 'NOTICE RT17 PASS guest slip kept after 30 days (until erasure, 0007r R2); guestless slip purged (S-a)' else 'NOTICE RT17 FAIL' end;
do $$ begin update notes_slip_records set content = '{"notes":[]}'; raise exception 'RT18 FAIL';
exception when insufficient_privilege then raise notice 'RT18 PASS slip records still append-only outside the purge'; end $$;
select case when exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001')
  then 'NOTICE RT19 PASS booking purge leaves the consented profile allergy alone' else 'NOTICE RT19 FAIL' end;

-- P2: erasure removes the profile (cascade).
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
select public.erase_guest('50000000-0000-0000-0000-000000000001') \g /dev/null
reset role;
select case when not exists (select 1 from guest_allergens where guest_id='50000000-0000-0000-0000-000000000001')
  then 'NOTICE RT20 PASS erasure deletes the profile allergies' else 'NOTICE RT20 FAIL' end;
select case when (select count(*) from audit_log where changes::text ~* 'pen in bag|no cream') = 0
  then 'NOTICE RT21 PASS no health free text in the audit log' else 'NOTICE RT21 FAIL' end;
-- 0007r: the guest's slip (full text) went with the erasure; the guestless booking's slip stays.
select case when not exists (select 1 from notes_slip_records where reservation_id='60000000-0000-0000-0000-000000000011')
  then 'NOTICE RT22 PASS slip record erased with the guest' else 'NOTICE RT22 FAIL' end;
select case when exists (select 1 from notes_slip_records where reservation_id='60000000-0000-0000-0000-000000000012'
                          and content = '{"expired": true}'::jsonb and content_purged_at is not null)
  then 'NOTICE RT23 PASS guestless booking slip reduced to the content-free stub after 30 days (S-a)' else 'NOTICE RT23 FAIL' end;
