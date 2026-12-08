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
do $$ declare v uuid; begin
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true); set local role authenticated;
  insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',3,now(),'confirmed','walk_in') returning id into v;
  insert into qa_mr values ('P',v); perform public.record_arrival(v,3,'mr-p-arr'); perform public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000d1']::uuid[], 'mr-p-seat');
  insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'confirmed','walk_in') returning id into v;
  insert into qa_mr values ('Q',v); perform public.record_arrival(v,2,'mr-q-arr'); perform public.seat_reservation(v, array['40000000-0000-0000-0000-0000000000d3']::uuid[], 'mr-q-seat');
  insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '3 hours','confirmed','phone') returning id into v;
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

-- ---------- SR · dashboard search, masked phone ----------
select qa.ok('SR1','[DECISION] a host never receives a full guest phone number from the server (masked, e.g. last 4 digits)',
  qa.host_val($q$select case when exists (select 1 from guests where phone_e164 ~ '^\+[0-9]{8,15}$') then 'full number readable' else 'masked' end$q$), 'masked');
select qa.ok('SR2','host can find a visible guest by the last 4 digits of the phone (search works on masked data)',
  qa.host_val($q$select (count(*) > 0)::text from guests where right(phone_e164,4) = (select right(phone_e164,4) from guests where phone_e164 is not null limit 1)$q$), 'true');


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

-- ---------- CI · check-in: covered by tests/qa/0007_partial_arrivals_behaviour.sql and 0007_concurrency.sh ----------
reset role;
drop table if exists qa_mv; drop table if exists qa_mr;
drop schema qa cascade;
