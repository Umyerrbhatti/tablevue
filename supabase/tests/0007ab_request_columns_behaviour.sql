\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ab: guest_request columns closed (P-2), staff-note health notice (D-a), get_allergy_terms.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Layla Haddad','+966500004321','20000000-0000-0000-0000-00000000000a');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '1 hour','confirmed','Severe nut allergy'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '2 hours','confirmed','Window seat please');
insert into reservation_staff_notes (reservation_id,restaurant_id,org_id,body) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Guest mentioned a sesame allergy on the phone'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Regular, likes the corner');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform guest_request from reservations; raise notice 'DP01 FAIL';
exception when insufficient_privilege then raise notice 'DP01 PASS host cannot select reservations.guest_request'; end $$;
do $$ begin perform guest_request_original from reservations; raise notice 'DP02 FAIL';
exception when insufficient_privilege then raise notice 'DP02 PASS host cannot select guest_request_original'; end $$;
do $$ begin perform 1 from reservations where guest_request ~* 'nut'; raise notice 'DP03 FAIL';
exception when insufficient_privilege then raise notice 'DP03 PASS host cannot filter on the request text (no oracle)'; end $$;
reset role;
select pg_temp.chk('DP04 exactly the two request columns are closed to authenticated',
  (select string_agg(attname, ',' order by attname) from pg_attribute
    where attrelid = 'public.reservations'::regclass and attnum > 0 and not attisdropped
      and not has_column_privilege('authenticated', 'public.reservations', attname, 'select')), 'guest_request,guest_request_original');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('DP05 host still reads other booking columns', (select count(*)::text from (select id, status, party_size, guest_request_flagged from reservations) x), '2');
update reservations set guest_request = 'Window seat, high chair please' where id = '60000000-0000-0000-0000-000000000002';
select pg_temp.chk('DP06 host edits the request; read back through details only',
  public.get_reservation_details('60000000-0000-0000-0000-000000000002')->'request'->>'text', 'Window seat, high chair please');
select pg_temp.chk('DP07 health staff note shown as the fixed notice, flagged',
  (select (d->>'staff_note') || '/' || (d->>'staff_note_flagged') from public.get_reservation_details('60000000-0000-0000-0000-000000000001') d),
  'Health information noted: see the per-seat allergy panel/true');
select pg_temp.chk('DP08 ordinary staff note shown as written',
  (select (d->>'staff_note') || '/' || (d->>'staff_note_flagged') from public.get_reservation_details('60000000-0000-0000-0000-000000000002') d),
  'Regular, likes the corner/false');
select pg_temp.chk('DP09 details never carry the health note text', (public.get_reservation_details('60000000-0000-0000-0000-000000000001')::text ~* 'sesame')::text, 'false');
select pg_temp.chk('DP10 get_allergy_terms returns the active list (same rows app.request_is_health uses)',
  (select (count(*) = (select count(*) from allergy_terms where is_active and org_id is null))::text
     from public.get_allergy_terms('20000000-0000-0000-0000-00000000000a')), 'true');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform public.get_allergy_terms('20000000-0000-0000-0000-00000000000a'); raise notice 'DP11 FAIL';
exception when sqlstate 'P0002' then raise notice 'DP11 PASS host of another restaurant gets not_found (terms)'; end $$;
reset role;
