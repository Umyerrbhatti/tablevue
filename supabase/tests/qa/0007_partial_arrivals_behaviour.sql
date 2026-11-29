-- ============================================================================
-- TableVue · QA suite 0007 · Partial arrivals, party-size changes, booking hardening (ADR-0007)
-- Author: Rami (QA). Runs after the full chain incl. 0007. Isolated PG15/16 + local_supabase_stub only.
-- Concurrency cases (A6c, A7, A8, B9) need two real connections: see tests/0007_concurrency.sh.
--
-- API CONTRACT (0007b-0007i @834391f)
--   check_in_by_token(rest, token)                           lookup only, changes nothing
--   check_in_by_token(rest, token, count, idem_key, device)  confirm; over_party / idempotency_conflict are
--                                                            RETURNED as result and logged in checkin_attempts
--   record_arrival(res, delta, idem_key, device, reason)     desk path; delta < 0 = undo (reason required)
--   grant_manager_approval(res, new_size) -> {code}          manager's own session; 6 digits, 5 min, single use, bound to the size
--   bad/self/reused/wrong-size code -> RETURNED {result approval_invalid, reason}; 5 failures in 15 min -> approval_locked
--   change_party_size(res, size, channel, reason_code, note, approval_code)
--       -> {result changed|approval_required|approval_invalid|approval_locked|unchanged, reasons, deposit_action, deposit_delta}
-- Cases that encode a settled ADR/Umair decision stay FAIL until the build matches it.
-- Timing: relative to now(); avoid running 04:00-06:00 Asia/Riyadh (cutoff 04:00) or r02/r03 fall on the previous business day.
-- Output: every case prints "<ID> PASS ..." or "<ID> FAIL ..." (run_all.sh greps FAIL).
-- ============================================================================
\set ON_ERROR_STOP 0
set check_function_bodies = off;   -- adapters compile even before 0007 lands; calls then FAIL cleanly
\pset tuples_only on
\pset format unaligned

-- ---------- helpers (real schema so authenticated/service_role can call them) ----------
create schema if not exists qa;
grant usage on schema qa to authenticated, service_role;
create table if not exists qa.kv (k text primary key, v text);
grant all on qa.kv to authenticated, service_role;

create or replace function qa.ok(p_id text, p_desc text, p_actual text, p_expected text) returns text
language plpgsql as $$ begin
  if p_actual is not distinct from p_expected then return p_id || ' PASS ' || p_desc; end if;
  return p_id || ' FAIL ' || p_desc || ': got ' || coalesce(p_actual, 'NULL') || ', expected ' || coalesce(p_expected, 'NULL');
end $$;

-- Runs p_sql; PASS if it raises and SQLERRM matches p_pattern.
create or replace function qa.err(p_id text, p_desc text, p_sql text, p_pattern text) returns text
language plpgsql as $$ begin
  begin execute p_sql;
  exception when undefined_function or undefined_column or undefined_table then
    return p_id || ' FAIL ' || p_desc || ': 0007 object missing (' || sqlerrm || ')';
  when others then
    if sqlerrm ~* p_pattern then return p_id || ' PASS ' || p_desc || ' (' || sqlerrm || ')'; end if;
    return p_id || ' FAIL ' || p_desc || ': wrong error ' || sqlstate || ' ' || sqlerrm || ', expected /' || p_pattern || '/';
  end;
  return p_id || ' FAIL ' || p_desc || ': no error raised, expected /' || p_pattern || '/';
end $$;

-- Runs p_sql returning one text value; FAIL (not abort) on any error.
create or replace function qa.val(p_sql text) returns text language plpgsql as $$
declare v text; begin execute p_sql into v; return v;
exception when others then return 'ERROR ' || sqlstate || ' ' || sqlerrm; end $$;
grant execute on all functions in schema qa to authenticated, service_role;

-- ---------- contract adapters (edit here if names change) ----------
create or replace function qa.scan(p_rest uuid, p_tok text, p_n int, p_key text) returns jsonb language sql as
  $$ select public.check_in_by_token(p_rest, p_tok, p_n, p_key, 'qa-ipad-1') $$;
create or replace function qa.lookup(p_rest uuid, p_tok text) returns jsonb language sql as
  $$ select public.check_in_by_token(p_rest, p_tok) $$;
create or replace function qa.arrive(p_res uuid, p_n int, p_key text) returns jsonb language sql as
  $$ select public.record_arrival(p_res, p_n, p_key) $$;
create or replace function qa.undo(p_res uuid, p_n int, p_key text) returns jsonb language sql as
  $$ select public.record_arrival(p_res, -p_n, p_key, null, 'host_error') $$;
create or replace function qa.resize(p_res uuid, p_size int, p_channel text, p_code text default null) returns jsonb language sql as
  $$ select public.change_party_size(p_res, p_size, p_channel, 'guest_request', null, p_code) $$;
create or replace function qa.grant(p_res uuid, p_size int) returns text language sql as
  $$ select public.grant_manager_approval(p_res, p_size) ->> 'code' $$;
grant execute on all functions in schema qa to authenticated, service_role;

-- ---------- fixtures ----------
-- Users: a1 owner, a3 host A, a5 host A2, a6 manager M1, a7 manager M2 (all Kilo), a4 host B (Cielo)
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3'),
 ('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a5'),
 ('00000000-0000-0000-0000-0000000000a6'),('00000000-0000-0000-0000-0000000000a7') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug,booking_slug,settings) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','kilo-jeddah',
  '{"business_day_cutoff_hour":4,"guest_link_ttl_hours":24,
    "online_booking":{"open":true,"max_party":8,"lead_minutes":60,"advance_days":30,"contact":"phone"}}'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','cielo','{"online_booking":{"open":false}}');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a5','Host A2','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager M1','member'),
 ('30000000-0000-0000-0000-000000000007','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a7','Manager M2','member');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:45',10);
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',6),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',4),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','T3',2),
 ('40000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','T4',6);
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Sara Johnson','+966500000002');
-- Reservations (party 6 unless noted). Times relative to now so the suite runs at any hour.
--  r01 checking-in walkthrough (A1..A6, Q-rewrites)       r02 completion (A11)      r03 A12 zero arrivals
--  r04 size changes far from slot (B1..B3, B6)            r05 within 2h (B5/D5)     r06 pacing (B4)
--  r07 cutoff (D1)  r08 undo (D3/D4)  r09 cancelled (B8)   r10 deposit (C1..C5)      r11 invoice (B8b)
--  r12 Cielo (E3)
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now(),'confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,now()-interval '1 hour','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,now()-interval '2 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '2 days','confirmed'),
 ('60000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '90 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',4,date_trunc('hour',now())+interval '3 days','confirmed'),
 ('60000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now()-interval '20 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,now()+interval '10 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000009','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '5 days','cancelled'),
 ('60000000-0000-0000-0000-000000000010','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,now()+interval '4 days','confirmed'),
 ('60000000-0000-0000-0000-000000000011','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()-interval '3 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000012','20000000-0000-0000-0000-00000000000b','50000000-0000-0000-0000-000000000001',4,now(),'confirmed');
insert into reservation_tables (reservation_id,table_id) values
 ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001'),
 ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000001'),
 ('60000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000002');
-- 10 covers already booked in r06's slot: pacing cap reached for any increase
insert into reservations (restaurant_id,guest_id,party_size,starts_at,status) values
 ('20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,date_trunc('hour',now())+interval '3 days','confirmed');
-- Guest links (issued as service; tokens kept in qa.kv)
set role service_role;
insert into qa.kv values
 ('t01', public.issue_guest_token('60000000-0000-0000-0000-000000000001')),
 ('t07', public.issue_guest_token('60000000-0000-0000-0000-000000000007')),
 ('t08', public.issue_guest_token('60000000-0000-0000-0000-000000000008')),
 ('t12', public.issue_guest_token('60000000-0000-0000-0000-000000000012'));
reset role;


create or replace function qa.as(p_user text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || p_user, false);
  execute 'set role authenticated';
end $$;
grant execute on function qa.as(text) to authenticated, service_role;

-- ============================================================================
-- A · Check-in counting (D1, D2, D3, D4)
-- ============================================================================
select qa.as('a3') \g /dev/null
select qa.ok('PA00', '[D2] 2-arg scan is a lookup only: shows remaining, changes nothing',
  qa.val($$select (qa.lookup('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'))->>'remaining')
            || '/' || (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001')$$), '6/0');
select qa.ok('PA01', '[A1] confirm 2 of 6 -> partial',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),2,'scan-r01-1')->>'result'$$), 'partial');
select qa.ok('PA01b','[A1] arrived_count 2, status arrived',
  qa.val($$select arrived_count || '/' || status from reservations where id='60000000-0000-0000-0000-000000000001'$$), '2/arrived');
reset role;
select qa.ok('PA01c','[A1/Q02] link still active while partial',
  qa.val($$select (count(*) filter (where revoked_at is null))::text from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001'$$), '1');
select qa.ok('PA01d','[A1/Q03] guest page still served while partial',
  qa.val($$select (public.get_guest_reservation((select v from qa.kv where k='t01')) is not null)::text$$), 'true');
select qa.ok('PA01e','[D4/G20-G22] guest page after first arrival: no name, count, deposit, terms, status',
  qa.val($$select (public.get_guest_reservation((select v from qa.kv where k='t01')) ?| array['guest_first','arrived_count','deposit','terms','status','covers'])::text$$), 'false');
select qa.as('a3') \g /dev/null
select qa.ok('PA02', '[A3] confirm more than remaining (5 > 4) -> over_party, not clamped',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),5,'scan-r01-over')->>'result'$$), 'over_party');
select qa.ok('PA02b','[A3] count unchanged after over_party',
  qa.val($$select arrived_count::text from reservations where id='60000000-0000-0000-0000-000000000001'$$), '2');
reset role;
select qa.ok('PA02c','[A3] over_party attempt logged in checkin_attempts',
  qa.val($$select count(*)::text from checkin_attempts where reservation_id='60000000-0000-0000-0000-000000000001' and result='over_party'$$), '1');
select qa.as('a3') \g /dev/null
select qa.ok('PA03', '[A4] count 0 rejected (over_party/invalid), nothing recorded',
  qa.val($$select (qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),0,'scan-r01-zero')->>'result')
            || '/' || (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001')$$), 'over_party/2');
select qa.ok('PA03b','[A4] negative count on the QR path rejected (undo is desk-only with reason)',
  qa.val($$select (qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),-1,'scan-r01-neg')->>'result')
            || '/' || (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001')$$), 'over_party/2');
select qa.ok('PA04', '[A6] replay same key + same count: no double count',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),2,'scan-r01-1')->>'arrived_count'$$), '2');
select qa.ok('PA04b','[A6/D2] replay same key, different count -> idempotency_conflict',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),3,'scan-r01-1')->>'result'$$), 'idempotency_conflict');
select qa.err('PA04c','[D2] idempotency key required on confirm',
  $$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),1,null)$$, 'idempotency key are required');
select qa.err('PA04d','[D2] idempotency key on the desk path required',
  $$select qa.arrive('60000000-0000-0000-0000-000000000001',1,null)$$, 'idempotency key are required');
select qa.ok('PA05', '[A9] desk +1 (no token) shares the counter -> 3',
  qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000001',1,'desk-r01-1')->>'arrived_count'$$), '3');
select qa.ok('PA05b','[A9] cross-path key reuse: desk key replayed on QR with another count -> conflict',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),2,'desk-r01-1')->>'result'$$), 'idempotency_conflict');
reset role;
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000001';
select qa.ok('PA06', '[A10/Q05] seating a partial party keeps the count (3, not status_default 6) and the link',
  qa.val($$select arrived_count || '/' || (select count(*) filter (where revoked_at is null) from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001')
          from reservations where id='60000000-0000-0000-0000-000000000001'$$), '3/1');
select qa.as('a3') \g /dev/null
select qa.ok('PA06b','[A10/Q06] confirm 3 more while seated -> arrived (full)',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),3,'scan-r01-2')->>'result'$$), 'arrived');
reset role;
select qa.ok('PA07', '[A2/D3] fully arrived -> link revoked, reason arrived',
  qa.val($$select string_agg(coalesce(revoke_reason,'active'),',') from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000001'$$), 'arrived');
select qa.ok('PA07b','[A2/Q03] guest page null after full arrival',
  qa.val($$select coalesce(public.get_guest_reservation((select v from qa.kv where k='t01'))::text,'null')$$), 'null');
select qa.as('a3') \g /dev/null
select qa.ok('PA08', '[A5/Q04] lookup when full + seated -> seated',
  qa.val($$select qa.lookup('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'))->>'result'$$), 'seated');
select qa.ok('PA08b','[A5] confirm 1 more when full -> over_party, count stays 6',
  qa.val($$select (qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t01'),1,'scan-r01-3')->>'result')
            || '/' || (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001')$$), 'over_party/6');
reset role;
select qa.ok('PA09', '[D1] arrived_count equals the sum of reservation_arrivals deltas',
  qa.val($$select ((select coalesce(sum(delta),0) from reservation_arrivals where reservation_id='60000000-0000-0000-0000-000000000001')
                 = (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001'))::text$$), 'true');
select qa.ok('PA09a','[D1] log rows chain: each before_count = previous after_count',
  qa.val($$select bool_and(before_count = coalesce(prev, 0))::text from (select before_count, lag(after_count) over (order by created_at, id) prev
          from reservation_arrivals where reservation_id='60000000-0000-0000-0000-000000000001') x$$), 'true');
select qa.as('a3') \g /dev/null
select qa.err('PA09b','[D1] host cannot UPDATE arrived_count directly',
  $$update reservations set arrived_count = 1 where id='60000000-0000-0000-0000-000000000001'$$, 'changed only by check-in|permission');
select qa.err('PA09c','[D5] host cannot UPDATE party_size directly',
  $$update reservations set party_size = 9 where id='60000000-0000-0000-0000-000000000004'$$, 'changed only by change_party_size|permission');
-- N-6: the bypass flag is a client-settable GUC (same pattern as N-2)
select qa.ok('PA09d','[N-6] host setting app.arrival_rpc=on cannot bypass the guard on party_size',
  qa.val($$select case when (select set_config('app.arrival_rpc','on',false)) = 'on' then
            (select qa.err('x','',$q$update reservations set party_size = 9 where id='60000000-0000-0000-0000-000000000004'$q$, 'changed only|permission') ~ ' PASS ')::text end$$), 'true');
select set_config('app.arrival_rpc','',false) \g /dev/null
reset role;
select qa.ok('PA09e','[N-6] party_size after bypass attempt still 4, and no unlogged change',
  qa.val($$select party_size || '/' || (select count(*) from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000004') from reservations where id='60000000-0000-0000-0000-000000000004'$$), '4/0');
select qa.err('PA09f','[D1] reservation_arrivals is append-only even for the owner',
  $$update reservation_arrivals set delta = delta where reservation_id='60000000-0000-0000-0000-000000000001'$$, 'append|not allowed|cannot|forbid');

-- ============================================================================
-- A11/A12/D15 · Completion and status defaults (D8)
-- ============================================================================
select qa.as('a3') \g /dev/null
select qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000002',4,'desk-r02-1')::text$$) \g /dev/null
reset role;
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000002';
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000002';
select qa.ok('PA10', '[A11/D8] completed 4/6: status completed, no_show_count 2',
  qa.val($$select status || '/' || no_show_count from reservations where id='60000000-0000-0000-0000-000000000002'$$), 'completed/2');
select qa.ok('PA10b','[D8/B25] partial no-show not counted in guest noshows_12m',
  qa.val($$select coalesce(noshows_12m,0)::text from guest_visit_stats where guest_id='50000000-0000-0000-0000-000000000002' and restaurant_id='20000000-0000-0000-0000-00000000000a'$$), '0');
select qa.err('PA11', '[A12] completing with 0 arrivals refused',
  $$update reservations set status='completed' where id='60000000-0000-0000-0000-000000000003'$$, 'no arrivals recorded');
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000003';
select qa.ok('PA11b','[A12] no_show with 0 arrivals: no_show_count = 6',
  qa.val($$select status || '/' || no_show_count from reservations where id='60000000-0000-0000-0000-000000000003'$$), 'no_show/6');
-- PA11c: no_show after someone arrived would count the guest as a full no-show in guest flags (D8)
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000021','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '3 days 2 hours','confirmed');
select qa.as('a3') \g /dev/null
select qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000021',2,'desk-r21-1')::text$$) \g /dev/null
reset role;
select qa.err('PA11c','[D8] status no_show refused once guests have arrived (must be completed)',
  $$update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000021'$$, 'arrived|no_show|refused|complete');
-- D15 (pending Umair): status set to seated with nothing counted = whole party
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000022','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',6,now()+interval '15 minutes','confirmed');
set role service_role;
insert into qa.kv values ('t22', public.issue_guest_token('60000000-0000-0000-0000-000000000022'));
reset role;
insert into tables (id,restaurant_id,label,seats_max) values   -- 0007n: a free table so r22 can be seated
 ('40000000-0000-0000-0000-000000000022','20000000-0000-0000-0000-00000000000a','T22',6);
select qa.as('a3') \g /dev/null
select public.seat_reservation('60000000-0000-0000-0000-000000000022', array['40000000-0000-0000-0000-000000000022']::uuid[], 'qa-seat-r22-0001') \g /dev/null   -- 0007n: seating goes through seat_reservation()
reset role;
select qa.ok('PA13', '[D15] seated with nothing counted -> whole party, method status_default (ADR D15 as built)',
  qa.val($$select r.arrived_count || '/' || (select method from reservation_arrivals a where a.reservation_id=r.id order by created_at desc limit 1)
          from reservations r where r.id='60000000-0000-0000-0000-000000000022'$$), '6/status_default');
select qa.ok('PA13b','[D15 risk] ...which revokes the link: late guests of a partial party then need the desk',
  qa.val($$select coalesce(string_agg(revoke_reason, ','),'active') from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000022'$$), 'arrived');
-- Covers (D8)
select public.refresh_daily_covers('20000000-0000-0000-0000-00000000000a', app.business_date('20000000-0000-0000-0000-00000000000a', now())) \g /dev/null
select qa.ok('PA12', '[D8] daily_covers: completed_covers = actual (4), no_show_covers = 2 partial + 6 full',
  qa.val($$select sum(completed_covers) || '/' || sum(no_show_covers) from daily_covers
          where restaurant_id='20000000-0000-0000-0000-00000000000a' and business_date=app.business_date('20000000-0000-0000-0000-00000000000a', now())$$), '4/8');
select qa.ok('PA12b','[D8] booked_covers still counts party_size',
  qa.val($$select (sum(booked_covers) >= 12)::text from daily_covers
          where restaurant_id='20000000-0000-0000-0000-00000000000a' and business_date=app.business_date('20000000-0000-0000-0000-00000000000a', now())$$), 'true');

-- ============================================================================
-- B · Party size changes (D5, D6, D11)
-- ============================================================================
select qa.as('a3') \g /dev/null
select qa.ok('PB01', '[B] host 4->5, two days out, by phone: changed, no approval',
  qa.val($$select (qa.resize('60000000-0000-0000-0000-000000000004',5,'phone')->>'result')$$), 'changed');
select qa.ok('PB01a','[D5] change logged with actor, old/new, no approver',
  qa.val($$select old_size || '>' || new_size || '/' || (actor is not null) || '/' || coalesce(approver::text,'none') from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000004'$$), '4>5/true/none');
select qa.ok('PB01b','[B6/T02] ends_at re-derived for party 5 (90 -> 120 min); Idris: not recomputed today',
  qa.val($$select (ends_at - starts_at)::text from reservations where id='60000000-0000-0000-0000-000000000004'$$), '02:00:00');
select qa.ok('PB02', '[B5] increase above table seats (T1 = 6, party 7) -> approval_required over_seats',
  qa.val($$select (qa.resize('60000000-0000-0000-0000-000000000004',7,'phone')->>'reasons')$$), '["over_seats"]');
select qa.err('PB03', '[D6] anon (guest) cannot call change_party_size',
  $$set local role anon; select public.change_party_size('60000000-0000-0000-0000-000000000004',3,'phone','guest_request',null,null)$$, 'permission denied');
select qa.err('PB04', '[D5] invalid channel rejected',
  $$select qa.resize('60000000-0000-0000-0000-000000000004',3,'sms')$$, 'check|channel|violates');
select qa.err('PB05', '[B3] size 0 rejected',
  $$select qa.resize('60000000-0000-0000-0000-000000000004',0,'desk')$$, 'between');
select qa.ok('PB06', '[R-03 lesson] repeat with the same size: unchanged, no extra log row',
  qa.val($$select (qa.resize('60000000-0000-0000-0000-000000000004',5,'phone')->>'result') || '/' || (select count(*) from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000004')$$), 'unchanged/1');
-- D5 approvals: within 2 h
select qa.ok('PB07', '[D5] within 2h of the slot -> approval_required near_slot, size unchanged',
  qa.val($$select (qa.resize('60000000-0000-0000-0000-000000000005',3,'desk')->>'reasons') || '/' || (select party_size from reservations where id='60000000-0000-0000-0000-000000000005')$$), '["near_slot"]/4');
select qa.err('PB07b','[D5] host cannot generate an approval code',
  $$select qa.grant('60000000-0000-0000-0000-000000000005',3)$$, 'manager role required');
select qa.ok('PB07c','[D5] wrong code -> approval_invalid invalid_or_expired',
  qa.val($$select (j->>'result') || '/' || (j->>'reason') from (select qa.resize('60000000-0000-0000-0000-000000000005',3,'desk','000000') j) x$$), 'approval_invalid/invalid_or_expired');
reset role;
select qa.as('a6') \g /dev/null
insert into qa.kv values ('code_m1_r05', qa.grant('60000000-0000-0000-0000-000000000005',3));
select qa.ok('PB08', '[D5] manager M1 cannot use their own code -> approval_invalid self_approval',
  qa.val($$select (j->>'result') || '/' || (j->>'reason') from (select qa.resize('60000000-0000-0000-0000-000000000005',3,'desk',(select v from qa.kv where k='code_m1_r05')) j) x$$), 'approval_invalid/self_approval');
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PB08a','[0007d] code bound to the size: M1''s code for 3 used for 2 -> approval_invalid wrong_change',
  qa.val($$select (j->>'result') || '/' || (j->>'reason') from (select qa.resize('60000000-0000-0000-0000-000000000005',2,'desk',(select v from qa.kv where k='code_m1_r05')) j) x$$), 'approval_invalid/wrong_change');
select qa.ok('PB08b','[D5] host applies with M1''s code -> changed',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000005',3,'desk',(select v from qa.kv where k='code_m1_r05'))->>'result'$$), 'changed');
select qa.ok('PB08b2','[D5] size now 3, approver recorded = M1, actor = host',
  qa.val($$select (select party_size from reservations where id='60000000-0000-0000-0000-000000000005') || '/' ||
                  (select (approver = '00000000-0000-0000-0000-0000000000a6' and actor = '00000000-0000-0000-0000-0000000000a3')::text
                     from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000005' order by created_at desc limit 1)$$), '3/true');
select qa.ok('PB08c','[D5] the code is single-use',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000005',2,'desk',(select v from qa.kv where k='code_m1_r05'))->>'result'$$), 'approval_invalid');
reset role;
select qa.as('a6') \g /dev/null
insert into qa.kv values ('code_m1_r04', qa.grant('60000000-0000-0000-0000-000000000004',2));
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PB08d','[D5] a code is bound to its booking (r04 code on r05 rejected)',
  (qa.val($$select qa.resize('60000000-0000-0000-0000-000000000005',2,'desk',(select v from qa.kv where k='code_m1_r04'))->>'result'$$) in ('approval_invalid','approval_locked'))::text, 'true');
-- N-7: no limit on wrong codes (6 digits, 5 min window)
select qa.ok('PB08e','[N-7/0007d] wrong codes lock the booking: 1-4 more guesses -> approval_locked (5 failures in 15 min)',
  (qa.val($$select string_agg(distinct (qa.resize('60000000-0000-0000-0000-000000000005',2,'desk',lpad(i::text,6,'9'))->>'result'), ',') from generate_series(1,4) i$$) ~ 'approval_locked')::text, 'true');
reset role;
select qa.as('a7') \g /dev/null
insert into qa.kv values ('code_m2_r05_locked', qa.grant('60000000-0000-0000-0000-000000000005',2));
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PB08f','[0007d] while locked even a fresh valid code is refused (or the grant was refused)',
  (qa.val($$select coalesce(qa.resize('60000000-0000-0000-0000-000000000005',2,'desk',(select v from qa.kv where k='code_m2_r05_locked'))->>'result','grant refused')$$) in ('approval_locked','approval_invalid','grant refused'))::text, 'true');
-- B4 pacing
select qa.ok('PB09', '[B4] increase crossing covers_cap_per_30 -> approval_required over_pacing',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000006',6,'phone')->>'reasons'$$), '["over_pacing"]');
select qa.ok('PB09b','[B4] size unchanged without the code',
  qa.val($$select party_size::text from reservations where id='60000000-0000-0000-0000-000000000006'$$), '4');
-- B1 / B3 after arrivals (r08)
select qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000008',6,'desk-r08-1')::text$$) \g /dev/null
select qa.ok('PB10', '[B1/D5] increase after the first arrival needs approval',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000008',7,'desk')->>'result'$$), 'approval_required');
reset role;
select qa.as('a7') \g /dev/null
insert into qa.kv values ('code_m2_r08', qa.grant('60000000-0000-0000-0000-000000000008',7));
reset role;
select qa.as('a3') \g /dev/null
select qa.val($$select qa.resize('60000000-0000-0000-0000-000000000008',7,'desk',(select v from qa.kv where k='code_m2_r08'))::text$$) \g /dev/null
reset role;
select qa.ok('PB10b','[B1/D3] link stays revoked after the party grows past a full arrival',
  qa.val($$select (count(*) filter (where revoked_at is null))::text from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000008'$$), '0');
select qa.ok('PB10c','[B1] guest page stays null',
  qa.val($$select coalesce(public.get_guest_reservation((select v from qa.kv where k='t08'))::text,'null')$$), 'null');
select qa.as('a3') \g /dev/null
select qa.ok('PB10d','[B1] 7th guest at the desk -> 7',
  qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000008',1,'desk-r08-2')->>'arrived_count'$$), '7');
select qa.err('PB11', '[B3] decrease below arrived_count rejected',
  $$select qa.resize('60000000-0000-0000-0000-000000000008',5,'desk')$$, 'between 7');
select qa.err('PB12', '[B8] cancelled booking: size change rejected',
  $$select qa.resize('60000000-0000-0000-0000-000000000009',2,'phone')$$, 'cannot change in status');
select qa.err('PB12b','[B7] pending web request: size change rejected',
  $$select qa.resize((select id from reservations where status='pending' limit 1),2,'phone')$$, 'cannot change in status|not_found');
reset role;
-- B8 settled by Umair: managers may correct after completion until the invoice is finalized
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000011';
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000011';
insert into pos_checks (id,org_id,restaurant_id,reservation_id,status,subtotal,vat_amount,total)
values ('90000000-0000-0000-0000-000000000011','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',
        '60000000-0000-0000-0000-000000000011','closed',400,60,460);
set role service_role;
insert into qa.kv select 'inv11', (public.reserve_invoice('20000000-0000-0000-0000-00000000000a','90000000-0000-0000-0000-000000000011','simplified',400,60)).id::text;
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PB13', '[B8] host correcting after completion -> approval_required after_completion',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000011',5,'desk')->>'reasons'$$), '["after_completion"]');
reset role;
select qa.as('a6') \g /dev/null
select qa.ok('PB13b','[B8 settled] manager corrects size after completion, invoice not finalized -> changed or approval_required',
  qa.val($$select (qa.resize('60000000-0000-0000-0000-000000000011',5,'desk')->>'result') in ('changed','approval_required')$$), 'true');
insert into qa.kv values ('code_m1_r11', qa.grant('60000000-0000-0000-0000-000000000011',5));
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PB13e','[B8] host applies M1''s code after completion -> changed 4->5',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000011',5,'desk',(select v from qa.kv where k='code_m1_r11'))->>'result'$$), 'changed');
reset role;
select qa.ok('PB13f','[B8/D8] no_show_count recomputed after the correction (5 - 4 arrived = 1)',
  qa.val($$select party_size || '/' || arrived_count || '/' || no_show_count from reservations where id='60000000-0000-0000-0000-000000000011'$$), '5/4/1');
set role service_role;
select qa.val($$select (public.finalize_invoice((select v::uuid from qa.kv where k='inv11'),'HASH-QA-R11','QR-QA-R11')).id::text$$) \g /dev/null
reset role;
select qa.as('a6') \g /dev/null
select qa.err('PB13c','[B8] after the invoice is finalized: blocked (credit note only)',
  $$select qa.resize('60000000-0000-0000-0000-000000000011',6,'desk')$$, 'invoice|credit|cannot change in status');
reset role;
select qa.ok('PB13d','[B8] finalized invoice unchanged',
  qa.val($$select invoice_hash || '/' || total from invoices where id=(select v::uuid from qa.kv where k='inv11')$$), 'HASH-QA-R11/460.00');

-- ============================================================================
-- C · Deposits (D7; settled C4/C5: refund/forfeit need a manager, no automatic per-head forfeit)
-- ============================================================================
insert into deposit_policies (id,restaurant_id,model,amount,min_party,terms_text) values
 ('80000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','per_cover',100,1,'Refundable up to 48 h before the booking.');
insert into deposits (restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,status,method,
                      terms_accepted,terms_version,terms_policy_id,terms_accepted_at)
values ('20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000010','per_cover',6,100,600,'collected','link',
        true,1,'80000000-0000-0000-0000-000000000001',now()-interval '1 day');
update deposit_policies set amount = 150 where id='80000000-0000-0000-0000-000000000001';
select qa.as('a3') \g /dev/null
select qa.ok('PC01', '[C1/D5] decrease 6->4 while a deposit is held -> approval_required deposit_decrease',
  qa.val($$select qa.resize('60000000-0000-0000-0000-000000000010',4,'phone')->>'reasons'$$), '["deposit_decrease"]');
reset role;
select qa.as('a6') \g /dev/null
insert into qa.kv values ('code_m1_r10', qa.grant('60000000-0000-0000-0000-000000000010',4));
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PC02', '[C1/D7] approved: refund_review of -200 (stored 100/cover, not the new 150)',
  qa.val($$select (j->>'deposit_action') || '/' || (j->>'deposit_delta') from (select qa.resize('60000000-0000-0000-0000-000000000010',4,'phone',(select v from qa.kv where k='code_m1_r10')) j) x$$), 'refund_review/-200.00');
reset role;
select qa.ok('PC02b','[C1/D7] collected deposit row untouched (money moves only via payments)',
  qa.val($$select amount || '/' || status from deposits where reservation_id='60000000-0000-0000-0000-000000000010'$$), '600.00/collected');
select qa.as('a3') \g /dev/null
select qa.ok('PC04', '[C3/D7] increase back 4->6: topup_due +200',
  qa.val($$select (j->>'deposit_action') || '/' || (j->>'deposit_delta') from (select qa.resize('60000000-0000-0000-0000-000000000010',6,'phone') j) x$$), 'topup_due/200.00');
reset role;
select qa.ok('PC04b','[C3/v10 H1] top-up after a refund review nets out: open deposit actions sum to 0',
  qa.val($$select coalesce(sum(deposit_delta),0)::text from party_size_changes where reservation_id='60000000-0000-0000-0000-000000000010'$$), '0.00');
update reservations set status='arrived' where id='60000000-0000-0000-0000-000000000010';
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000010';
select qa.ok('PC05', '[C5] completion (status_default = 6 arrived) moves no deposit to forfeited',
  qa.val($$select count(*)::text from deposits where reservation_id='60000000-0000-0000-0000-000000000010' and status='forfeited'$$), '0');

-- ============================================================================
-- D · Time, cutoff, undo (D3)
-- ============================================================================
set role service_role;
update reservations set arrived_count = 4 where id='60000000-0000-0000-0000-000000000007';   -- 4 arrived before the cutoff
reset role;
select qa.as('a3') \g /dev/null
select qa.ok('PD01', '[D1/Q12] partial party: 2 late guests after the business-day cutoff -> arrived, not wrong_day',
  qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t07'),2,'scan-r07-late')->>'result'$$), 'arrived');
reset role;
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000013','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now()+interval '20 minutes','confirmed'),
 ('60000000-0000-0000-0000-000000000014','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now()+interval '25 minutes','confirmed');
set role service_role;
insert into qa.kv values ('t13', public.issue_guest_token('60000000-0000-0000-0000-000000000013')),
                         ('t14', public.issue_guest_token('60000000-0000-0000-0000-000000000014'));
reset role;
select qa.as('a3') \g /dev/null
select qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t13'),2,'scan-r13-1')::text$$) \g /dev/null
select qa.err('PD02a','[D3] undo without a reason rejected',
  $$select public.record_arrival('60000000-0000-0000-0000-000000000013',-2,'undo-r13-noreason')$$, 'reason required');
select qa.ok('PD02', '[D3] undo 2 -> 0',
  qa.val($$select qa.undo('60000000-0000-0000-0000-000000000013',2,'undo-r13-1')->>'arrived_count'$$), '0');
select qa.ok('PD02z','[D3/Q08] status back to confirmed after undo to 0',
  qa.val($$select status from reservations where id='60000000-0000-0000-0000-000000000013'$$), 'confirmed');
reset role;
select qa.ok('PD02b','[D3/D1] undo is a compensating row (method undo, reason host_error); 2 rows, sum 0',
  qa.val($$select count(*) || '/' || sum(delta) || '/' || string_agg(method, ',' order by created_at) from reservation_arrivals where reservation_id='60000000-0000-0000-0000-000000000013'$$), '2/0/qr,undo');
select qa.ok('PD02c','[D3] link never revoked, still active',
  qa.val($$select (count(*) filter (where revoked_at is null))::text from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000013'$$), '1');
select qa.as('a3') \g /dev/null
select qa.err('PD03', '[D3] undo below 0 rejected',
  $$select qa.undo('60000000-0000-0000-0000-000000000013',1,'undo-r13-2')$$, 'over_party');
select qa.val($$select qa.scan('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t14'),6,'scan-r14-1')::text$$) \g /dev/null
select qa.val($$select qa.undo('60000000-0000-0000-0000-000000000014',2,'undo-r14-1')::text$$) \g /dev/null
reset role;
select qa.ok('PD04', '[D4/D3] undo 6 -> 4 after full arrival: link stays revoked (guest page null)',
  qa.val($$select (count(*) filter (where revoked_at is null)) || '/' || coalesce(public.get_guest_reservation((select v from qa.kv where k='t14'))::text,'null')
          from reservation_guest_tokens where reservation_id='60000000-0000-0000-0000-000000000014'$$), '0/null');
select qa.as('a3') \g /dev/null
select qa.ok('PD04b','[D4] host re-scan of the arrival-revoked QR shows partial 4/6 (door still works for the host)',
  qa.val($$select (j->>'result') || '/' || (j->>'arrived_count') from (select qa.lookup('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t14')) j) x$$), 'partial/4');
reset role;

-- ============================================================================
-- E · Security, privileges, PDPL (E1-E4, D9)
-- ============================================================================
select qa.ok('PE01', '[E1] new append-only tables have a BEFORE TRUNCATE guard',
  qa.val($$select coalesce(string_agg(t, ',' order by t),'all guarded') from unnest(array['reservation_arrivals','party_size_changes','reservation_health_notes','checkin_attempts','manager_approvals']) t
          where not exists (select 1 from pg_trigger g join pg_class c on c.oid=g.tgrelid where c.relname=t and (g.tgtype & 32)<>0 and not g.tgisinternal)$$), 'all guarded');
select qa.ok('PE01b','[E1] authenticated has no INSERT/UPDATE/DELETE/TRUNCATE on the new tables',
  qa.val($$select coalesce(string_agg(t||':'||p, ','),'none') from unnest(array['reservation_arrivals','party_size_changes','reservation_health_notes','checkin_attempts','manager_approvals']) t,
          unnest(array['INSERT','UPDATE','DELETE','TRUNCATE']) p where has_table_privilege('authenticated','public.'||t,p)$$), 'none');
select qa.ok('PE01c','[E1/R-04] service_role has no TRUNCATE on the new tables',
  qa.val($$select coalesce(string_agg(t, ','),'none') from unnest(array['reservation_arrivals','party_size_changes','reservation_health_notes','checkin_attempts','manager_approvals']) t
          where has_table_privilege('service_role','public.'||t,'TRUNCATE')$$), 'none');
select qa.err('PE01d','[E1/D5] party_size_changes is append-only even for the owner',
  $$delete from party_size_changes where true$$, 'append|not allowed|cannot|forbid');
select qa.err('PE01e','[E1] TRUNCATE reservation_arrivals blocked for the owner',
  $$truncate reservation_arrivals$$, 'cannot be truncated');
select qa.as('a3') \g /dev/null
select qa.ok('PE01f','[E1] host cannot read manager_approvals (code hashes) or checkin_attempts',
  qa.val($$select ((select count(*) from manager_approvals) + (select count(*) from checkin_attempts))::text$$), 'ERROR 42501 permission denied for table manager_approvals');
reset role;
select qa.ok('PE02', '[E2] party_size_changes keeps reason codes only: note forced NULL by CHECK',
  qa.val($$select count(*)::text from pg_constraint where conrelid='public.party_size_changes'::regclass and pg_get_constraintdef(oid) ~* 'note IS NULL'$$), '1');
select qa.ok('PE02b','[E2/D9] health-note free text is cleared by the 30-day purge',
  qa.val($$select (prosrc ~ 'note\s*=\s*null')::text from pg_proc where proname='purge_health_notes'$$), 'true');
select qa.as('a4') \g /dev/null
select qa.err('PE03', '[E3] host B cannot record arrivals on a Kilo booking',
  $$select qa.arrive('60000000-0000-0000-0000-000000000004',1,'desk-cross-1')$$, 'not_found');
select qa.err('PE03b','[E3] host B cannot resize a Kilo booking',
  $$select qa.resize('60000000-0000-0000-0000-000000000004',2,'phone')$$, 'not_found');
select qa.err('PE03c','[E3] host B scanning at Kilo -> no access',
  $$select qa.lookup('20000000-0000-0000-0000-00000000000a',(select v from qa.kv where k='t13'))$$, 'no access');
select qa.ok('PE03d','[E3] host B scanning a Kilo link at Cielo -> not_found',
  qa.val($$select qa.lookup('20000000-0000-0000-0000-00000000000b',(select v from qa.kv where k='t13'))->>'result'$$), 'not_found');
select qa.ok('PE03e','[E3] host B sees no Kilo arrivals or size changes',
  qa.val($$select ((select count(*) from reservation_arrivals) + (select count(*) from party_size_changes))::text$$), '0');
reset role;
-- PE04 (E4) is covered by PA01e (guest page of a partial party exposes no name/count/deposit/terms).
-- D9 companion health notes
select qa.as('a3') \g /dev/null
select qa.err('PE05a','[D9] health note needs in-person consent',
  $$select public.add_health_note('60000000-0000-0000-0000-000000000013','Seat 3','peanut','anaphylaxis',true,null,'lead_booker','v1')$$, 'in person');
insert into qa.kv select 'hn1', public.add_health_note('60000000-0000-0000-0000-000000000013','Seat 3',(select code from allergen_catalog order by code limit 1),'anaphylaxis',true,null,'in_person','v1')::text;
select qa.ok('PE05', '[D9] note stored with a reservation-scoped consent, no name column',
  qa.val($$select (select count(*) from information_schema.columns where table_name='reservation_health_notes' and column_name ~ 'name')::text$$), '0');
-- D9 revised 2026-11-27 (Umair): hosts may print the notes slip, so a host reads the booking's notes.
select qa.ok('PE05b','[D9 revised: host-print] a HOST of the restaurant can read the companion health note (expect 1 row)',
  qa.val($$select count(*)::text from reservation_health_notes$$), '1');
reset role;
select qa.err('PE05c','[D9] notes are immutable (owner UPDATE refused)',
  $$update reservation_health_notes set severity='mild' where true$$, 'immutable');
select qa.ok('PE05d','[D9] purge function exists',
  qa.val($$select count(*)::text from pg_proc where proname='purge_health_notes'$$), '1');
select qa.ok('PE05e','[N-5] purges scheduled: cron jobs tv_purge_* exist, or pg_cron absent (migration emits the deploy-checklist notice)',
  (qa.val($$select case when to_regnamespace('cron') is null then 'no pg_cron (deploy checklist)'
                       else ((xpath('//n/text()', query_to_xml('select count(*) as n from cron.job where jobname like ''tv_purge_%''', false, false, '')))[1]::text::int >= 4)::text end$$) in ('no pg_cron (deploy checklist)','true'))::text, 'true');
select qa.ok('PE05f','[D9] audit row for the note carries no health content',
  qa.val($$select (count(*) filter (where changes ?| array['allergen_code','severity','note','epipen']))::text from audit_log where table_name='reservation_health_notes'$$), '0');

-- ============================================================================
-- I · Finalized invoice lock (0007h covers freeze, 0007i status lock / P-6). r11: completed, invoice finalized in PB13c.
-- ============================================================================
select qa.err('PI01','[0007h] owner UPDATE party_size after the invoice is finalized -> frozen (55000)',
  $$update reservations set party_size = 6 where id='60000000-0000-0000-0000-000000000011'$$, 'invoice_finalized|frozen');
set role service_role;
select qa.err('PI02','[0007h] service_role UPDATE arrived_count after the invoice is finalized -> frozen (55000)',
  $$update reservations set arrived_count = 3 where id='60000000-0000-0000-0000-000000000011'$$, 'invoice_finalized|frozen');
reset role;
select qa.as('a6') \g /dev/null
insert into qa.kv select 'code_m1_r11_after', qa.grant('60000000-0000-0000-0000-000000000011',6);
reset role;
select qa.as('a3') \g /dev/null
select qa.err('PI03','[P-6/0007i] host cannot reopen a completed, invoiced booking (status stays completed)',
  $$update reservations set status = 'seated' where id='60000000-0000-0000-0000-000000000011'$$, 'invoice_finalized|frozen|completed');
select qa.err('PI04','[0007h] host with a valid manager code cannot resize after finalize (credit note only)',
  $$select qa.resize('60000000-0000-0000-0000-000000000011',6,'desk',(select v from qa.kv where k='code_m1_r11_after'))$$, 'invoice_finalized|credit|frozen');
reset role;
select qa.err('PI05','[P-6/0007i] even the owner cannot reopen it',
  $$update reservations set status = 'arrived' where id='60000000-0000-0000-0000-000000000011'$$, 'invoice_finalized|frozen|completed');
select qa.ok('PI06','[P-6] booking still completed 5/4/1, no table hold revived',
  qa.val($$select status || '/' || party_size || '/' || arrived_count || '/' || no_show_count || '/' ||
          coalesce((select bool_or(is_active)::text from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000011'),'no tables')
          from reservations where id='60000000-0000-0000-0000-000000000011'$$), 'completed/5/4/1/no tables');

-- ============================================================================
-- POS (D11)
-- ============================================================================
insert into pos_integrations (id,org_id,restaurant_id,provider,status) values
 ('70000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','foodics','active');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000015','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',6,now()+interval '30 minutes','confirmed');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000015','40000000-0000-0000-0000-000000000004');
select qa.as('a3') \g /dev/null
select qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000015',2,'desk-r15-1')::text$$) \g /dev/null
select qa.val($$select qa.arrive('60000000-0000-0000-0000-000000000015',2,'desk-r15-2')::text$$) \g /dev/null
reset role;
select qa.ok('PP01', '[D11] partial arrivals: one open_table with covers = party_size 6, no update per arrival',
  qa.val($$select string_agg(replace(kind,'pos.','') || ':' || (payload->>'covers'), ',' order by (payload->>'seq')::int)
          from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000015'$$), 'open_table:6');
select qa.as('a7') \g /dev/null
insert into qa.kv values ('code_m2_r15', qa.grant('60000000-0000-0000-0000-000000000015',5));
reset role;
select qa.as('a3') \g /dev/null
select qa.val($$select qa.resize('60000000-0000-0000-0000-000000000015',5,'desk',(select v from qa.kv where k='code_m2_r15'))::text$$) \g /dev/null
reset role;
select qa.ok('PP02', '[D11] approved size change sends one update_table with covers 5',
  qa.val($$select string_agg(replace(kind,'pos.','') || ':' || (payload->>'covers'), ',' order by (payload->>'seq')::int)
          from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000015'$$), 'open_table:6,update_table:5');
select qa.ok('PP03', '[D11] approval_required (not applied) sends nothing to the POS',
  qa.val($$select count(*)::text from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000006'$$), '0');

-- ============================================================================
-- R · Booking-request hardening regression (D12-D14)
-- ============================================================================
select qa.ok('PR02', '[D12] open-hold cap enforced in create_booking_request',
  qa.val($$select (prosrc ~ 'max_pending_holds')::text from pg_proc where proname='create_booking_request'$$), 'true');
set role service_role;
insert into qa.kv select 'slot_r02', starts_at::text from app.booking_slots('20000000-0000-0000-0000-00000000000a',
   app.business_date('20000000-0000-0000-0000-00000000000a', now()) + 8, 2) order by starts_at offset 40 limit 1;
select qa.val($$select public.create_booking_request('kilo-jeddah',(select v::timestamptz from qa.kv where k='slot_r02'),2,'Impostor','+966 50 440 5504',null,'severe peanut allergy',true,'idem-pr03-aaaa','198.51.100.21')::text$$) \g /dev/null
reset role;
select qa.ok('PR03', '[D13/R-02] web request with an existing guest''s phone: guest_id NULL until confirmed',
  qa.val($$select coalesce(r.guest_id::text,'NULL') from reservations r join booking_request_keys k on k.reservation_id=r.id where k.idempotency_key='idem-pr03-aaaa'$$), 'NULL');
select qa.ok('PR03b','[D13/R-02] no web consent on the existing guest',
  qa.val($$select count(*)::text from consents where guest_id='50000000-0000-0000-0000-000000000001' and source='web'$$), '0');
select qa.as('a3') \g /dev/null
select qa.err('PR03c','[N-1] host cannot attach a web request to a guest by plain UPDATE of guest_id',
  $$update reservations r set guest_id='50000000-0000-0000-0000-000000000001' where r.status='pending' and r.source='website' and r.guest_id is null$$, 'confirm_booking_request|permission|refused');
reset role;
set role service_role;
select qa.err('PR04', '[D14/R-03] same key, different payload -> idempotency_conflict',
  $$select public.create_booking_request('kilo-jeddah',(select v::timestamptz from qa.kv where k='slot_r02'),4,'Someone else','+966511000099',null,null,false,'idem-pr03-aaaa','198.51.100.22')$$,
  'idempotency_conflict');
reset role;
create table public.zz_qa_future (id int);
select qa.ok('PR05', '[D14/R-04] a table created later gives service_role no TRUNCATE',
  qa.val($$select has_table_privilege('service_role','public.zz_qa_future','TRUNCATE')::text$$), 'false');
drop table public.zz_qa_future;
select qa.ok('PR06', '[D14/R-05] tokens and request keys have TRUNCATE guards',
  qa.val($$select count(distinct c.relname)::text from pg_trigger g join pg_class c on c.oid=g.tgrelid
          where c.relname in ('reservation_guest_tokens','booking_request_keys') and (g.tgtype & 32)<>0 and not g.tgisinternal$$), '2');
select qa.ok('PR07', '[D14/R-06] purge function for rpc_rate_limits exists',
  qa.val($$select (count(*) > 0)::text from pg_proc where proname = 'purge_rate_limits'$$), 'true');

-- ---------- WK · walk-in creation and INSERT guard (Umair: insert guard approved) ----------
-- Host may INSERT only pending/booked/confirmed with arrived_count 0; arrivals/seating only via record_arrival/seat_reservation.
reset role;
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-0000000000e9','20000000-0000-0000-0000-00000000000a','TW1',4) on conflict do nothing;
set role authenticated; select qa.as('a3') \g /dev/null
select qa.ok('WK1', 'host can create a confirmed walk-in at own restaurant',
  qa.val($$with i as (insert into reservations (restaurant_id,party_size,starts_at,status,source)
          values ('20000000-0000-0000-0000-00000000000a',3,now(),'confirmed','walk_in') returning id)
          insert into qa.kv select 'wk', id::text from i returning 'ok'$$), 'ok');
select qa.ok('WK2', 'record_arrival(+3) on the walk-in',
  qa.val($$select (public.record_arrival((select v::uuid from qa.kv where k='wk'), 3, 'wk-arrive-0001') is not null)::text$$), 'true');
select qa.ok('WK3', 'seat_reservation seats the walk-in',
  qa.val($$select public.seat_reservation((select v::uuid from qa.kv where k='wk'), array['40000000-0000-0000-0000-0000000000e9']::uuid[], 'wk-seat-0001') ->> 'result'$$), 'seated');
select qa.err('WK4', 'host cannot create a walk-in at another restaurant',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000b',2,now(),'confirmed','walk_in')$$, 'row-level security');
select qa.err('WK5', 'host cannot INSERT a reservation already seated',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'seated','walk_in')$$, 'starts as pending, booked or confirmed');
select qa.err('WK6', 'host cannot INSERT arrived with arrived_count 2',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source,arrived_count) values ('20000000-0000-0000-0000-00000000000a',2,now(),'arrived','walk_in',2)$$, 'starts as pending, booked or confirmed');
select qa.err('WK6b', 'host cannot INSERT confirmed with arrived_count 1',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source,arrived_count) values ('20000000-0000-0000-0000-00000000000a',2,now(),'confirmed','walk_in',1)$$, 'not on insert');
select qa.err('WK6c', 'host cannot INSERT completed',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'completed','walk_in')$$, 'starts as pending, booked or confirmed');
select qa.err('WK6d', 'host cannot INSERT no_show',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'no_show','walk_in')$$, 'starts as pending, booked or confirmed');
select qa.ok('WK6e', 'host can still INSERT booked (guard is not over-broad)',
  qa.val($$with i as (insert into reservations (restaurant_id,party_size,starts_at,status,source)
          values ('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 hours','booked','walk_in') returning 1) select 'ok' from i$$), 'ok');
reset role;
select qa.ok('WK7', 'walk-in end state: seated 3/3, 1 arrival log row, 1 open session',
  qa.val($$select r.status || ' ' || r.arrived_count || '/' || r.party_size
          || ' log=' || (select count(*) from reservation_arrivals a where a.reservation_id=r.id)
          || ' session=' || (select count(*) from table_sessions s where s.reservation_id=r.id and s.cleared_at is null)
          from reservations r where r.id=(select v::uuid from qa.kv where k='wk')$$), 'seated 3/3 log=1 session=1');
select qa.ok('WK7b', 'no seated/arrived reservation without session/log rows (orphans)',
  qa.val($$select count(*)::text from reservations r where r.source='walk_in' and (
          (r.status='seated' and not exists (select 1 from table_sessions s where s.reservation_id=r.id))
       or (r.arrived_count>0 and not exists (select 1 from reservation_arrivals a where a.reservation_id=r.id)))$$), '0');
reset role;
select qa.err('WK8', 'anon cannot create a walk-in',
  $$set role anon; insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'confirmed','walk_in')$$, 'permission denied');
reset role;

-- probes beyond the guard spec
set role authenticated; select qa.as('a3') \g /dev/null
select set_config('request.jwt.claim.role','service_role',false) \g /dev/null
select qa.err('WK9', 'a JWT role claim of service_role does not exempt a host',
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'seated','walk_in')$$, 'starts as pending, booked or confirmed');
select set_config('request.jwt.claim.role','authenticated',false) \g /dev/null
select qa.err('WK10', 'upsert cannot seat via ON CONFLICT DO UPDATE',
  $$insert into reservations (id,restaurant_id,party_size,starts_at,status,source) select r.id,r.restaurant_id,r.party_size,r.starts_at,'confirmed','walk_in' from reservations r where r.source='walk_in' and r.status='booked' limit 1 on conflict (id) do update set status='seated'$$, '.');
select qa.err('WK11', 'host cannot INSERT cancelled', 
  $$insert into reservations (restaurant_id,party_size,starts_at,status,source) values ('20000000-0000-0000-0000-00000000000a',2,now(),'cancelled','walk_in')$$, 'starts as pending, booked or confirmed');
reset role;
delete from qa.kv where k='wk';

-- ---------- TI3x · PDPL #4 tenant isolation (RELEASE GATE; Umair 29 Nov) ----------
-- Org A = Kilo (a1 owner, a3 host). Org B = Bravo (b1 owner, b3 host). Every probe from A must see 0 of B, and vice versa.
reset role;
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b1'),('00000000-0000-0000-0000-0000000000b3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-0000000000b0','Bravo Group','bravo');
insert into restaurants (id,org_id,name,slug,settings) values ('20000000-0000-0000-0000-0000000000b0','10000000-0000-0000-0000-0000000000b0','Bravo Riyadh','bravo-ruh','{}');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-0000000000b1','10000000-0000-0000-0000-0000000000b0','00000000-0000-0000-0000-0000000000b1','B Owner','owner'),
 ('30000000-0000-0000-0000-0000000000b3','10000000-0000-0000-0000-0000000000b0','00000000-0000-0000-0000-0000000000b3','B Host','member');
insert into staff_restaurant_access values ('30000000-0000-0000-0000-0000000000b3','20000000-0000-0000-0000-0000000000b0','10000000-0000-0000-0000-0000000000b0','host');
insert into guests (id,org_id,full_name,phone_e164,email,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-0000000000b9','10000000-0000-0000-0000-0000000000b0','Bravo Guest','+966500000999','bguest@example.test','20000000-0000-0000-0000-0000000000b0');
insert into guest_restaurant_links (guest_id,restaurant_id,org_id) values ('50000000-0000-0000-0000-0000000000b9','20000000-0000-0000-0000-0000000000b0','10000000-0000-0000-0000-0000000000b0') on conflict do nothing;
insert into consents (org_id,guest_id,purpose,granted,source) values ('10000000-0000-0000-0000-0000000000b0','50000000-0000-0000-0000-0000000000b9','health_data_allergy_profile',true,'in_person');
insert into guest_allergens (id,org_id,guest_id,allergen_code,severity,source)
  select '60000000-0000-0000-0000-0000000000b9','10000000-0000-0000-0000-0000000000b0','50000000-0000-0000-0000-0000000000b9', code, 'allergy','guest' from allergen_catalog order by code limit 1;
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,source) values
 ('70000000-0000-0000-0000-0000000000b9','20000000-0000-0000-0000-0000000000b0','50000000-0000-0000-0000-0000000000b9',2,now()+interval '3 hours','confirmed','phone');
-- An org-A reservation whose online request carries org B's guest phone (A must see no_match, never B's identity)
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
 ('70000000-0000-0000-0000-0000000000a9','20000000-0000-0000-0000-00000000000a',2,now()+interval '3 hours','pending','website');
insert into booking_requests (reservation_id,restaurant_id,full_name,phone_e164) values
 ('70000000-0000-0000-0000-0000000000a9','20000000-0000-0000-0000-00000000000a','Bravo Guest','+966500000999');
select qa.ok('TI30-fix', 'fixture: org B guest, allergen, consent and reservation exist',
  qa.val($$select (select count(*) from guests where org_id='10000000-0000-0000-0000-0000000000b0')||'/'||(select count(*) from guest_allergens where guest_id='50000000-0000-0000-0000-0000000000b9')||'/'||(select count(*) from reservations where id='70000000-0000-0000-0000-0000000000b9')$$), '1/1/1');

-- probes run as host A (a3) and owner A (a1); the same set again from B toward A
create or replace function qa.cross(p_who text) returns setof text language plpgsql as $$
declare v_b_guest constant uuid := '50000000-0000-0000-0000-0000000000b9';
begin
  perform qa.as(p_who);
  return next qa.ok('TI30a-'||p_who, 'lookup by B guest id returns 0',
    qa.val($q$select count(*)::text from guests where id='50000000-0000-0000-0000-0000000000b9'$q$), '0');
  return next qa.ok('TI30b-'||p_who, 'search by B phone / email / name returns 0',
    qa.val($q$select count(*)::text from guests where phone_e164='+966500000999' or email='bguest@example.test' or full_name ilike '%Bravo%'$q$), '0');
  return next qa.ok('TI30c-'||p_who, 'B allergens, consents, links, reservations, visit stats all 0',
    qa.val($q$select ((select count(*) from guest_allergens where guest_id='50000000-0000-0000-0000-0000000000b9')
            + (select count(*) from consents where guest_id='50000000-0000-0000-0000-0000000000b9')
            + (select count(*) from guest_restaurant_links where guest_id='50000000-0000-0000-0000-0000000000b9')
            + (select count(*) from reservations where restaurant_id='20000000-0000-0000-0000-0000000000b0')
            + (select count(*) from guest_visit_stats where guest_id='50000000-0000-0000-0000-0000000000b9'))::text$q$), '0');
  return next qa.err('TI31a-'||p_who, 'booking_request_match on a B reservation is not_found',
    $q$select public.booking_request_match('70000000-0000-0000-0000-0000000000b9')$q$, 'not_found');
  return next qa.err('TI33a-'||p_who, 'guest_block_status of a B guest is not_found',
    $q$select public.guest_block_status('50000000-0000-0000-0000-0000000000b9')$q$, 'not_found');
  return next qa.ok('TI33b-'||p_who, 'guest_flags_for_restaurant(B) returns 0 rows',
    qa.val($q$select count(*)::text from public.guest_flags_for_restaurant('20000000-0000-0000-0000-0000000000b0')$q$), '0');
  return next qa.err('TI34-'||p_who, 'reconfirm_guest_allergy on a B allergen is refused',
    $q$select public.reconfirm_guest_allergy('60000000-0000-0000-0000-0000000000b9')$q$, '.');
  return next qa.err('TI35-'||p_who, 'erase_guest on a B guest is refused',
    $q$select public.erase_guest('50000000-0000-0000-0000-0000000000b9','qa tenant probe')$q$, '.');
  return next qa.err('TI36-'||p_who, 'upsert_guest at a B restaurant is refused',
    $q$select public.upsert_guest('20000000-0000-0000-0000-0000000000b0','X','+966500000111')$q$, 'no access|42501|permission');
  return next qa.err('TI37-'||p_who, 'enqueue_notes_slip for a B reservation is refused',
    $q$select public.enqueue_notes_slip('70000000-0000-0000-0000-0000000000b9','p1',null)$q$, '.');
  reset role;
end $$;
grant execute on function qa.cross(text) to authenticated;
select qa.cross('a3');
select qa.cross('a1');

-- match and upsert from A with B's identifiers
set role authenticated; select qa.as('a3') \g /dev/null
select qa.ok('TI31b', 'A match on a request carrying B phone = no_match, no B id or name',
  qa.val($$select (j->>'match')||'/'||coalesce(j->>'guest_id','null')||'/'||coalesce(j->>'guest_name','null')
          from (select public.booking_request_match('70000000-0000-0000-0000-0000000000a9') j) x$$), 'no_match/null/null');
select qa.ok('TI32a', 'upsert_guest(A, B phone) creates a NEW org-A guest, never returns B id',
  qa.val($$select (public.upsert_guest('20000000-0000-0000-0000-00000000000a','Someone Else','+966500000999') <> '50000000-0000-0000-0000-0000000000b9')::text$$), 'true');
select qa.ok('TI32b', 'upsert_guest(A, B email only) never returns B id',
  qa.val($$select (public.upsert_guest('20000000-0000-0000-0000-00000000000a','Email Only',null,'bguest@example.test') <> '50000000-0000-0000-0000-0000000000b9')::text$$), 'true');
reset role;
select qa.ok('TI32c', 'B guest untouched after A upserts (name, links, org)',
  qa.val($$select full_name||'/'||(select count(*) from guest_restaurant_links where guest_id=g.id)||'/'||(org_id='10000000-0000-0000-0000-0000000000b0')
          from guests g where id='50000000-0000-0000-0000-0000000000b9'$$), 'Bravo Guest/1/true');
select qa.ok('TI32d', 'the two orgs hold separate guest rows for the same phone',
  qa.val($$select count(distinct org_id)::text from guests where phone_e164='+966500000999'$$), '2');

-- reverse direction: B staff toward A
create or replace function qa.rev(p_who text) returns setof text language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || p_who, false); execute 'set role authenticated';
  return next qa.ok('TI38a-'||p_who, 'B staff see 0 org-A guests, allergens, reservations',
    qa.val($q$select ((select count(*) from guests where org_id='10000000-0000-0000-0000-000000000001')
            + (select count(*) from guest_allergens where org_id='10000000-0000-0000-0000-000000000001')
            + (select count(*) from reservations where restaurant_id='20000000-0000-0000-0000-00000000000a'))::text$q$), '0');
  return next qa.err('TI38b-'||p_who, 'booking_request_match on an A reservation is not_found',
    $q$select public.booking_request_match('70000000-0000-0000-0000-0000000000a9')$q$, 'not_found');
  return next qa.err('TI38c-'||p_who, 'upsert_guest at an A restaurant is refused',
    $q$select public.upsert_guest('20000000-0000-0000-0000-00000000000a','X','+966500000222')$q$, 'no access|42501|permission');
  reset role;
end $$;
grant execute on function qa.rev(text) to authenticated;
select qa.rev('b3');
select qa.rev('b1');
reset role;

-- ---------- cleanup ----------
reset role;
drop schema qa cascade;
