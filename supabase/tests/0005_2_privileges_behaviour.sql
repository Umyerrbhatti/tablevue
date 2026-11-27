\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','K','k');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','A','a');
insert into staff_profiles (id,org_id,user_id,display_name) values ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host');
insert into staff_restaurant_access values ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into reservations (restaurant_id,party_size,starts_at) values ('20000000-0000-0000-0000-00000000000a',2,now());
-- Test-only wrapper: shows what is_service() returns for a caller inside SECURITY DEFINER code.
create function public.zz_probe_is_service() returns boolean language sql security definer set search_path = '' as $$ select app.is_service() $$;
grant execute on function public.zz_probe_is_service() to anon, authenticated, service_role;

select 'P01 superuser/migration context is_service: ' || public.zz_probe_is_service();
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ declare t text; begin
  foreach t in array array['reservations','guests','payments','invoices','audit_log','consents','table_session_events'] loop
    begin execute format('truncate public.%I cascade', t); raise exception 'P02 FAIL: % truncated', t;
    exception when insufficient_privilege then null; end;
  end loop; raise notice 'P02 PASS host cannot TRUNCATE reservations, guests, payments, invoices, audit_log, consents, session events'; end $$;
select 'P03 host is_service inside SECURITY DEFINER: ' || public.zz_probe_is_service() || ' (expect false)';
do $$ begin perform reserve_invoice('20000000-0000-0000-0000-00000000000a',null,'simplified',1,0.15); raise exception 'P04 FAIL';
exception when insufficient_privilege then raise notice 'P04 PASS host cannot call server-only RPCs'; end $$;
do $$ begin perform app.refresh_guest_rating(null); raise exception 'P05 FAIL';
exception when insufficient_privilege then raise notice 'P05 PASS internal mutators not callable by staff'; end $$;
select 'P06 host still works through RLS: reservations visible=' || count(*) from reservations;
reset role;
set role anon; select set_config('request.jwt.claim.sub','',false);
select 'P07 anon is_service inside SECURITY DEFINER: ' || public.zz_probe_is_service() || ' (expect false)';
reset role;
set role service_role;
select 'P08 service_role is_service: ' || public.zz_probe_is_service() || ' (expect true)';
reset role;
drop function public.zz_probe_is_service();
select 'P09 public functions anon can execute: ' || coalesce(string_agg(p.proname, ','), 'none')
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute');
select 'P10 public functions authenticated can execute: ' || string_agg(p.proname, ',' order by p.proname)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'execute');
select 'P11 tables where anon/authenticated hold TRUNCATE: ' || count(*) || ' (expect 0)'
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind in ('r','p')
   and (has_table_privilege('authenticated', c.oid, 'truncate') or has_table_privilege('anon', c.oid, 'truncate'));
create table public.zz_future_table (id int);
select 'P12 a table created later inherits no TRUNCATE for authenticated: ' || not has_table_privilege('authenticated','public.zz_future_table','truncate');
drop table public.zz_future_table;
