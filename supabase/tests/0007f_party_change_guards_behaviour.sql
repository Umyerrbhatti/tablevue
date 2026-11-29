\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a2'),('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a2','Manager M'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','T8',6);
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',3,now()-interval '3 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',4,date_trunc('hour', now())+interval '5 days','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',2,date_trunc('hour', now())+interval '5 days'+interval '100 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',4,date_trunc('hour', now())+interval '6 days','confirmed');
update reservations set ends_at = starts_at + interval '3 hours' where id='60000000-0000-0000-0000-000000000004';
insert into reservation_tables (reservation_id,table_id) values
 ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000008'),
 ('60000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000008');
create temp table k (name text primary key, v text);
grant all on k to authenticated, service_role;

-- B8: correction after completion
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'F01 2 of 3 arrive, completed: ' || (record_arrival('60000000-0000-0000-0000-000000000001',2,'key-f01-0001')->>'arrived_count');
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000001';
select 'F02 correction after completion needs a manager: ' || (change_party_size('60000000-0000-0000-0000-000000000001',2,'desk','headcount_correction')->'reasons')::text;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2',false);
insert into k values ('c', grant_manager_approval('60000000-0000-0000-0000-000000000001',2)->>'code');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'F03 corrected with approval: ' || (change_party_size('60000000-0000-0000-0000-000000000001',2,'desk','headcount_correction','typed note',(select v from k where name='c'))->>'result');
reset role;
select 'F04 after correction: ' || status || ' ' || arrived_count || '/' || party_size || ' no_show_count=' || no_show_count || ' (expect completed 2/2 no_show_count=0)'
  from reservations where id='60000000-0000-0000-0000-000000000001';
select 'F05 free text not kept in the change log: ' || bool_and(note is null) from party_size_changes;

-- B6: duration follows the default only when the host did not set one
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform change_party_size('60000000-0000-0000-0000-000000000002',5,'phone','guests_added'); raise exception 'F06 FAIL';
exception when exclusion_violation then raise notice 'F06 PASS longer booking colliding with the next one on T8: %', sqlerrm; end $$;
select 'F07 custom 3-hour booking keeps its end time: ' || (change_party_size('60000000-0000-0000-0000-000000000004',5,'phone','guests_added')->>'result');
reset role;
select 'F08 durations: ' || string_agg(party_size || ' guests=' || extract(epoch from ends_at - starts_at)/60 || 'min', ', ' order by id)
  || ' (expect 4 guests=90 unchanged after F06, 5 guests=180 custom kept)'
  from reservations where id in ('60000000-0000-0000-0000-000000000002','60000000-0000-0000-0000-000000000004');
delete from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000003';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'F09 with the table free, 4 -> 5 stretches to the 5-guest default: ' || (x->>'result') || ' minutes=' || extract(epoch from (x->>'ends_at')::timestamptz - (select starts_at from reservations where id='60000000-0000-0000-0000-000000000002'))/60 || ' (expect changed 120)'
  from (select change_party_size('60000000-0000-0000-0000-000000000002',5,'phone','guests_added') x) q;
reset role;

-- M-5 allowlist: a role that is neither a client role nor trusted is still checked
create role zz_kds_test bypassrls;
grant select, update on public.reservations to zz_kds_test;
grant usage on schema app to zz_kds_test;
grant execute on function app.is_trusted_writer(), app.is_service() to zz_kds_test;
set role zz_kds_test;
do $$ begin update public.reservations set arrived_count = 1 where id='60000000-0000-0000-0000-000000000004'; raise exception 'F10 FAIL';
exception when insufficient_privilege then raise notice 'F10 PASS an unknown role cannot write arrived_count'; end $$;
do $$ begin update public.reservations set party_size = 9 where id='60000000-0000-0000-0000-000000000004'; raise exception 'F11 FAIL';
exception when insufficient_privilege then raise notice 'F11 PASS an unknown role cannot write party_size'; end $$;
reset role;
revoke all on public.reservations from zz_kds_test; revoke usage on schema app from zz_kds_test;
revoke execute on function app.is_trusted_writer(), app.is_service() from zz_kds_test;
drop role zz_kds_test;

-- L-4: children's health notes refused for now
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin perform add_health_note('60000000-0000-0000-0000-000000000004','Child 3','milk','severe',false,null,'in_person','v1'); raise exception 'F12 FAIL';
exception when invalid_parameter_value then raise notice 'F12 PASS child health note refused until guardian consent exists'; end $$;
reset role;

-- Catalogue: no reservations trigger depends on a column list that a BEFORE trigger can change
select 'F13 triggers on reservations with a column list on columns a BEFORE trigger changes (arrived_count, no_show_count): '
  || coalesce(string_agg(t.tgname, ','), 'none') || ' (expect none)'
  from pg_trigger t
 where t.tgrelid = 'public.reservations'::regclass and not t.tgisinternal and t.tgattr::text <> ''
   and exists (select 1 from unnest(t.tgattr::int2[]) a join pg_attribute at on at.attrelid = t.tgrelid and at.attnum = a
                where at.attname in ('arrived_count','no_show_count'));
