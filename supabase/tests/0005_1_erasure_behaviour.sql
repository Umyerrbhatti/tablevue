\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','K','k');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','A','a');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host','member');
insert into staff_restaurant_access values ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Leilani Makoa','+966558809908');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,guest_request,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()-interval '1 day','Severe nut allergy','completed');
update reservations set guest_request='Severe nut allergy, no sesame' where id='60000000-0000-0000-0000-000000000001';
insert into reservation_staff_notes (reservation_id,body) values ('60000000-0000-0000-0000-000000000001','Leilani carries an EpiPen');
-- 0008b (draft): profile allergy data needs the "remember for future visits" consent
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000001','health_data_allergy_profile',true,'in_person');
insert into guest_allergens (guest_id,allergen_code,severity,epipen_carried,notes) values ('50000000-0000-0000-0000-000000000001','tree_nuts','anaphylaxis',true,'EpiPen in handbag');
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000001','health_data_allergy',true,'phone');
insert into reviews (reservation_id,rating,comment,source) values ('60000000-0000-0000-0000-000000000001',2,'Leilani: sauce had nuts','host');
update reviews set comment='Leilani: sauce had nuts!!' ;
insert into table_session_events (restaurant_id,reservation_id,event) values ('20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','seated');
select 'E01 audit rows mentioning guest name or health text before erasure (0007e: health text is never copied, so only the name row remains): ' || count(*) from audit_log where changes::text ~* 'leilani|nut|epipen';
-- append-only still holds for direct writes
do $$ begin update table_session_events set event='paid'; raise exception 'E02 FAIL';
exception when insufficient_privilege then raise notice 'E02 PASS direct UPDATE on session events still blocked'; end $$;
do $$ begin delete from consents; raise exception 'E03 FAIL';
exception when insufficient_privilege then raise notice 'E03 PASS direct DELETE on consents still blocked'; end $$;
do $$ begin update audit_log set changes='{"redacted": true}'; raise exception 'E04 FAIL';
exception when insufficient_privilege then raise notice 'E04 PASS audit redaction impossible outside erase_guest()'; end $$;
-- host cannot erase
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform erase_guest('50000000-0000-0000-0000-000000000001'); raise exception 'E05 FAIL';
exception when insufficient_privilege then raise notice 'E05 PASS host cannot erase a guest'; end $$;
reset role;
-- owner erases
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select 'E06 erase_guest result: ' || erase_guest('50000000-0000-0000-0000-000000000001','PDPL request #1')::text;
reset role;
select 'E07 guest gone: ' || (not exists(select 1 from guests)) || ', allergens gone: ' || (not exists(select 1 from guest_allergens)) || ', consents gone: ' || (not exists(select 1 from consents));
select 'E08 reservation kept, guest_id null, request text removed: ' || (guest_id is null and guest_request is null and guest_request_original is null) from reservations;
select 'E09 staff notes removed: ' || (not exists(select 1 from reservation_staff_notes)) || ', review kept without comment: ' || (select comment is null and rating = 2 from reviews);
select 'E10 audit rows still mentioning guest text: ' || count(*) || ' (expect 0)' from audit_log where changes::text ~* 'leilani|nut|epipen|sesame';
select 'E11 erasure itself is logged: ' || exists(select 1 from audit_log where table_name='guests' and changes = '{"erased": true}' and reason='PDPL request #1');
-- reservation delete now works with session events (SET NULL through append-only)
delete from reservation_tags; delete from reviews; delete from reservations;
select 'E12 reservation deleted, session event kept with reservation_id null: ' || (select reservation_id is null from table_session_events);
