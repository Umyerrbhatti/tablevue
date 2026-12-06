\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007p / Tariq H-1: guests with health notes can be erased (unpurged, purged, printed on a slip).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Guest One','+966500000001','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Guest Two','+966500000002','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','Guest Three','+966500000003','20000000-0000-0000-0000-00000000000a');
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '1 hour','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',2,now()+interval '1 hour','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000003',2,now()+interval '1 hour','confirmed');
-- Guest Three also holds a guest-scoped allergy consent (the consent kind that DOES cascade on erasure).
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000003','health_data_allergy',true,'web');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.add_health_note(('60000000-0000-0000-0000-00000000000'||i)::uuid,'Seat 1','peanuts','severe',true,'pen in bag','in_person','v1')
  from generate_series(1,3) i \g /dev/null
select public.enqueue_notes_slip('60000000-0000-0000-0000-000000000003','p1') \g /dev/null
reset role;
select case when (select bool_and(c.guest_id is null and c.reservation_id = h.reservation_id)
                    from reservation_health_notes h join consents c on c.id = h.consent_id)
  then 'NOTICE HE01 PASS every note references a booking-scoped consent' else 'NOTICE HE01 FAIL' end;
-- Guest Two: note already purged.
alter table reservations disable trigger user;
update reservations set starts_at=now()-interval '40 days', ends_at=now()-interval '40 days'+interval '2 hours'
 where id='60000000-0000-0000-0000-000000000002';
alter table reservations enable trigger user;
set role service_role; select app.purge_health_notes() \g /dev/null
reset role;
-- H-1 guard: a note can never point at a guest-scoped consent.
do $$ begin
  update reservation_health_notes set consent_id = (select id from consents where guest_id='50000000-0000-0000-0000-000000000003' limit 1)
   where reservation_id='60000000-0000-0000-0000-000000000003';
  raise notice 'HE02 FAIL';
exception when check_violation or insufficient_privilege then raise notice 'HE02 PASS a note cannot be linked to a guest-scoped consent'; end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
do $$ begin perform public.erase_guest('50000000-0000-0000-0000-000000000001'); raise notice 'HE03 PASS erase a guest with an UNPURGED health note';
exception when others then raise notice 'HE03 FAIL %', sqlerrm; end $$;
do $$ begin perform public.erase_guest('50000000-0000-0000-0000-000000000002'); raise notice 'HE04 PASS erase a guest with a PURGED health note';
exception when others then raise notice 'HE04 FAIL %', sqlerrm; end $$;
do $$ begin perform public.erase_guest('50000000-0000-0000-0000-000000000003'); raise notice 'HE05 PASS erase a guest with a note, a printed slip and a guest-scoped consent';
exception when others then raise notice 'HE05 FAIL %', sqlerrm; end $$;
reset role;
select case when (select count(*) from guests) = 0 then 'NOTICE HE06 PASS all three guests erased' else 'NOTICE HE06 FAIL' end;
select case when (select count(*) from reservation_health_notes where purged_at is null or allergen_code is not null or note is not null) = 0
  then 'NOTICE HE07 PASS no health text left on the erased guests'' bookings' else 'NOTICE HE07 FAIL' end;
select case when (select count(*) from notes_slip_records) = 0 then 'NOTICE HE08 PASS slip records erased with the guest' else 'NOTICE HE08 FAIL' end;
select case when (select count(*) from audit_log where changes::text ~* 'peanut|pen in bag|Guest (One|Two|Three)') = 0
  then 'NOTICE HE09 PASS no health text or names in the audit log' else 'NOTICE HE09 FAIL' end;
-- Owner deleting a booking that still has a note does not fail either.
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000a',2,now()+interval '1 hour','confirmed');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000009','Seat 1','milk','mild',false,null,'in_person','v1') \g /dev/null
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
do $$ begin delete from reservations where id='60000000-0000-0000-0000-000000000009'; raise notice 'HE10 PASS owner can delete a booking with a health note';
exception when others then raise notice 'HE10 FAIL %', sqlerrm; end $$;
reset role;
