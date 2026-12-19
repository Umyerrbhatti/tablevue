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
do $$ begin if to_regclass('public.table_joins') is not null then
  execute $j$insert into public.table_joins (restaurant_id,table_a,table_b) values ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-0000000000c1','40000000-0000-0000-0000-0000000000c2') on conflict do nothing$j$; end if; end $$;
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values ('71000000-0000-0000-0000-0000000000cb','20000000-0000-0000-0000-00000000000a',6,now(),'confirmed','walk_in') on conflict do nothing;
do $$ declare v uuid := '71000000-0000-0000-0000-0000000000cb'; j jsonb; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true); set local role authenticated;
  perform public.record_arrival(v, 6, 'mvp-cb-arr-01');
  begin j := public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000c1','40000000-0000-0000-0000-0000000000c2']::uuid[], 'mvp-cb-seat-01');
        raise notice 'CB1 FAIL combine 2+2 seats for a party of 6 was accepted: %', j;
  exception when others then
    if sqlerrm ~ 'not_enough_seats' then raise notice 'CB1 PASS combining tables below the party size is refused (not_enough_seats)';
    else raise notice 'CB1 FAIL combine refused with an unexpected error: %', sqlerrm; end if; end;
end $$;


-- ---------- MR · table-move rules through the move RPC (lead 7 Dec; 0007t move_reservation_tables) ----------
-- Adapter: qa.mvp_move(res, tables, key, reason) → result text or 'refused: <error>'. Edit here if the RPC changes.
create or replace function qa.mvp_move(p_res uuid, p_tables uuid[], p_key text, p_reason text default 'guest_request') returns text language plpgsql as $$
declare j jsonb; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
  execute 'set local role authenticated';
  begin j := public.move_reservation_tables(p_res, p_tables, p_key, p_reason);
  exception when undefined_function then reset role; return 'refused: move RPC missing';
            when others then reset role; return 'refused: '||left(sqlerrm,60); end;
  reset role; return coalesce(j->>'result','?');
end $$;
grant execute on all functions in schema qa to authenticated;
reset role;
-- fixture tables (Kilo): MA start, MB 2-seat, MC occupied, MD blocked, ME+MF not joined, MG+MH joined, MI booked soon
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-0000000000d1','20000000-0000-0000-0000-00000000000a','MA',4),
 ('40000000-0000-0000-0000-0000000000d2','20000000-0000-0000-0000-00000000000a','MB',2),
 ('40000000-0000-0000-0000-0000000000d3','20000000-0000-0000-0000-00000000000a','MC',4),
 ('40000000-0000-0000-0000-0000000000d4','20000000-0000-0000-0000-00000000000a','MD',4),
 ('40000000-0000-0000-0000-0000000000d5','20000000-0000-0000-0000-00000000000a','ME',2),
 ('40000000-0000-0000-0000-0000000000d6','20000000-0000-0000-0000-00000000000a','MF',2),
 ('40000000-0000-0000-0000-0000000000d7','20000000-0000-0000-0000-00000000000a','MG',2),
 ('40000000-0000-0000-0000-0000000000d8','20000000-0000-0000-0000-00000000000a','MH',2),
 ('40000000-0000-0000-0000-0000000000d9','20000000-0000-0000-0000-00000000000a','MI',4),
 ('40000000-0000-0000-0000-0000000000db','20000000-0000-0000-0000-00000000000b','CX',6) on conflict do nothing;  -- Cielo (other restaurant)
do $$ begin
  if exists (select 1 from information_schema.columns where table_name='tables' and column_name='config_status') then
    execute $q$update tables set config_status='blocked' where id='40000000-0000-0000-0000-0000000000d4'$q$; end if;
  if to_regclass('public.table_joins') is not null then
    execute $q$insert into table_joins (restaurant_id,table_a,table_b) values ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-0000000000d7','40000000-0000-0000-0000-0000000000d8') on conflict do nothing$q$; end if;
end $$;
create temp table qa_mr(k text primary key, id uuid); grant all on qa_mr to authenticated;
-- P: seated party of 3 at MA; Q: seated party at MC; N: confirmed, not seated; B: booking on MI starting in 40 min
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
 ('71000000-0000-0000-0000-0000000000a1','20000000-0000-0000-0000-00000000000a',3,now(),'confirmed','walk_in'),
 ('71000000-0000-0000-0000-0000000000a2','20000000-0000-0000-0000-00000000000a',2,now(),'confirmed','walk_in'),
 ('71000000-0000-0000-0000-0000000000a3','20000000-0000-0000-0000-00000000000a',2,now()+interval '3 hours','confirmed','phone') on conflict do nothing;
do $$ declare v uuid; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true); set local role authenticated;
  v := '71000000-0000-0000-0000-0000000000a1';
  insert into qa_mr values ('P',v); perform public.record_arrival(v,3,'mr-p-arr'); perform public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000d1']::uuid[], 'mr-p-seat');
  v := '71000000-0000-0000-0000-0000000000a2';
  insert into qa_mr values ('Q',v); perform public.record_arrival(v,2,'mr-q-arr'); perform public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000d3']::uuid[], 'mr-q-seat');
  v := '71000000-0000-0000-0000-0000000000a3';
  insert into qa_mr values ('N',v);
exception when others then raise notice 'MR-fix FAIL fixture: %', sqlerrm; end $$;
reset role;
do $$ declare v uuid; begin
  insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '40 minutes','confirmed','phone') returning id into v;
  insert into reservation_tables (reservation_id,table_id,restaurant_id) values (v,'40000000-0000-0000-0000-0000000000d9','20000000-0000-0000-0000-00000000000a');
exception when others then raise notice 'MR-fix FAIL upcoming booking on MI: %', sqlerrm; end $$;
select qa.ok('MR1','move onto an occupied table → table_occupied', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d3']::uuid[], 'mr-key-0001'), 'refused: table_occupied');
select qa.ok('MR2','move onto a blocked table → table_blocked', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d4']::uuid[], 'mr-key-0002'), 'refused: table_blocked');
select qa.ok('MR3','move onto two tables that are not joined → tables_not_joined', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d5','40000000-0000-0000-0000-0000000000d6']::uuid[], 'mr-key-0003'), 'refused: tables_not_joined');
select qa.ok('MR4','move a party of 3 onto a 2-seat table → not_enough_seats', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d2']::uuid[], 'mr-key-0004'), 'refused: not_enough_seats');
select qa.ok('MR5','move onto a table booked within the party''s stay → table_conflict', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d9']::uuid[], 'mr-key-0005'), 'refused: table_conflict');
select qa.ok('MR6','move a party that is not seated → not_seated', qa.mvp_move((select id from qa_mr where k='N'), array['40000000-0000-0000-0000-0000000000d7']::uuid[], 'mr-key-0006'), 'refused: not_seated');
select qa.ok('MR7','move with an unknown reason code → invalid_reason_code', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d7','40000000-0000-0000-0000-0000000000d8']::uuid[], 'mr-key-0007', 'because'), 'refused: invalid_reason_code');
select qa.ok('MR8a','refusals change nothing: party still at MA only',
  (select string_agg(t.label,'+' order by t.label) from table_sessions s join tables t on t.id=s.table_id where s.reservation_id=(select id from qa_mr where k='P') and s.cleared_at is null), 'MA');
select qa.ok('MR8b','valid move onto joined MG+MH → moved', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d7','40000000-0000-0000-0000-0000000000d8']::uuid[], 'mr-key-0008'), 'moved');
create or replace function qa.sv(p_sql text) returns text language plpgsql as $$
declare v text; begin execute p_sql into v; return v; exception when others then return 'ERROR '||left(sqlerrm,60); end $$;
select qa.ok('MR8c','after the move: open sessions MG+MH, MA closed and marked dirty, events written',
  qa.sv($q$select (select string_agg(t.label,'+' order by t.label) from table_sessions s join tables t on t.id=s.table_id where s.reservation_id=(select id from qa_mr where k='P') and s.cleared_at is null)
     ||' MA='||coalesce((select service_state from tables where id='40000000-0000-0000-0000-0000000000d1'),'?')
     ||' events='||(select count(*) from table_session_events where reservation_id=(select id from qa_mr where k='P') and event='moved')$q$), 'MG+MH MA=dirty events=3');
select qa.ok('MR9a','replay with the same key and tables returns the same result (replay, as the UI expects), no extra events',
  qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d7','40000000-0000-0000-0000-0000000000d8']::uuid[], 'mr-key-0008')
  ||' events='||qa.sv($q$select count(*)::text from table_session_events where reservation_id=(select id from qa_mr where k='P') and event='moved'$q$), 'replay events=3');
select qa.ok('MR9b','same key, different tables → idempotency_conflict', qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000d1']::uuid[], 'mr-key-0008'), 'refused: idempotency_conflict');
select qa.ok('MR10','move onto another restaurant''s table → refused (not found)',
  (select case when x like 'refused: table not found%' then 'refused' else x end from (select qa.mvp_move((select id from qa_mr where k='P'), array['40000000-0000-0000-0000-0000000000db']::uuid[], 'mr-key-0010') x) t), 'refused');


-- ---------- CS · create_staff_reservation (0007w/x/z): cover cap, manager override, back-dating, keys ----------
-- Adapter: qa.mvp_create(user, starts, party, key, override, tables) → result / 'refused: <msg>'.
create or replace function qa.mvp_create(p_user text, p_start timestamptz, p_party int, p_key text, p_override text default null, p_tables uuid[] default null)
returns text language plpgsql as $$
declare j jsonb; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000'||p_user, true);
  execute 'set local role authenticated';
  begin j := public.create_staff_reservation(p_restaurant_id => '20000000-0000-0000-0000-00000000000a', p_starts_at => p_start,
              p_party_size => p_party, p_idempotency_key => p_key, p_override_reason => p_override, p_table_ids => p_tables);
  exception when undefined_function then reset role; return 'refused: create RPC missing';
            when others then reset role; return 'refused: '||left(sqlerrm,60); end;
  reset role; return coalesce(j->>'result','?')||coalesce(':'||(j->>'override'),'');
end $$;
grant execute on all functions in schema qa to authenticated;
reset role;
create temp table qa_cs as select date_trunc('day', now()) + interval '9 days 13 hours' as t0;
grant select on qa_cs to authenticated;
select qa.ok('CS1','host books 8 covers in an empty slot (cap 10)', qa.mvp_create('a3', (select t0 from qa_cs), 8, 'cs-key-0001'), 'created');
select qa.ok('CS2','host cannot exceed the cover cap (8+4 > 10) → manager override needed',
  (select case when x like 'refused: over_cover_cap%' then 'refused: over_cover_cap' else x end from (select qa.mvp_create('a3', (select t0 from qa_cs), 4, 'cs-key-0002') x) t), 'refused: over_cover_cap');
select qa.ok('CS3','manager over the cap without a reason → refused',
  (select case when x ~ 'needs a reason' then 'refused: reason needed' else x end from (select qa.mvp_create('a6', (select t0 from qa_cs), 4, 'cs-key-0003') x) t), 'refused: reason needed');
select qa.ok('CS4','manager over the cap with an invalid reason → invalid_reason_code', qa.mvp_create('a6', (select t0 from qa_cs), 4, 'cs-key-0004', 'because'), 'refused: invalid_reason_code');
select qa.ok('CS5','manager over the cap with a valid reason → created as override', qa.mvp_create('a6', (select t0 from qa_cs), 4, 'cs-key-0005', 'vip_guest'), 'created:over_cover_cap');
select qa.ok('CS6','the override is recorded: kind, reason, manager, covers booked / cap',
  qa.sv($q$select kind||'/'||reason_code||'/'||(approved_by='00000000-0000-0000-0000-0000000000a6')||'/'||covers_booked||'/'||covers_cap from reservation_overrides o
     join reservations r on r.id=o.reservation_id where r.starts_at=(select t0 from qa_cs) and o.reason_code='vip_guest' limit 1$q$), 'over_cover_cap/vip_guest/true/8/10');
select qa.ok('CS7','back-dated 1 hour (late walk-in) → allowed', qa.mvp_create('a3', now() - interval '1 hour', 2, 'cs-key-0007'), 'created');
select qa.ok('CS8','back-dated 3 hours → backdate_limit',
  (select case when x like 'refused: backdate_limit%' then 'refused: backdate_limit' else x end from (select qa.mvp_create('a3', now() - interval '3 hours', 2, 'cs-key-0008') x) t), 'refused: backdate_limit');
select qa.ok('CS9','a manager override does not lift the back-dating limit',
  (select case when x like 'refused: backdate_limit%' then 'refused: backdate_limit' else x end from (select qa.mvp_create('a6', now() - interval '3 hours', 2, 'cs-key-0009', 'service_recovery') x) t), 'refused: backdate_limit');
select qa.ok('CS10','short idempotency key → invalid_idempotency_key, nothing created (0007x)',
  qa.mvp_create('a3', (select t0 from qa_cs) + interval '2 hours', 2, 'abc')||' n='||qa.sv($q$select count(*)::text from reservations where starts_at=(select t0 from qa_cs) + interval '2 hours'$q$), 'refused: invalid_idempotency_key n=0');
select qa.ok('CS11','replay with the same key returns replay',
  qa.mvp_create('a3', (select t0 from qa_cs), 8, 'cs-key-0001'), 'replay');
select qa.ok('CS12','same key, different payload → idempotency_conflict', qa.mvp_create('a3', (select t0 from qa_cs), 2, 'cs-key-0001'), 'refused: idempotency_conflict');
select qa.ok('CS13','party of 6 on a 2-seat table → not_enough_seats, nothing created',
  qa.mvp_create('a3', (select t0 from qa_cs) + interval '4 hours', 6, 'cs-key-0013', null, array['40000000-0000-0000-0000-0000000000c1']::uuid[])
  ||' n='||qa.sv($q$select count(*)::text from reservations where starts_at=(select t0 from qa_cs) + interval '4 hours'$q$), 'refused: not_enough_seats n=0');
select qa.ok('CS14','host raw INSERT into reservations is closed (create goes through the RPC, 0007z)',
  left(qa.try_as_host($$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '9 days','confirmed','phone')$$),7), 'refused');

-- ---------- SR · dashboard search, masked phone ----------
select qa.ok('SR1','[DECISION] a host never receives a full guest phone number from the server (masked, e.g. last 4 digits)',
  (select case when x like 'ERROR permission denied%' then 'masked' else x end from (select qa.host_val($q$select case when exists (select 1 from guests where phone_e164 ~ '^\+[0-9]{8,15}$') then 'full number readable' else 'masked' end$q$) x) t), 'masked');
select qa.ok('SR2','host can find a visible guest by the last 4 digits of the phone (search works on masked data)',
  (select case when exists (select 1 from information_schema.columns where table_name='guests' and column_name='phone_last4')
   then qa.host_val($q$select (count(*) > 0)::text from guests where phone_last4 is not null$q$)
   else qa.host_val($q$select (count(*) > 0)::text from guests where right(phone_e164,4) = (select right(phone_e164,4) from guests where phone_e164 is not null limit 1)$q$) end), 'true');


-- ---------- SR3+ · server search, reveal, details, flagged-request purge (0007u / 0007v) ----------
-- Adapters run as a given user; any missing function → 'missing'. Uses fixture guests/phones from the 0007 suite.
create or replace function qa.as_user_val(p_user text, p_sql text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000'||p_user, true);
  execute 'set local role authenticated';
  begin execute p_sql into v;
  exception when undefined_function then reset role; return 'missing';
            when others then reset role; return 'refused: '||left(sqlerrm,70); end;
  reset role; return v;
end $$;
grant execute on all functions in schema qa to authenticated;
reset role;
-- fixture: a Kilo guest with a known phone, a booking today with a flagged request; an unflagged booking; old bookings for the purge
do $$ declare g uuid := '50000000-0000-0000-0000-0000000000e1'; begin
  insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values (g,'10000000-0000-0000-0000-000000000001','Searchy Target','+966559876543','20000000-0000-0000-0000-00000000000a') on conflict do nothing;
  insert into guest_restaurant_links (guest_id,restaurant_id,org_id) values (g,'20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001') on conflict do nothing;
  insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,source,guest_request) values
   ('70000000-0000-0000-0000-0000000000e1','20000000-0000-0000-0000-00000000000a',g,2,now()+interval '3 hours','confirmed','phone','Severe sesame allergy, carries EpiPen'),
   ('70000000-0000-0000-0000-0000000000e2','20000000-0000-0000-0000-00000000000a',g,2,now()+interval '4 hours','confirmed','phone','Birthday cake surprise'),
   ('70000000-0000-0000-0000-0000000000e3','20000000-0000-0000-0000-00000000000a',g,2,now()-interval '32 days','confirmed','phone','Coeliac, no gluten please'),
   ('70000000-0000-0000-0000-0000000000e4','20000000-0000-0000-0000-00000000000a',g,2,now()-interval '28 days','confirmed','phone','Nut allergy at table'),
   ('70000000-0000-0000-0000-0000000000e5','20000000-0000-0000-0000-00000000000a',g,2,now()-interval '32 days','confirmed','phone','Window seat please')
  on conflict do nothing;
exception when others then raise notice 'SR-fix FAIL fixture: %', sqlerrm; end $$;
select qa.ok('SR3','search_reservations by last 4 digits finds the booking; every phone it returns is masked',
  qa.as_user_val('a3', $q$select count(*) filter (where reservation_id in ('70000000-0000-0000-0000-0000000000e1','70000000-0000-0000-0000-0000000000e2'))||'/'||count(*) filter (where phone_masked ~ '[0-9]{5,}' or phone_masked ~ '\+966')
     from public.search_reservations('20000000-0000-0000-0000-00000000000a','6543', current_date - 1, current_date + 2)$q$), '2/0');
select qa.ok('SR4','search by leading/middle digits does not match (no enumeration of masked digits)',
  qa.as_user_val('a3', $q$select count(*)::text from public.search_reservations('20000000-0000-0000-0000-00000000000a','9876', current_date - 1, current_date + 2) where matched_on ~* 'phone'$q$), '0');
select qa.ok('SR5','a 2-digit phone query matches nothing (≥3 digits, lead 7 Dec)',
  (select case when x like 'refused%' or x = '0' then 'nothing' else x end from (select qa.as_user_val('a3', $q$select count(*)::text from public.search_reservations('20000000-0000-0000-0000-00000000000a','43', current_date - 1, current_date + 2) where matched_on ~* 'phone'$q$) x) t), 'nothing');
select qa.ok('SR6','search never matches on request text (unflagged request not searchable)',
  qa.as_user_val('a3', $q$select count(*)::text from public.search_reservations('20000000-0000-0000-0000-00000000000a','cake surprise', current_date - 1, current_date + 2)$q$), '0');
select qa.ok('SR7a','host cannot reveal the full phone (raised refusal, or a result with no number)',
  (select case when x like 'refused%' or (x ~ '"result"' and x !~ '[0-9]{6,}' and x !~* '"phone"\s*:\s*"\+') then 'refused' else x end
     from (select qa.as_user_val('a3', $q$select public.reveal_guest_phone('70000000-0000-0000-0000-0000000000e1')::text$q$) x) t), 'refused');
select qa.ok('SR7b','manager reveal returns the full number',
  (select case when x like '%+966559876543%' or x like '%966559876543%' then 'full' else x end from (select qa.as_user_val('a6', $q$select public.reveal_guest_phone('70000000-0000-0000-0000-0000000000e1')::text$q$) x) t), 'full');
select qa.ok('SR7c','every reveal and refusal is audited, without the number',
  (select case when to_regclass('public.audit_log') is null then 'no audit_log' else (select count(*)||'/'||count(*) filter (where changes::text ~ '9876543') from audit_log where row_key='70000000-0000-0000-0000-0000000000e1' and table_name ~* 'phone|reveal') end), '2/0');
select qa.ok('DT1','reservation details for a host carry no full phone',
  (select case when x ~ '9876543' then 'full phone present' when x like 'refused%' or x='missing' then x else 'masked' end from (select qa.as_user_val('a3', $q$select public.get_reservation_details('70000000-0000-0000-0000-0000000000e1')::text$q$) x) t), 'masked');
select qa.ok('DT2','reservation details never return flagged request text',
  (select case when x ~* 'sesame|epipen' then 'allergy text present' when x like 'refused%' or x='missing' then x else 'stub only' end from (select qa.as_user_val('a3', $q$select public.get_reservation_details('70000000-0000-0000-0000-0000000000e1')::text$q$) x) t), 'stub only');
select qa.ok('DT3','reservation details still show an unflagged request',
  (select case when x ~ 'Birthday cake' then 'shown' else left(x,40) end from (select qa.as_user_val('a3', $q$select public.get_reservation_details('70000000-0000-0000-0000-0000000000e2')::text$q$) x) t), 'shown');
-- flagged-request purge: >30 days after the booking ends → stub; ≤30 days kept; unflagged kept
do $$ begin
  if to_regprocedure('app.purge_flagged_requests()') is null then raise notice 'PG0 FAIL purge function missing'; return; end if;
  perform app.purge_flagged_requests();
exception when others then raise notice 'PG0 FAIL purge raised: %', sqlerrm; end $$;
select qa.ok('PG1','flagged request ended >30 days ago is replaced by the stub',
  (select guest_request from reservations where id='70000000-0000-0000-0000-0000000000e3'), 'request removed: health retention');
select qa.ok('PG2','flagged request ended <30 days ago is kept',
  (select guest_request from reservations where id='70000000-0000-0000-0000-0000000000e4'), 'Nut allergy at table');
select qa.ok('PG3','unflagged request ended >30 days ago is kept',
  (select guest_request from reservations where id='70000000-0000-0000-0000-0000000000e5'), 'Window seat please');


-- ---------- DP / DA · request columns closed (P-2) and staff-note notice + allergy terms (D-a/D-b), 0007ab ----------
select qa.ok('DP1','host cannot read guest_request directly',
  (select case when x like 'ERROR permission denied%' then 'denied' else x end from (select qa.host_val($q$select count(guest_request)::text from reservations$q$) x) t), 'denied');
select qa.ok('DP2','host cannot filter on guest_request (no search by request text)',
  (select case when x like 'ERROR permission denied%' then 'denied' else x end from (select qa.host_val($q$select count(*)::text from reservations where guest_request ilike '%sesame%'$q$) x) t), 'denied');
select qa.ok('DP3','host cannot read guest_request_original',
  (select case when x like 'ERROR permission denied%' then 'denied' else x end from (select qa.host_val($q$select count(guest_request_original)::text from reservations$q$) x) t), 'denied');
select qa.ok('DP4','host still reads the other booking columns (id, status, party, start)',
  (select case when x ~ '^[0-9]+$' then 'ok' else x end from (select qa.host_val($q$select count(*)::text from reservations where status is not null and party_size > 0 and starts_at is not null$q$) x) t), 'ok');
select qa.ok('DP5','host can still edit guest_request (column UPDATE kept)',
  left(qa.try_as_host($$update reservations set guest_request = 'Window table please' where id = '70000000-0000-0000-0000-0000000000e2'$$),2), 'ok');
reset role;
insert into reservation_staff_notes (reservation_id, restaurant_id, org_id, body)
  select '70000000-0000-0000-0000-0000000000e2','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Guest has severe peanut allergy, kitchen informed'
  where to_regclass('public.reservation_staff_notes') is not null
on conflict do nothing;
select qa.ok('DA1','staff note with allergy text: details flag it and never return the text',
  (select case when x ~* 'peanut' then 'note text present' when x like 'refused%' or x='missing' then x
               when x ~ '"staff_note_flagged"\s*:\s*true' then 'flagged, no text' else 'not flagged' end
     from (select qa.as_user_val('a3', $q$select public.get_reservation_details('70000000-0000-0000-0000-0000000000e2')::text$q$) x) t), 'flagged, no text');
select qa.ok('DA2','get_allergy_terms returns the active patterns to a host (single word list for the iPad)',
  (select case when x ~ '^[0-9]+$' and x::int > 0 then 'ok' else x end from (select qa.as_user_val('a3', $q$select count(*)::text from public.get_allergy_terms('20000000-0000-0000-0000-00000000000a')$q$) x) t), 'ok');
select qa.ok('DA3','get_allergy_terms is refused for another org''s restaurant',
  (select case when x like 'refused%' or x = '0' then 'refused' else x end from (select qa.as_user_val('a3', $q$select count(*)::text from public.get_allergy_terms('20000000-0000-0000-0000-0000000000b0')$q$) x) t), 'refused');

-- ---------- TG · G4c tag rule (lead ruling 10 Dec: refuse health-like tags at creation, server check mirrored in the client) ----------
reset role;
select qa.ok('TG1','host cannot create a tag named "Peanut allergy"',
  left(qa.try_as_host($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','Peanut allergy')$$),7), 'refused');
select qa.ok('TG2','host cannot create a tag named "Gluten-free"',
  left(qa.try_as_host($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','Gluten-free')$$),7), 'refused');
select qa.ok('TG3','host cannot create an Arabic health tag ("حساسية مكسرات")',
  left(qa.try_as_host($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','حساسية مكسرات')$$),7), 'refused');
select qa.ok('TG4','control: host can create an ordinary tag "Window seat QA"',
  qa.try_as_host($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','Window seat QA')$$), 'ok');
create or replace function qa.host_err(p_sql text) returns text language plpgsql as $$
declare m text; d text; h text; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
  execute 'set local role authenticated';
  begin execute p_sql; exception when others then get stacked diagnostics m = message_text, d = pg_exception_detail, h = pg_exception_hint;
    reset role; return 'refused: '||coalesce(m,'')||' | '||coalesce(d,'')||' | '||coalesce(h,''); end;
  reset role; return 'ok';
end $$;
grant execute on function qa.host_err(text) to authenticated;
select qa.ok('TG5','[lead 10 Dec: religion is PDPL special category] host cannot create "Halal only"; error points to the allergy & dietary panel',
  (select case when x='ok' then 'accepted' when x ~* 'dietary' and x ~* 'allerg' then 'refused+panel' else 'refused, message lacks panel: '||x end
     from (select qa.host_err($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','Halal only')$$) x) t), 'refused+panel');
select qa.ok('TG5b','[lead 10 Dec] host cannot create "Kosher only" (religious diet, tag scope)',
  left(qa.host_err($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','Kosher only')$$),7), 'refused');
select qa.ok('TG5c','[lead 10 Dec] host cannot create "حلال فقط" (religious diet, tag scope)',
  left(qa.host_err($$insert into public.tags (org_id,name) values ('10000000-0000-0000-0000-000000000001','حلال فقط')$$),7), 'refused');
select qa.ok('TG7','[lead 06:40, tag scope only] a request "halal only please" is NOT health-flagged',
  qa.sv($$select app.request_is_health('10000000-0000-0000-0000-000000000001','halal only please')::text$$), 'false');
select qa.ok('TG7b','[lead 06:40] Arabic/kosher/zabiha requests are NOT health-flagged',
  qa.sv($$select bool_or(app.request_is_health('10000000-0000-0000-0000-000000000001',t))::text from unnest(array['حلال فقط من فضلك','Kosher meal if possible','zabiha meat only']) t$$), 'false');
select qa.ok('TG7c','[F-2 control] "halal, nut allergy" is still flagged',
  qa.sv($$select app.request_is_health('10000000-0000-0000-0000-000000000001','halal, nut allergy')::text$$), 'true');
select qa.ok('TG7d','[glue] tag-scope word glued to a health word is still flagged (halalpeanut, kosherpeanut, halalnuts, halal_peanut, peanuthalal)',
  qa.sv($$select coalesce(string_agg(t, ',') filter (where not app.request_is_health('10000000-0000-0000-0000-000000000001',t)),'all flagged')
          from unnest(array['halalpeanut','kosherpeanut','halalnuts','halal_peanut','peanuthalal']) t$$), 'all flagged');
select qa.ok('TG7e','[glue, Arabic] "حلالفول سوداني" is still flagged',
  qa.sv($$select app.request_is_health('10000000-0000-0000-0000-000000000001','حلالفول سوداني')::text$$), 'true');
select qa.ok('TG7f','[over-strip] glue with a real health remainder is flagged: jainuts, nuthalalnut, halalmilk, jaineggs',
  qa.sv($$select coalesce(string_agg(t, ',') filter (where not app.request_is_health('10000000-0000-0000-0000-000000000001',t)),'all flagged')
          from unnest(array['jainuts','nuthalalnut','halalmilk','jaineggs']) t$$), 'all flagged');
select qa.ok('TG7g','[no false positive] Zabiha meat, zabihah lamb, Jains welcome, halalfood are NOT flagged (remainder is not health)',
  qa.sv($$select coalesce(string_agg(t, ',') filter (where app.request_is_health('10000000-0000-0000-0000-000000000001',t)),'none flagged')
          from unnest(array['Zabiha meat','zabihah lamb','Jains welcome','halalfood']) t$$), 'none flagged');
select qa.ok('TG7h','[false positive] names/words that merely contain a tag term are NOT flagged (Jainil, Rajainder, Halaly, Shalalah, Kosherov, انحلال, إحلال)',
  qa.sv($$select coalesce(string_agg(t, ',') filter (where app.request_is_health('10000000-0000-0000-0000-000000000001',t)),'none flagged')
          from unnest(array['Jainil Patel','Rajainder','Michael Halaly','Shalalah','Mr Kosherov','انحلال','إحلال الطاولة']) t$$), 'none flagged');
select qa.ok('TG7i','[anchors] milkshake, Milky Way, milkfish, eggplant are NOT flagged; "milk" and "eggs" are',
  qa.sv($$select coalesce(string_agg(t, ',') filter (where app.request_is_health('10000000-0000-0000-0000-000000000001',t)),'none')
            || '/' || (app.request_is_health('10000000-0000-0000-0000-000000000001','no milk please')
                       and app.request_is_health('10000000-0000-0000-0000-000000000001','allergic to eggs'))::text
          from unnest(array['chocolate milkshake','Milky Way cake','grilled milkfish','eggplant moutabal']) t$$), 'none/true');
reset role;
select qa.ok('TG6','rename of an existing tag into a health name is refused (even for service_role)',
  (select case when x like 'ERROR%' then 'refused' else x end from (select qa.sv($$update public.tags set name='Shellfish allergy' where org_id='10000000-0000-0000-0000-000000000001' and name='Window seat QA' returning name$$) x) t), 'refused');
select qa.ok('TG6b','host rename of a tag changes nothing (no UPDATE under RLS)',
  qa.host_val($$with u as (update public.tags set name='Peanut free' where org_id='10000000-0000-0000-0000-000000000001' and name='Window seat QA' returning 1) select count(*)::text from u$$), '0');

-- ---------- CR · create_reservation contract after 0009h (W1–W6, lead 9 Dec). Skipped on trees without the wrapper. ----------
reset role;
create or replace function qa.td(p interval) returns timestamptz language sql stable as $$
  select least(greatest(now()+p, bs+interval '5 minutes'), bs+interval '1 day'-interval '5 minutes')
    from (select (date_trunc('day',(now() at time zone 'Asia/Riyadh')-interval '4 hours')+interval '4 hours') at time zone 'Asia/Riyadh' bs) x $$;
grant execute on function qa.td(interval) to authenticated;
create or replace function qa.cr(p_args text, p_who text default 'a3') returns text language plpgsql as $$
declare v jsonb; begin
  if p_who = 'service' then execute 'set local role service_role';
  else perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000'||p_who, true);
       execute 'set local role authenticated'; end if;
  begin execute 'select public.create_reservation('||p_args||')' into v;
  exception when others then reset role; return 'ERR '||sqlstate||' '||left(sqlerrm,60); end;
  reset role; return v::text;
end $$;
grant execute on function qa.cr(text,text) to authenticated, service_role;
grant usage on schema qa to service_role; grant execute on function qa.td(interval) to service_role;
create temp table qa_crk(k text primary key, v text);
do $$ declare has bool := exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
     where n.nspname='public' and p.proname='create_reservation' and 'p_override_reason' = any(p.proargnames));
     base text := $b$p_restaurant_id => '20000000-0000-0000-0000-00000000000a', p_party_size => 2, p_starts_at => qa.td(interval '2 hours'), p_full_name => 'Cr Guest', p_phone_e164 => '+966500000777'$b$;
     x text; rid uuid;
begin
  if not has then
    raise notice 'CR1 SKIP create_reservation pre-0009h on this tree'; return;
  end if;
  x := qa.cr(base||$b$, p_idempotency_key => 'qa-cr-key-0001', p_status => 'booked'$b$);
  raise notice 'CR1 % [W2] p_status booked is refused (only null/confirmed): %', case when x like 'ERR 22023%' then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(base, $b$qa.td(interval '2 hours')$b$, $b$now()-interval '3 hours'$b$)||$b$, p_idempotency_key => 'qa-cr-key-0002'$b$);
  raise notice 'CR2 % [W1] back-dated 3 h is refused (2 h limit): %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(base||$b$, p_idempotency_key => 'qa-cr-key-0003', p_guest_request => 'halal only please'$b$);
  rid := (x::jsonb->>'reservation_id')::uuid;
  raise notice 'CR3 % [W5] created; "halal only please" is NOT request_flagged: %', case when x::jsonb->>'result'='created' and not coalesce((select guest_request_flagged from public.reservations where id=rid),true) then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(base||$b$, p_idempotency_key => 'qa-cr-key-0003', p_guest_request => 'halal only please'$b$);
  raise notice 'CR4 % [W3] same key + same inputs replays: %', case when x::jsonb->>'result'='replay' and (x::jsonb->>'reservation_id')::uuid = rid then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(base,'Cr Guest','Other Person')||$b$, p_idempotency_key => 'qa-cr-key-0003', p_guest_request => 'halal only please'$b$);
  raise notice 'CR5 % [W3] same key + different guest is refused TV409: %', case when x like 'ERR TV409%' then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(base||$b$, p_idempotency_key => 'qa-cr-key-0006', p_guest_request => 'Severe peanut allergy'$b$);
  rid := (x::jsonb->>'reservation_id')::uuid;
  raise notice 'CR6 % [W5] "Severe peanut allergy" IS request_flagged: %', case when coalesce((select guest_request_flagged from public.reservations where id=rid),false) then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(base, '2, p_starts_at', '40, p_starts_at')||$b$, p_idempotency_key => 'qa-cr-key-0007'$b$);
  raise notice 'CR7 % [W1] host is bound by the cover cap (party 40 > cap) without an override: %', case when x like 'ERR%' or x::jsonb->>'result' not in ('created','replay') then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(replace(base, '2, p_starts_at', '12, p_starts_at'), $b$interval '2 hours'$b$, $b$interval '4 hours'$b$)||$b$, p_idempotency_key => 'qa-cr-key-0008', p_override_reason => 'vip_guest'$b$, 'a6');
  rid := case when x like '{%' then (x::jsonb->>'reservation_id')::uuid end;
  raise notice 'CR8 % [W1] manager + reason code books over the cap and the override is recorded: %', case when x::jsonb->>'override'='over_cover_cap'
     and exists (select 1 from public.reservation_overrides where reservation_id=rid and reason_code='vip_guest') then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(replace(base, '2, p_starts_at', '12, p_starts_at'), $b$interval '2 hours'$b$, $b$interval '5 hours'$b$)||$b$, p_idempotency_key => 'qa-cr-key-0009'$b$, 'a6');
  raise notice 'CR9 % [W1] manager over the cap WITHOUT a reason is refused: %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(base||$b$, p_idempotency_key => 'qa-cr-key-0010', p_table_ids => array['40000000-0000-0000-0000-000000000001']::uuid[]$b$, 'service');
  raise notice 'CR10 % [W6] service_role passing p_table_ids is refused (staff-only): %', case when x like 'ERR 22023%' then 'PASS' else 'FAIL' end, left(x,90);
  x := qa.cr(replace(replace(base, '2, p_starts_at', '12, p_starts_at'), $b$interval '2 hours'$b$, $b$interval '6 hours'$b$)||$b$, p_idempotency_key => 'qa-cr-key-0011'$b$, 'service');
  raise notice 'CR11 % [W6] service_role import past the cap is created confirmed: %', case when x like '{%' and x::jsonb->>'status'='confirmed' then 'PASS' else 'FAIL' end, left(x,90);
exception when others then raise notice 'CR0 FAIL harness: % %', sqlstate, sqlerrm;
end $$;

-- ---------- CV · bookings outside every service period (Umair 16 Dec, 0007ao). Skipped on trees without the setting. ----------
reset role;
do $$ declare
  has bool := to_regprocedure('app.covers_outside_service_mode(uuid)') is not null;
  rq uuid := '20000000-0000-0000-0000-0000000000cf';
  t_noon timestamptz := (date_trunc('day',(now() at time zone 'Asia/Riyadh')-interval '4 hours')+interval '12 hours') at time zone 'Asia/Riyadh';
  bd date; n int; x text; keys text;
begin
  if not has then raise notice 'CV1 SKIP pre-0007ao tree'; return; end if;
  insert into restaurants (id,org_id,name,slug,settings) values
    (rq,'10000000-0000-0000-0000-000000000001','QA Covers','qa-covers','{"business_day_cutoff_hour":4}') on conflict do nothing;
  insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values (rq,'Dinner','18:00','22:00',40);
  bd := app.business_date(rq, now());
  -- count (default, setting absent)
  set local role service_role;
  insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
    ('60000000-0000-0000-0000-0000000000c1',rq,'50000000-0000-0000-0000-000000000001',5,t_noon,'confirmed');
  reset role;
  perform public.refresh_daily_covers(rq, bd);
  select coalesce(sum(booked_covers),0) into n from daily_covers where restaurant_id=rq and business_date=bd and service_period_id is null;
  raise notice 'CV1 % [count, default] a 12:00 booking outside every period is counted in a no-period row (5 covers): got %', case when n=5 then 'PASS' else 'FAIL' end, n;
  -- exclude
  update restaurants set settings = settings || '{"covers_outside_service":"exclude"}' where id=rq;
  perform public.refresh_daily_covers(rq, bd);
  select count(*) into n from daily_covers where restaurant_id=rq and business_date=bd and service_period_id is null;
  raise notice 'CV2 % [exclude] no no-period covers row: got % rows', case when n=0 then 'PASS' else 'FAIL' end, n;
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1', true); set local role authenticated;
  select count(*), coalesce(string_agg(distinct k, ','),'') into n, keys
    from public.get_covers_exceptions(rq, bd) e, jsonb_object_keys(to_jsonb(e)) k;
  reset role;
  raise notice 'CV3 % [exclude] owner sees the booking in get_covers_exceptions, with no guest name or contact: rows %, keys %',
    case when n > 0 and keys !~* 'name|phone|email|guest' then 'PASS' else 'FAIL' end, n, keys;
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true); set local role authenticated;
  begin perform * from public.get_covers_exceptions(rq, bd); x := 'returned'; exception when others then x := sqlstate; end;
  reset role;
  raise notice 'CV4 % a host (no manager role here) cannot list exceptions: %', case when x='P0002' then 'PASS' else 'FAIL' end, x;
  -- block
  update restaurants set settings = settings || '{"covers_outside_service":"block"}' where id=rq;
  set local role service_role;
  begin insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
    ('60000000-0000-0000-0000-0000000000c2',rq,'50000000-0000-0000-0000-000000000001',2,t_noon,'confirmed'); x := 'inserted';
  exception when others then x := sqlstate||' '||left(sqlerrm,40); end;
  reset role;
  raise notice 'CV5 % [block] even a service_role import outside every period is refused (22023 outside_service_period): %', case when x like '22023 outside_service_period%' then 'PASS' else 'FAIL' end, x;
  set local role service_role;
  begin insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
    ('60000000-0000-0000-0000-0000000000c3',rq,'50000000-0000-0000-0000-000000000001',2,t_noon+interval '7 hours','confirmed'); x := 'inserted';
  exception when others then x := sqlstate||' '||left(sqlerrm,40); end;
  reset role;
  raise notice 'CV6 % [block] a 19:00 booking inside Dinner is still accepted: %', case when x='inserted' then 'PASS' else 'FAIL' end, x;
  begin update restaurants set settings = settings || '{"covers_outside_service":"sometimes"}' where id=rq; x := 'accepted';
  exception when check_violation then x := 'refused'; end;
  raise notice 'CV7 % an unknown setting value is refused: %', case when x='refused' then 'PASS' else 'FAIL' end, x;
exception when others then raise notice 'CV0 FAIL harness: % %', sqlstate, sqlerrm;
end $$;

-- ---------- RX · dynamic roles (0007aq/0007ar): no escalation through role names. Skipped on trees without create_role. ----------
reset role;
create or replace function qa.as_u(u text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000'||u, true);
  execute 'set local role authenticated';
  begin execute q into v; exception when others then reset role; return 'ERR '||sqlstate||' '||left(sqlerrm,60); end;
  reset role; return coalesce(v,'ok');
end $$;
grant execute on function qa.as_u(text,text) to authenticated;
do $$ declare x text; y text; n int; rx uuid := '60000000-0000-0000-0000-0000000000e9';
begin
  if to_regprocedure('public.create_role(uuid,text,text,text[])') is null then raise notice 'RX1 SKIP pre-0007aq tree'; return; end if;
  -- RX1: legacy rank names are reserved: an owner cannot create a custom role called owner (or admin/manager/host variants)
  x := qa.as_u('a1', $q$select public.create_role('20000000-0000-0000-0000-00000000000a','owner','Owner',array[]::text[])::text$q$);
  raise notice 'RX1 % an owner cannot create a custom role keyed "owner" (legacy rank 3): %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, x;
  -- RX2: even if such a role exists, a non-owner staff.assign holder must not be able to hand out a rank-bearing role
  perform qa.as_u('a1', $q$select public.create_role('20000000-0000-0000-0000-00000000000a','qa_deputy','QA Deputy',array['staff.assign','staff.view'])::text$q$);
  perform qa.as_u('a1', $q$select public.assign_staff_role('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','qa_deputy')::text$q$);
  y := qa.as_u('a5', $q$select public.assign_staff_role('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','owner')::text$q$);
  raise notice 'RX2 % a staff.assign holder cannot give anyone a role named "owner": %', case when y like 'ERR%' then 'PASS' else 'FAIL' end, y;
  -- RX3: whatever their role, a staff member without owner status gains no legacy owner/manager rank
  x := qa.as_u('a4', $q$select app.has_role('20000000-0000-0000-0000-00000000000a','manager')::text$q$);
  raise notice 'RX3 % Host B (no permission keys) does not pass has_role(manager): %', case when x='false' then 'PASS' else 'FAIL' end, x;
  -- RX4: reservation delete stays owner-only (res_delete still uses accessible_restaurant_ids('owner'))
  insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status)
    values (rx,'20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '5 days','confirmed') on conflict do nothing;
  x := qa.as_u('a4', $q$with d as (delete from reservations where id='60000000-0000-0000-0000-0000000000e9' returning 1) select count(*)::text from d$q$);
  raise notice 'RX4 % a non-owner cannot delete a reservation: deleted %', case when x='0' or x like 'ERR%' then 'PASS' else 'FAIL' end, x;
  -- RX5: the legacy rank must not be reachable via any assigned role (no staff_restaurant_access row may carry owner)
  select count(*) into n from staff_restaurant_access where role in ('owner');
  raise notice 'RX5 % no staff_restaurant_access row carries the role "owner": %', case when n=0 then 'PASS' else 'FAIL' end, n;
  -- RX6: direct sra write (no RPC) by the owner with a role that must never carry rank: refused at schema level or rankless
  x := qa.as_u('a1', $q$insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values ('30000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','owner') returning role$q$);
  y := qa.as_u('a7', $q$select ('20000000-0000-0000-0000-00000000000b' in (select app.accessible_restaurant_ids('manager')))::text$q$);
  raise notice 'RX6 % owner direct-writes an access row with role "owner": refused, or no manager rank (write: %, manager rank: %)',
    case when x like 'ERR%' or y='false' then 'PASS' else 'FAIL' end, x, y;
  -- RX7: direct sra write by a staff.assign holder with a nonexistent role: refused
  x := qa.as_u('a5', $q$insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','qa_ghost_role') returning role$q$);
  raise notice 'RX7 % a staff.assign holder cannot direct-write an access row with a nonexistent role: %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, x;
exception when others then raise notice 'RX0 FAIL harness: % %', sqlstate, sqlerrm;
end $$;

-- ---------- SL · staff lifecycle (0007as): privacy, deactivation, hand-over, last owner, notice gate. Skipped on trees without it. ----------
reset role;
do $$ declare x text; y text; n int; r0a uuid := '20000000-0000-0000-0000-00000000000a';
begin
  if to_regprocedure('public.deactivate_staff(uuid)') is null then raise notice 'SL1 SKIP pre-0007as tree'; return; end if;
  update staff_profiles set phone_e164='+966500001234', phone_purpose='shift_contact' where id='30000000-0000-0000-0000-000000000004';
  -- SL1 colleagues' phone is closed to client SELECT
  x := qa.as_u('a3', $q$select phone_e164 from staff_profiles where id='30000000-0000-0000-0000-000000000004'$q$);
  raise notice 'SL1 % a host cannot SELECT a colleague phone column: %', case when x like 'ERR 42501%' then 'PASS' else 'FAIL' end, x;
  -- SL2 host cannot reveal a colleague's contact
  x := qa.as_u('a3', $q$select coalesce(phone_e164,'') from public.reveal_staff_contact('30000000-0000-0000-0000-000000000004','shift_contact')$q$);
  raise notice 'SL2 % a host cannot reveal a colleague contact: %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, x;
  -- SL5 client-set owner_change GUC does not unlock org_role
  x := qa.as_u('a3', $q$with c as (select set_config('tv.owner_change','on',true) v) update staff_profiles set org_role='owner' where id='30000000-0000-0000-0000-000000000003' and exists (select 1 from c where v='on') returning org_role$q$);
  select org_role into y from staff_profiles where id='30000000-0000-0000-0000-000000000003';
  raise notice 'SL5 % setting tv.owner_change client-side cannot make a host owner: % (role now %)', case when y<>'owner' and x like 'ERR%' then 'PASS' else 'FAIL' end, x, y;
  -- SL5b the guard itself (not just missing privileges) stops self-promotion: grant UPDATE + a permissive policy, then roll back
  begin
    execute 'grant update on public.staff_profiles to authenticated';
    execute 'create policy qa_sl5b_permissive on public.staff_profiles for update to authenticated using (true) with check (true)';
    x := qa.as_u('a3', $q$with c as (select set_config('tv.owner_change','on',true) v) update staff_profiles set org_role='owner' where id='30000000-0000-0000-0000-000000000003' and exists (select 1 from c where v='on') returning org_role$q$);
    y := qa.as_u('a3', $q$update staff_profiles set display_name=display_name where id='30000000-0000-0000-0000-000000000003' returning 'control-ok'$q$);
    raise exception 'qa_rollback' using detail = x || '|' || y;
  exception when raise_exception then
    get stacked diagnostics x = pg_exception_detail;
    raise notice 'SL5b % with UPDATE granted and tv.owner_change on, the guard still refuses host self-promotion (control update allowed): %',
      case when x ~ '^ERR 42501.*\|control-ok$' then 'PASS' else 'FAIL' end, x;
  end;
  -- SL3 a staff.assign holder cannot deactivate a manager
  x := qa.as_u('a5', $q$select public.deactivate_staff('30000000-0000-0000-0000-000000000006')::text$q$);
  raise notice 'SL3 % a non-owner staff.assign holder cannot deactivate a manager: %', case when x like 'ERR 42501%' then 'PASS' else 'FAIL' end, x;
  -- SL8 owner reveal is audited without values
  x := qa.as_u('a1', $q$select phone_e164 from public.reveal_staff_contact('30000000-0000-0000-0000-000000000004','account_admin')$q$);
  select count(*) into n from audit_log where table_name='staff_profiles' and changes->>'event'='staff_contact_revealed'
     and changes::text !~ '966500001234|@';
  select count(*) + n*0 into n from audit_log where table_name='staff_profiles' and changes->>'event'='staff_contact_revealed' and changes::text !~ '966500001234|@';
  raise notice 'SL8 % owner reveal returns the number and the audit row carries no phone or email: reveal %, clean audit rows %', case when x='+966500001234' and n>=1 and not exists (select 1 from audit_log where changes::text ~ '966500001234') then 'PASS' else 'FAIL' end, x, n;
  -- SL4 deactivation cuts access at once (same session/JWT)
  y := qa.as_u('a3', $q$select count(*)::text from reservations where restaurant_id='20000000-0000-0000-0000-00000000000a'$q$);
  x := qa.as_u('a1', $q$select public.deactivate_staff('30000000-0000-0000-0000-000000000003')::text$q$);
  x := x || ' / after: ' || qa.as_u('a3', $q$select count(*)::text from reservations where restaurant_id='20000000-0000-0000-0000-00000000000a'$q$)
         || ' / has_role host: ' || qa.as_u('a3', $q$select app.has_role('20000000-0000-0000-0000-00000000000a','host')::text$q$);
  raise notice 'SL4 % a deactivated host sees nothing immediately (before % rows): %', case when x ~ 'after: 0 / has_role host: false' and y::int > 0 then 'PASS' else 'FAIL' end, y, x;
  -- SL9 notice overdue locks the owner out, but accepting the notice restores access (no lockout). Rolled back.
  begin
    update legal_gates set approved_at=now(), approved_by='qa' where gate='staff_privacy_notice_wording';
    insert into staff_notice_versions (version, body_en, body_ar, published_at) values ('staff_notice.qa_v1','EN','AR', now()-interval '8 days');
    update staff_profiles set created_at = now()-interval '30 days' where id='30000000-0000-0000-0000-000000000001';
    x := qa.as_u('a1', $q$select app.has_role('20000000-0000-0000-0000-00000000000a','host')::text$q$);
    y := qa.as_u('a1', $q$select public.accept_staff_notice('staff_notice.qa_v1','ar')::text$q$);
    y := y || ' / after accept: ' || qa.as_u('a1', $q$select app.has_role('20000000-0000-0000-0000-00000000000a','host')::text$q$);
    raise exception 'qa_rollback' using detail = x || '|' || y;
  exception when raise_exception then
    get stacked diagnostics x = pg_exception_detail;
    raise notice 'SL9 % overdue notice blocks the owner, and accept_staff_notice restores access (no lockout): %', case when x ~ '^false\|(ok)? / after accept: true$' then 'PASS' else 'FAIL' end, x;
  end;
  -- SL6 two-step hand-over: only the nominee can accept
  y := qa.as_u('a1', $q$select public.nominate_owner('30000000-0000-0000-0000-000000000006', true)::text$q$);
  x := qa.as_u('a7', format('select public.accept_owner_nomination(%L)::text', y));
  raise notice 'SL6a % someone other than the nominee cannot accept: %', case when x like 'ERR%' then 'PASS' else 'FAIL' end, x;
  x := qa.as_u('a6', format('select public.accept_owner_nomination(%L)::text', y));
  select string_agg(display_name||'='||org_role, ',' order by display_name) into y from staff_profiles where id in ('30000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000006');
  raise notice 'SL6b % the nominee accepts: new owner, nominator demoted: % (%)', case when y='Manager M1=owner,Owner=member' then 'PASS' else 'FAIL' end, x, y;
  -- SL7 last owner cannot be removed, even by the service role
  set local role service_role;
  begin update staff_profiles set is_active=false where id='30000000-0000-0000-0000-000000000006'; x := 'deactivated'; exception when others then x := sqlstate||' '||sqlerrm; end;
  reset role;
  raise notice 'SL7 % the last active owner cannot be deactivated, even by service_role: %', case when x like '42501 last_owner%' then 'PASS' else 'FAIL' end, x;
exception when others then raise notice 'SL0 FAIL harness: % %', sqlstate, sqlerrm;
end $$;

-- ---------- CI · check-in: covered by tests/qa/0007_partial_arrivals_behaviour.sql and 0007_concurrency.sh ----------
reset role;
drop table if exists qa_mv; drop table if exists qa_mr; drop table if exists qa_cs;
drop schema qa cascade;
