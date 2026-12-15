-- 0009e: one matcher. Stored flag, create_reservation request_flagged, check_health_text and the message guard agree.
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a5'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
                                                ('10000000-0000-0000-0000-000000000002','Lima Group','lima');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','Lima Riyadh','lima-ruh');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a5','Host C'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a4','Host Lima');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','host');
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504'),
 ('50000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000002','Lima Guest','+966509999999');
insert into allergy_terms (org_id, pattern, language, is_active) values ('10000000-0000-0000-0000-000000000001', '\mkiwi', 'en', true);
-- 0009h: create_reservation books through create_staff_reservation, which needs an open service period.
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:59:59',100);
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create temp table corpus (n int, txt text, want boolean);
insert into corpus values
 (1, 'Severe nut allergy', true), (2, 'coconut milk in the sauce?', true), (3, 'Window seat please', false),
 (4, 'k.i.w.i allergy for my son', true), (5, 'diabetic, no sugar', true), (6, 'Birthday cake at 9', false),
 (7, 'عندي حساسية من الفول السوداني', true), (8, 'Anniversary, quiet table', false), (9, 'kiwi on the side', true),
 (10, 'pregnant, no raw fish', true);
grant select on corpus to authenticated, service_role;
create temp table made (n int, flagged_returned boolean, id uuid);
grant all on made to authenticated, service_role;
select pg_temp.chk('OM01 request_is_health equals tv_has_health_words_org on the corpus',
  (select count(*)::text from corpus where app.request_is_health('10000000-0000-0000-0000-000000000001', txt)
                                        is distinct from app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001', txt)), '0');
select pg_temp.chk('OM02 the corpus verdicts are as expected (fail closed)',
  (select coalesce(string_agg(n::text, ','), 'none') from corpus where app.request_is_health('10000000-0000-0000-0000-000000000001', txt) <> want), 'none');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ declare c record; v jsonb; begin
  for c in select * from corpus order by n loop
    v := public.create_reservation('20000000-0000-0000-0000-00000000000a', 2, now() + make_interval(days => 2, mins => c.n * 30),
           'om-key-' || lpad(c.n::text, 4, '0'), '50000000-0000-0000-0000-000000000001', null, null, null, 'phone', 'confirmed', c.txt);
    insert into made values (c.n, (v->>'request_flagged')::boolean, (v->>'reservation_id')::uuid);
  end loop; end $$;
select pg_temp.chk('OM03 check_health_text agrees with the corpus',
  (select coalesce(string_agg(n::text, ','), 'none') from corpus where public.check_health_text('20000000-0000-0000-0000-00000000000a', txt) <> want), 'none');
reset role;
select pg_temp.chk('OM04 stored guest_request_flagged = create_reservation request_flagged = corpus',
  (select coalesce(string_agg(m.n::text, ','), 'none') from made m join reservations r on r.id = m.id join corpus c on c.n = m.n
    where r.guest_request_flagged is distinct from m.flagged_returned or r.guest_request_flagged is distinct from c.want), 'none');
select pg_temp.chk('OM05 org-specific term (kiwi) applies only to its org',
  (app.request_is_health('10000000-0000-0000-0000-000000000001','kiwi please') and not app.request_is_health('10000000-0000-0000-0000-000000000002','kiwi please'))::text, 'true');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform public.check_health_text('20000000-0000-0000-0000-00000000000a', 'nut'); raise notice 'OM06 FAIL';
exception when sqlstate 'P0002' then raise notice 'OM06 PASS host of another restaurant gets not_found'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.check_health_text('20000000-0000-0000-0000-00000000000a', repeat('x', 2001)); raise notice 'OM07 FAIL';
exception when sqlstate '22023' then raise notice 'OM07 PASS over-long text refused'; end $$;
reset role;
select pg_temp.chk('OM08 anon cannot call check_health_text', has_function_privilege('anon','public.check_health_text(uuid,text,text)','execute')::text, 'false');
-- Backfill: a stored flag computed by the old rule is corrected by re-running the migration rule.
update reservations set guest_request = 'diabetic guest' where id = (select id from made where n = 3);
select pg_temp.chk('OM09 trigger flags with the union on edit (diabetic)',
  (select guest_request_flagged::text from reservations where id = (select id from made where n = 3)), 'true');
