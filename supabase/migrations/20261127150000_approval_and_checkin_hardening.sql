-- ============================================================================
-- TableVue · Migration 0007d · Security review of 0007b (Tariq): approval codes, check-in log
-- Target: Supabase, PostgreSQL 15+. Runs after 0007c. Idempotent.
--
-- M-3 MED  An approval code is bound to the exact change: reservation + new party size. A code
--          approved for 6->5 cannot be redeemed for 6->2.
-- M-4 MED  Redemption failures are counted per reservation. After 5 failures in 15 minutes all open
--          codes for that reservation are voided and an audit row is written. Failures are returned
--          (not raised) so they are recorded. manager_approvals has no client read path (no grants,
--          no policies, no views).
-- L-3      checkin_attempts records the precise failure: wrong_restaurant, revoked, expired,
--          not_found (the client still sees not_found). Kept 90 days (app.purge_checkin_attempts),
--          otherwise append-only.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- M-3 / M-4: approval codes
-- ---------------------------------------------------------------------------
alter table public.manager_approvals add column if not exists new_size int;

create table if not exists public.approval_failures (
  id              uuid primary key default gen_random_uuid(),
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  restaurant_id   uuid not null,
  actor           uuid,
  reason          text not null check (reason in ('invalid_or_expired','wrong_change','self_approval','not_manager')),
  created_at      timestamptz not null default now()
);
alter table public.approval_failures enable row level security;
revoke all on public.approval_failures from anon, authenticated;
revoke truncate on public.approval_failures from service_role;
drop trigger if exists approval_failures_append_only on public.approval_failures;
create trigger approval_failures_append_only before update or delete on public.approval_failures
  for each row execute function app.forbid_change();
drop trigger if exists approval_failures_no_truncate on public.approval_failures;
create trigger approval_failures_no_truncate before truncate on public.approval_failures
  for each statement execute function app.forbid_truncate();

drop function if exists public.grant_manager_approval(uuid, text);
create or replace function public.grant_manager_approval(p_reservation_id uuid, p_new_size int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_code text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if not app.has_role(r.restaurant_id, 'manager') then
    raise exception 'manager role required' using errcode = '42501';
  end if;
  if p_new_size is null or p_new_size < 1 or p_new_size > 50 then
    raise exception 'new size required' using errcode = '22023';
  end if;
  v_code := lpad((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint % 1000000)::text, 6, '0');
  insert into public.manager_approvals (restaurant_id, reservation_id, action, new_size, code_hash, granted_by, expires_at)
  values (r.restaurant_id, r.id, 'party_size', p_new_size,
          sha256(convert_to(r.id::text || ':' || p_new_size || ':' || v_code, 'UTF8')),
          (select auth.uid()), now() + interval '5 minutes');
  return jsonb_build_object('code', v_code, 'new_size', p_new_size, 'expires_in_seconds', 300);
end $$;

create or replace function app.approval_fail(r public.reservations, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  insert into public.approval_failures (reservation_id, restaurant_id, actor, reason)
  values (r.id, r.restaurant_id, (select auth.uid()), p_reason);
  select count(*) into v_n from public.approval_failures
   where reservation_id = r.id and created_at > now() - interval '15 minutes';
  if v_n >= 5 then
    update public.manager_approvals set expires_at = now()
     where reservation_id = r.id and used_at is null and expires_at > now();
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (r.org_id, r.restaurant_id, 'manager_approvals', r.id::text, 'UPDATE',
            jsonb_build_object('event', 'codes_voided_after_failures', 'failures', v_n), (select auth.uid()));
    return jsonb_build_object('result', 'approval_locked', 'reason', p_reason);
  end if;
  return jsonb_build_object('result', 'approval_invalid', 'reason', p_reason);
end $$;

create or replace function public.change_party_size(
  p_reservation_id uuid, p_new_size int, p_channel text, p_reason_code text,
  p_note text default null, p_approval_code text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; rest public.restaurants; v_reasons text[] := '{}'; v_hours int; v_cap int;
        v_covers int; v_seats int; d public.deposits; v_delta numeric(10,2); v_action text := 'none';
        a public.manager_approvals; v_actor uuid := (select auth.uid()); v_approver uuid; v_old int;
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status not in ('booked','confirmed','arrived','seated') then
    raise exception 'party size cannot change in status %', r.status using errcode = '22023';
  end if;
  if p_new_size is null or p_new_size < greatest(r.arrived_count, 1) or p_new_size > 50 then
    raise exception 'new size must be between % and 50', greatest(r.arrived_count, 1) using errcode = '22023';
  end if;
  if p_new_size = r.party_size then
    return jsonb_build_object('result', 'unchanged', 'party_size', r.party_size);
  end if;
  select * into rest from public.restaurants where id = r.restaurant_id;
  v_old := r.party_size;

  v_hours := coalesce((rest.settings ->> 'party_change_manager_hours')::int, 2);
  if now() >= r.starts_at - make_interval(hours => v_hours) then v_reasons := array_append(v_reasons, 'near_slot'); end if;
  if r.arrived_count > 0 then v_reasons := array_append(v_reasons, 'after_arrival'); end if;
  select * into d from public.deposits where reservation_id = r.id order by created_at desc limit 1;
  if d.id is not null and d.status = 'collected' and p_new_size < v_old then
    v_reasons := array_append(v_reasons, 'deposit_decrease');
  end if;
  if p_new_size > v_old and r.service_period_id is not null then
    select covers_cap_per_30 into v_cap from public.service_periods where id = r.service_period_id;
    select coalesce(sum(x.party_size), 0) into v_covers from public.reservations x
     where x.restaurant_id = r.restaurant_id and x.id <> r.id
       and (x.status in ('booked','confirmed','arrived','seated')
            or (x.status = 'pending' and x.created_at > now() - make_interval(mins =>
                  coalesce((rest.settings -> 'online_booking' ->> 'pending_hold_minutes')::int, 20))))
       and x.starts_at >= r.starts_at - interval '15 minutes' and x.starts_at < r.starts_at + interval '15 minutes';
    if v_cap is not null and v_covers + p_new_size > v_cap then v_reasons := array_append(v_reasons, 'over_pacing'); end if;
  end if;
  select sum(tb.seats_max) into v_seats from public.reservation_tables rt join public.tables tb on tb.id = rt.table_id
   where rt.reservation_id = r.id and rt.is_active;
  if v_seats is not null and p_new_size > v_seats then v_reasons := array_append(v_reasons, 'over_seats'); end if;

  if cardinality(v_reasons) > 0 then
    if p_approval_code is null then
      return jsonb_build_object('result', 'approval_required', 'reasons', to_jsonb(v_reasons), 'new_size', p_new_size);
    end if;
    if exists (select 1 from public.approval_failures
                where reservation_id = r.id and created_at > now() - interval '15 minutes'
                having count(*) >= 5) then
      return jsonb_build_object('result', 'approval_locked');
    end if;
    -- M-3: the hash covers reservation + new size, so a code works only for the change it approved.
    select * into a from public.manager_approvals
     where reservation_id = r.id and action = 'party_size' and used_at is null and expires_at > now()
       and code_hash = sha256(convert_to(r.id::text || ':' || p_new_size || ':' || p_approval_code, 'UTF8'))
     order by created_at desc limit 1 for update;
    if a.id is null then
      return app.approval_fail(r, case when exists (
        select 1 from public.manager_approvals m where m.reservation_id = r.id and m.used_at is null
           and m.expires_at > now() and m.new_size <> p_new_size) then 'wrong_change' else 'invalid_or_expired' end);
    end if;
    if a.granted_by = v_actor then return app.approval_fail(r, 'self_approval'); end if;
    if not app.is_manager_user(a.granted_by, r.restaurant_id) then return app.approval_fail(r, 'not_manager'); end if;
    update public.manager_approvals set used_at = now(), used_by = v_actor where id = a.id;
    v_approver := a.granted_by;
  end if;

  if d.id is not null and d.model = 'per_cover' and d.status in ('required','collected') then
    v_delta := (p_new_size - v_old) * d.unit_amount;
    v_action := case when d.status = 'required' then 'requote'
                     when v_delta > 0 then 'topup_due' else 'refund_review' end;
  end if;

  update public.reservations set party_size = p_new_size where id = r.id;
  insert into public.party_size_changes (reservation_id, restaurant_id, old_size, new_size, channel, reason_code, note,
                                         actor, approver, approval_reasons, deposit_delta, deposit_action)
  values (r.id, r.restaurant_id, v_old, p_new_size, p_channel, p_reason_code, nullif(btrim(p_note), ''),
          v_actor, v_approver, v_reasons, v_delta, v_action);
  return jsonb_build_object('result', 'changed', 'old_size', v_old, 'new_size', p_new_size,
                            'approval_reasons', to_jsonb(v_reasons), 'approved_by', v_approver,
                            'deposit_action', v_action, 'deposit_delta', v_delta);
end $$;

-- ---------------------------------------------------------------------------
-- L-3: precise failure reasons, 90-day retention
-- ---------------------------------------------------------------------------
alter table public.checkin_attempts drop constraint if exists checkin_attempts_result_check;
alter table public.checkin_attempts add constraint checkin_attempts_result_check check (result in
  ('not_found','wrong_restaurant','revoked','expired','over_party','wrong_day','not_confirmed','completed','idempotency_conflict'));

create or replace function app.check_in(p_restaurant_id uuid, p_token text, p_count int, p_key text, p_device text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; v_hash bytea := app.token_hash(p_token);
        v_prev public.reservation_arrivals; v_state text; v_any public.reservation_guest_tokens;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  perform app.rate_limit('checkin:' || coalesce((select auth.uid())::text, 'service'), 30, interval '1 minute');

  select * into t from public.reservation_guest_tokens
   where token_hash = v_hash and expires_at > now() and restaurant_id = p_restaurant_id
     and (revoked_at is null or revoke_reason in ('arrived','completed'));
  if t.token_hash is null then
    -- The client always sees not_found; the log keeps the real reason.
    select * into v_any from public.reservation_guest_tokens where token_hash = v_hash;
    perform app.checkin_fail(p_restaurant_id,
      case when v_any.token_hash is null then 'not_found'
           when v_any.restaurant_id <> p_restaurant_id then 'wrong_restaurant'
           when v_any.revoked_at is not null then 'revoked'
           else 'expired' end,
      p_device, v_hash, case when v_any.restaurant_id = p_restaurant_id then v_any.reservation_id end);
    return jsonb_build_object('result', 'not_found');
  end if;
  select * into r from public.reservations where id = t.reservation_id for update;
  if r.status in ('cancelled','no_show') then
    perform app.checkin_fail(p_restaurant_id, 'revoked', p_device, v_hash, r.id);
    return jsonb_build_object('result', 'not_found');
  end if;
  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;

  if r.arrived_count = 0 and t.revoked_at is null
     and app.business_date(r.restaurant_id, r.starts_at) <> app.business_date(r.restaurant_id, now()) then
    perform app.checkin_fail(p_restaurant_id, 'wrong_day', p_device, v_hash, r.id);
    return jsonb_build_object('result', 'wrong_day', 'booking_date', app.business_date(r.restaurant_id, r.starts_at));
  end if;

  v_state := app.checkin_state(r);
  if p_count is null then
    return app.checkin_payload(r, v_state);
  end if;

  select * into v_prev from public.reservation_arrivals where reservation_id = r.id and idempotency_key = p_key;
  if v_prev.id is not null then
    if v_prev.delta <> p_count then
      return app.checkin_fail(p_restaurant_id, 'idempotency_conflict', p_device, v_hash, r.id);
    end if;
    return app.checkin_payload(r, app.checkin_state(r));
  end if;
  if v_state in ('not_confirmed','completed') then
    return app.checkin_fail(p_restaurant_id, v_state, p_device, v_hash, r.id);
  end if;
  if p_count < 1 or r.arrived_count + p_count > r.party_size then
    perform app.checkin_fail(p_restaurant_id, 'over_party', p_device, v_hash, r.id);
    return app.checkin_payload(r, 'over_party');
  end if;

  perform set_config('app.arrival_method', 'qr', true);
  perform set_config('app.arrival_key', p_key, true);
  perform set_config('app.arrival_device', coalesce(left(p_device, 64), ''), true);
  perform set_config('app.arrival_token', left(encode(v_hash, 'hex'), 8), true);
  update public.reservations set arrived_count = arrived_count + p_count where id = r.id returning * into r;
  perform set_config('app.arrival_device', '', true);
  return app.checkin_payload(r, case when r.arrived_count >= r.party_size then 'arrived' else 'partial' end);
end $$;

-- Append-only except the 90-day purge (owner-run only).
create or replace function app.checkin_attempts_protect() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'DELETE' and old.created_at < now() - interval '90 days'
     and current_user::text not in ('authenticated','anon','service_role') then
    return old;
  end if;
  raise exception 'checkin_attempts is append-only' using errcode = '42501';
end $$;
drop trigger if exists checkin_attempts_append_only on public.checkin_attempts;
create trigger checkin_attempts_append_only before update or delete on public.checkin_attempts
  for each row execute function app.checkin_attempts_protect();

create or replace function app.purge_checkin_attempts() returns int
language sql security definer set search_path = '' as $$
  with d as (delete from public.checkin_attempts where created_at < now() - interval '90 days' returning 1)
  select count(*)::int from d
$$;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_checkin_attempts', '47 3 * * *', 'select app.purge_checkin_attempts()')$q$;
  end if;
end $$;

-- Grants
revoke all on function public.grant_manager_approval(uuid, int), public.change_party_size(uuid, int, text, text, text, text)
  from public, anon;
grant execute on function public.grant_manager_approval(uuid, int), public.change_party_size(uuid, int, text, text, text, text)
  to authenticated, service_role;
revoke all on function app.approval_fail(public.reservations, text), app.check_in(uuid, text, int, text, text),
  app.purge_checkin_attempts(), app.checkin_attempts_protect() from public, anon, authenticated;
grant execute on function app.purge_checkin_attempts() to service_role;

commit;
