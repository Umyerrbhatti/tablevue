-- ============================================================================
-- TableVue · QA gate · MVP items (Rami, red-first). Isolated PG15/16 + local_supabase_stub only.
-- Runs after tests/qa/0007_partial_arrivals_behaviour.sql has loaded its fixtures (Kilo: host a3; tables T1-T4;
-- service period cap 10 covers / 30 min). Every case prints "<ID> PASS|FAIL <desc>".
-- FAIL marked [DECISION] encodes a proposed acceptance criterion that Umair must confirm; see
-- docs/reports/qa/MVP-QA-gate.md. Adjust the qa.mvp_* adapters when the feature RPCs land.
-- ============================================================================
\set ON_ERROR_STOP 0
\pset tuples_only on
\pset format unaligned
create schema if not exists qa;
grant usage on schema qa to authenticated;
create or replace function qa.ok(p_id text, p_desc text, p_actual text, p_expected text) returns text language plpgsql as $$
begin if p_actual is not distinct from p_expected then return p_id||' PASS '||p_desc; end if;
  return p_id||' FAIL '||p_desc||': got '||coalesce(p_actual,'NULL')||', expected '||coalesce(p_expected,'NULL'); end $$;
-- runs p_sql as host a3; returns 'ok' or 'refused: <msg>'
create or replace function qa.try_as_host(p_sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
  execute 'set local role authenticated';
  begin execute p_sql; exception when others then reset role; return 'refused: '||left(sqlerrm,80); end;
  reset role; return 'ok';
end $$;
create or replace function qa.host_val(p_sql text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
  execute 'set local role authenticated';
  begin execute p_sql into v; exception when others then reset role; return 'ERROR '||left(sqlerrm,60); end;
  reset role; return v;
end $$;
grant execute on all functions in schema qa to authenticated;
reset role;
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-0000000000c1','20000000-0000-0000-0000-00000000000a','TC1',2),
 ('40000000-0000-0000-0000-0000000000c2','20000000-0000-0000-0000-00000000000a','TC2',2),
 ('40000000-0000-0000-0000-0000000000c3','20000000-0000-0000-0000-00000000000a','TM1',8) on conflict do nothing;  -- always free: move target

-- ---------- AV · create-reservation availability (staff path) ----------
select qa.ok('AV1','[DECISION] staff create respects covers_cap_per_30 (16 covers in a slot capped at 10 is refused, or needs a manager override)',
  (select case when count(*) filter (where x='ok') <= 2 then 'enforced' else 'not enforced ('||count(*) filter (where x='ok')||' of 4 accepted)' end
     from (select qa.try_as_host($$insert into reservations (restaurant_id,party_size,starts_at,status,source)
            values ('20000000-0000-0000-0000-00000000000a',4,date_trunc('hour',now())+interval '50 hours','confirmed','phone')$$) x
           from generate_series(1,4)) t), 'enforced');
select qa.ok('AV2','[DECISION] staff cannot create a booking in the past',
  left(qa.try_as_host($$insert into reservations (restaurant_id,party_size,starts_at,status,source)
       values ('20000000-0000-0000-0000-00000000000a',2,now()-interval '3 days','confirmed','phone')$$),7), 'refused');
select qa.ok('AV3','[DECISION] a party cannot be assigned to tables with fewer seats than the party',
  left(qa.try_as_host($$with r as (insert into reservations (restaurant_id,party_size,starts_at,status,source)
       values ('20000000-0000-0000-0000-00000000000a',6,now()+interval '60 hours','confirmed','phone') returning id)
       insert into reservation_tables (reservation_id,table_id,restaurant_id) select id,'40000000-0000-0000-0000-0000000000c1','20000000-0000-0000-0000-00000000000a' from r$$),7), 'refused');
select qa.ok('AV4','one table cannot hold two overlapping bookings (exclusion constraint)',
  left(qa.try_as_host($$with r as (insert into reservations (restaurant_id,party_size,starts_at,status,source)
       values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '70 hours','confirmed','phone'),('20000000-0000-0000-0000-00000000000a',2,now()+interval '70 hours','confirmed','phone') returning id)
       insert into reservation_tables (reservation_id,table_id,restaurant_id) select id,'40000000-0000-0000-0000-0000000000c2','20000000-0000-0000-0000-00000000000a' from r$$),7), 'refused');

-- ---------- MV / CB · floor select, move, combine ----------
create temp table qa_mv as select r.id, r.party_size from reservations r
  where r.restaurant_id='20000000-0000-0000-0000-00000000000a' and r.status='seated' order by r.id limit 1;
grant select on qa_mv to authenticated;
select qa.ok('MV1','a seated party cannot be moved onto a table that is busy in the same window',
  left(qa.try_as_host($$update reservation_tables set table_id = (select rt.table_id from reservation_tables rt
        where rt.is_active and rt.reservation_id <> (select id from qa_mv) and rt.during && tstzrange(now(), now()+interval '2 hours') limit 1)
        where reservation_id = (select id from qa_mv) and is_active$$),7), 'refused');
select qa.ok('MV2','[DECISION] a move goes through a server function (raw reservation_tables UPDATE by a host is refused; an overlap refusal does not count)',
  (select case when x like 'refused%' and x not like '%no_overlap%' then 'refused' else x end from (select
    qa.try_as_host($$update reservation_tables set table_id = '40000000-0000-0000-0000-0000000000c3'
        where reservation_id = (select id from qa_mv) and is_active$$) x) t), 'refused');
select qa.ok('MV3','[DECISION] a host cannot clear a seated party''s table session by raw UPDATE',
  left(qa.try_as_host($$update table_sessions set cleared_at = now() where reservation_id = (select id from qa_mv) and cleared_at is null$$),7), 'refused');
do $$ declare v uuid; j jsonb; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true); set local role authenticated;
  insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',6,now(),'confirmed','walk_in') returning id into v;
  perform public.record_arrival(v, 6, 'mvp-cb-arr-01');
  begin j := public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000c1','40000000-0000-0000-0000-0000000000c2']::uuid[], 'mvp-cb-seat-01');
        raise notice 'CB1 FAIL combine 2+2 seats for a party of 6 was accepted: %', j;
  exception when others then
    if sqlerrm ~ 'not_enough_seats' then raise notice 'CB1 PASS combining tables below the party size is refused (not_enough_seats)';
    else raise notice 'CB1 FAIL combine refused with an unexpected error: %', sqlerrm; end if; end;
end $$;

-- ---------- SR · dashboard search, masked phone ----------
select qa.ok('SR1','[DECISION] a host never receives a full guest phone number from the server (masked, e.g. last 4 digits)',
  qa.host_val($q$select case when exists (select 1 from guests where phone_e164 ~ '^\+[0-9]{8,15}$') then 'full number readable' else 'masked' end$q$), 'masked');
select qa.ok('SR2','host can find a visible guest by the last 4 digits of the phone (search works on masked data)',
  qa.host_val($q$select (count(*) > 0)::text from guests where right(phone_e164,4) = (select right(phone_e164,4) from guests where phone_e164 is not null limit 1)$q$), 'true');

-- ---------- CI · check-in: covered by tests/qa/0007_partial_arrivals_behaviour.sql and 0007_concurrency.sh ----------
reset role;
drop table if exists qa_mv;
drop schema qa cascade;
