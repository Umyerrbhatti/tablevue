-- ============================================================================
-- TableVue · Migration 0007b · Partial arrivals, party-size changes, reservation health notes
-- Target: Supabase, PostgreSQL 15+. Runs after 0007a. Idempotent. ADR-0007 D1–D11.
--
-- D1  reservations.arrived_count (0..party_size) is written only through the arrival path and
--     logged in append-only reservation_arrivals (undo = negative row). Status contract unchanged:
--     'arrived' / 'seated' may now be a partial party. Count >= 1 moves confirmed -> arrived;
--     undo to 0 moves arrived -> confirmed. A status change to arrived/seated with no count
--     recorded means the whole party (logged as method 'status_default').
-- D2  check_in_by_token(restaurant, token)                         = lookup only, changes nothing
--     check_in_by_token(restaurant, token, count, key, device)     = record arrivals
--     record_arrival(reservation, delta, key, device, reason)      = desk path / undo (no QR)
--     Count is always explicit; over-count is rejected; same key + different count -> TV409.
--     Failed attempts are logged in checkin_attempts (no raw IP, 8-char token-hash prefix only).
-- D3  Guest link revoked when fully arrived, completed, cancelled, no_show, un-confirmed or guest
--     erased. A partial party keeps its link through 'seated'. Replaces the 0006.1 rule.
--     A partial party re-scanned after the business-day cutoff is not 'wrong_day'.
-- D4  Guest page after the first arrival: restaurant, date, time and "active" only.
-- D5  change_party_size with reason code and channel, logged in append-only party_size_changes.
--     Manager approval (a one-time code the manager generates in their own session; approver
--     must differ from the actor) is required within N hours of the slot (setting
--     party_change_manager_hours, default 2), after the first arrival, for a decrease while a
--     deposit is collected, and when the new size exceeds slot pacing or table seats.
-- D7  Deposit consequence is recorded (topup_due / refund_review / requote); money moves only
--     through the payments integration.
-- D8  Completion sets no_show_count = party_size - arrived_count; completing with 0 arrivals is
--     refused (use no_show). daily_covers counts actual covers and no-show covers.
-- D9  reservation_health_notes: seat label only, allergen from the catalogue, explicit in-person
--     consent from the person concerned (consents now accept reservation_id + subject_label),
--     staff-only, purged 30 days after the visit (content cleared, tombstone kept).
-- D11 POS covers stay party_size; arrivals do not send POS updates (0006.2 unchanged).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Columns and append-only logs
-- ---------------------------------------------------------------------------
alter table public.reservations add column if not exists arrived_count int not null default 0;
alter table public.reservations add column if not exists no_show_count int;
alter table public.reservations drop constraint if exists res_arrived_count_ok;
alter table public.reservations add constraint res_arrived_count_ok
  check (arrived_count between 0 and party_size and (no_show_count is null or no_show_count between 0 and party_size));

create table if not exists public.reservation_arrivals (
  id               uuid primary key default gen_random_uuid(),
  reservation_id   uuid not null references public.reservations (id) on delete cascade,
  restaurant_id    uuid not null,
  delta            int not null check (delta <> 0),
  before_count     int not null,
  after_count      int not null,
  method           text not null check (method in ('qr','desk','undo','status_default')),
  reason           text check (reason in ('host_error','guest_left','duplicate_scan','other')),
  actor            uuid,
  device_id        text check (length(device_id) <= 64),
  idempotency_key  text check (length(idempotency_key) between 8 and 100),
  token_prefix     text check (token_prefix ~ '^[0-9a-f]{8}$'),
  created_at       timestamptz not null default now(),
  check (method <> 'undo' or (delta < 0 and reason is not null))
);
create unique index if not exists reservation_arrivals_key_uq on public.reservation_arrivals (reservation_id, idempotency_key)
  where idempotency_key is not null;
create index if not exists reservation_arrivals_res_idx on public.reservation_arrivals (reservation_id, created_at);

create table if not exists public.checkin_attempts (
  id             uuid primary key default gen_random_uuid(),
  restaurant_id  uuid not null,
  result         text not null check (result in ('not_found','over_party','wrong_day','not_confirmed','completed','idempotency_conflict')),
  actor          uuid,
  device_id      text check (length(device_id) <= 64),
  token_prefix   text check (token_prefix ~ '^[0-9a-f]{8}$'),
  reservation_id uuid,
  created_at     timestamptz not null default now()
);

create table if not exists public.party_size_changes (
  id                uuid primary key default gen_random_uuid(),
  reservation_id    uuid not null references public.reservations (id) on delete cascade,
  restaurant_id     uuid not null,
  old_size          int not null,
  new_size          int not null,
  channel           text not null check (channel in ('phone','desk','guest_request')),
  reason_code       text not null check (reason_code in ('guests_added','guests_not_coming','guest_request','booking_error','other')),
  note              text check (length(note) <= 200),
  actor             uuid not null,
  approver          uuid,
  approval_reasons  text[] not null default '{}',
  deposit_delta     numeric(10,2),
  deposit_action    text check (deposit_action in ('none','requote','topup_due','refund_review')),
  created_at        timestamptz not null default now(),
  check (approver is null or approver <> actor),
  check (cardinality(approval_reasons) = 0 or approver is not null)
);

create table if not exists public.manager_approvals (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  action          text not null check (action in ('party_size')),
  code_hash       bytea not null,
  granted_by      uuid not null,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null,
  used_at         timestamptz,
  used_by         uuid
);

-- Append-only and TRUNCATE guards; no client DML (writes only through the RPCs below).
do $$ declare t text; begin
  foreach t in array array['reservation_arrivals','checkin_attempts','party_size_changes'] loop
    execute format('drop trigger if exists %I on public.%I', t || '_append_only', t);
    execute format('create trigger %I before update or delete on public.%I for each row execute function app.forbid_change()',
                   t || '_append_only', t);
  end loop;
  foreach t in array array['reservation_arrivals','checkin_attempts','party_size_changes','manager_approvals'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('revoke truncate on public.%I from service_role', t);
    execute format('drop trigger if exists %I on public.%I', t || '_no_truncate', t);
    execute format('create trigger %I before truncate on public.%I for each statement execute function app.forbid_truncate()',
                   t || '_no_truncate', t);
  end loop;
end $$;
grant select on public.reservation_arrivals, public.party_size_changes to authenticated;
drop policy if exists arrivals_select on public.reservation_arrivals;
create policy arrivals_select on public.reservation_arrivals for select to authenticated
  using (app.has_role(restaurant_id, 'host'));
drop policy if exists psc_select on public.party_size_changes;
create policy psc_select on public.party_size_changes for select to authenticated
  using (app.has_role(restaurant_id, 'host'));
-- checkin_attempts and manager_approvals: no policies -> server / RPC only.

-- ---------------------------------------------------------------------------
-- 2. Reservation rules: protected columns, derived status, completion, logging
-- ---------------------------------------------------------------------------
create or replace function app.reservations_arrivals_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_rpc boolean := coalesce(current_setting('app.arrival_rpc', true), '') = 'on';
begin
  if not v_rpc and not app.is_service() then
    if new.arrived_count is distinct from old.arrived_count or new.no_show_count is distinct from old.no_show_count then
      raise exception 'arrived_count is changed only by check-in or record_arrival' using errcode = '42501';
    end if;
    if new.party_size is distinct from old.party_size then
      raise exception 'party size is changed only by change_party_size' using errcode = '42501';
    end if;
  end if;

  -- Status set to arrived/seated with nothing counted = the whole party.
  if new.status in ('arrived','seated') and old.status not in ('arrived','seated') and new.arrived_count = 0 then
    new.arrived_count := new.party_size;
    perform set_config('app.arrival_method', 'status_default', true);
  end if;
  -- Count drives confirmed <-> arrived.
  if new.arrived_count > 0 and new.status = 'confirmed' and old.arrived_count = 0 then
    new.status := 'arrived';
  elsif new.arrived_count = 0 and old.arrived_count > 0 and new.status = 'arrived' then
    new.status := 'confirmed';
  end if;
  -- Completion.
  if new.status = 'completed' and old.status <> 'completed' then
    if new.arrived_count = 0 then
      raise exception 'no arrivals recorded: mark the booking as no_show' using errcode = '22023';
    end if;
    new.no_show_count := new.party_size - new.arrived_count;
  elsif new.status = 'no_show' and old.status <> 'no_show' then
    new.no_show_count := new.party_size - new.arrived_count;
  end if;
  return new;
end $$;
drop trigger if exists reservations_arrivals_before on public.reservations;
create trigger reservations_arrivals_before before update on public.reservations
  for each row execute function app.reservations_arrivals_before();

-- One log row for every change of arrived_count, whoever caused it.
create or replace function app.reservations_arrivals_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_method text := coalesce(nullif(current_setting('app.arrival_method', true), ''), 'desk');
begin
  if new.arrived_count is distinct from old.arrived_count then
    insert into public.reservation_arrivals (reservation_id, restaurant_id, delta, before_count, after_count, method,
                                             reason, actor, device_id, idempotency_key, token_prefix)
    values (new.id, new.restaurant_id, new.arrived_count - old.arrived_count, old.arrived_count, new.arrived_count,
            v_method, nullif(current_setting('app.arrival_reason', true), ''), (select auth.uid()),
            nullif(current_setting('app.arrival_device', true), ''), nullif(current_setting('app.arrival_key', true), ''),
            nullif(current_setting('app.arrival_token', true), ''));
  end if;
  perform set_config('app.arrival_method', '', true);
  perform set_config('app.arrival_reason', '', true);
  perform set_config('app.arrival_key', '', true);
  perform set_config('app.arrival_token', '', true);
  return null;
end $$;
-- No column list: arrived_count is also set by the BEFORE trigger (status_default), and
-- "UPDATE OF col" triggers only see columns named in the statement.
drop trigger if exists reservations_arrivals_log on public.reservations;
create trigger reservations_arrivals_log after update on public.reservations
  for each row execute function app.reservations_arrivals_log();

-- Same reason for the POS sync (0006.2): an arrival can change status without naming it.
drop trigger if exists reservations_pos_sync on public.reservations;
create constraint trigger reservations_pos_sync
  after update on public.reservations
  deferrable initially deferred
  for each row execute function app.reservations_pos_sync();

-- ---------------------------------------------------------------------------
-- 3. Guest link lifetime (replaces the 0006.1 rule)
-- ---------------------------------------------------------------------------
create or replace function app.reservations_guest_tokens_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_reason text;
begin
  if new.status in ('cancelled','no_show','completed') and new.status is distinct from old.status then
    v_reason := new.status;
  elsif new.arrived_count > 0 and new.arrived_count >= new.party_size
        and (old.arrived_count < old.party_size or old.arrived_count = 0) then
    v_reason := 'arrived';
  elsif old.status = 'confirmed' and new.status in ('booked','pending') then
    v_reason := 'unconfirmed';
  elsif old.guest_id is not null and new.guest_id is null then
    v_reason := 'guest_erased';
  end if;
  if v_reason is not null then
    update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = v_reason
     where reservation_id = new.id and revoked_at is null;
  elsif new.ends_at is distinct from old.ends_at then
    update public.reservation_guest_tokens set expires_at = new.ends_at + app.guest_link_ttl(new.restaurant_id)
     where reservation_id = new.id and revoked_at is null;
  end if;
  return null;
end $$;
drop trigger if exists reservations_guest_tokens_sync on public.reservations;
create trigger reservations_guest_tokens_sync
  after update on public.reservations
  for each row execute function app.reservations_guest_tokens_sync();

-- ---------------------------------------------------------------------------
-- 4. Check-in
-- ---------------------------------------------------------------------------
create or replace function app.checkin_state(r public.reservations) returns text
language sql stable set search_path = '' as $$
  select case
    when r.status in ('pending','booked') then 'not_confirmed'
    when r.status = 'completed' then 'completed'
    when r.arrived_count >= r.party_size and r.status = 'seated' then 'seated'
    when r.arrived_count >= r.party_size then 'already_arrived'
    when r.arrived_count > 0 then 'partial'
    else 'ready' end
$$;

create or replace function app.checkin_payload(r public.reservations, p_result text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'result', p_result, 'reservation_id', r.id,
    'guest_first', (select split_part(g.full_name, ' ', 1) from public.guests g where g.id = r.guest_id),
    'party_size', r.party_size, 'arrived_count', r.arrived_count,
    'remaining', greatest(r.party_size - r.arrived_count, 0),
    'tables', coalesce((select to_jsonb(array_agg(tb.label order by tb.label))
                          from public.reservation_tables rt join public.tables tb on tb.id = rt.table_id
                         where rt.reservation_id = r.id and rt.is_active), '[]'::jsonb))
$$;

create or replace function app.checkin_fail(p_restaurant uuid, p_result text, p_device text, p_hash bytea, p_res uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  insert into public.checkin_attempts (restaurant_id, result, actor, device_id, token_prefix, reservation_id)
  values (p_restaurant, p_result, (select auth.uid()), left(p_device, 64),
          case when p_hash is not null then left(encode(p_hash, 'hex'), 8) end, p_res);
  return jsonb_build_object('result', p_result);
end $$;

-- Shared body. p_count null = lookup.
create or replace function app.check_in(p_restaurant_id uuid, p_token text, p_count int, p_key text, p_device text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; v_hash bytea := app.token_hash(p_token);
        v_prev public.reservation_arrivals; v_state text;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  perform app.rate_limit('checkin:' || coalesce((select auth.uid())::text, 'service'), 30, interval '1 minute');

  select * into t from public.reservation_guest_tokens
   where token_hash = v_hash and expires_at > now() and restaurant_id = p_restaurant_id
     and (revoked_at is null or revoke_reason in ('arrived','completed'));
  if t.token_hash is null then
    return app.checkin_fail(p_restaurant_id, 'not_found', p_device, v_hash, null);
  end if;
  select * into r from public.reservations where id = t.reservation_id for update;
  if r.status in ('cancelled','no_show') then
    return app.checkin_fail(p_restaurant_id, 'not_found', p_device, v_hash, r.id);
  end if;
  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;

  -- Only a first arrival is tied to the booking's business date.
  if r.arrived_count = 0 and t.revoked_at is null
     and app.business_date(r.restaurant_id, r.starts_at) <> app.business_date(r.restaurant_id, now()) then
    perform app.checkin_fail(p_restaurant_id, 'wrong_day', p_device, v_hash, r.id);
    return jsonb_build_object('result', 'wrong_day', 'booking_date', app.business_date(r.restaurant_id, r.starts_at));
  end if;

  v_state := app.checkin_state(r);
  if p_count is null then
    return app.checkin_payload(r, v_state);                 -- lookup: nothing changes
  end if;

  -- Replay of the same confirm.
  select * into v_prev from public.reservation_arrivals where reservation_id = r.id and idempotency_key = p_key;
  if v_prev.id is not null then
    if v_prev.delta <> p_count then
      -- Returned, not raised, so the failed attempt stays in checkin_attempts.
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

  perform set_config('app.arrival_rpc', 'on', true);
  perform set_config('app.arrival_method', 'qr', true);
  perform set_config('app.arrival_key', p_key, true);
  perform set_config('app.arrival_device', coalesce(left(p_device, 64), ''), true);
  perform set_config('app.arrival_token', left(encode(v_hash, 'hex'), 8), true);
  update public.reservations set arrived_count = arrived_count + p_count where id = r.id returning * into r;
  perform set_config('app.arrival_rpc', '', true);
  perform set_config('app.arrival_device', '', true);
  return app.checkin_payload(r, case when r.arrived_count >= r.party_size then 'arrived' else 'partial' end);
end $$;

-- Lookup (scan): shows the party and how many are still expected. Never changes anything.
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text)
returns jsonb language sql security definer set search_path = '' as $$
  select app.check_in(p_restaurant_id, p_token, null, null, null)
$$;

-- Confirm: the host states how many guests are arriving now.
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text, p_count int,
                                                    p_idempotency_key text, p_device_id text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_count is null or p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'count and idempotency key are required' using errcode = '22023';
  end if;
  return app.check_in(p_restaurant_id, p_token, p_count, p_idempotency_key, p_device_id);
end $$;

-- Desk path (no QR) and undo. p_delta > 0 adds arrivals, < 0 undoes them (reason required).
create or replace function public.record_arrival(p_reservation_id uuid, p_delta int, p_idempotency_key text,
                                                 p_device_id text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_prev public.reservation_arrivals;
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if p_delta is null or p_delta = 0 or p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'delta and idempotency key are required' using errcode = '22023';
  end if;
  select * into v_prev from public.reservation_arrivals where reservation_id = r.id and idempotency_key = p_idempotency_key;
  if v_prev.id is not null then
    if v_prev.delta <> p_delta then raise exception 'idempotency_conflict' using errcode = 'TV409'; end if;
    return app.checkin_payload(r, app.checkin_state(r));
  end if;
  if r.status not in ('confirmed','arrived','seated') then
    raise exception 'not_checkin_status' using errcode = '22023';
  end if;
  if p_delta < 0 and p_reason is null then
    raise exception 'reason required to undo an arrival' using errcode = '22023';
  end if;
  if r.arrived_count + p_delta < 0 or r.arrived_count + p_delta > r.party_size then
    raise exception 'over_party' using errcode = '22023';
  end if;
  perform set_config('app.arrival_rpc', 'on', true);
  perform set_config('app.arrival_method', case when p_delta < 0 then 'undo' else 'desk' end, true);
  perform set_config('app.arrival_reason', coalesce(p_reason, ''), true);
  perform set_config('app.arrival_key', p_idempotency_key, true);
  perform set_config('app.arrival_device', coalesce(left(p_device_id, 64), ''), true);
  update public.reservations set arrived_count = arrived_count + p_delta where id = r.id returning * into r;
  perform set_config('app.arrival_rpc', '', true);
  perform set_config('app.arrival_device', '', true);
  return app.checkin_payload(r, app.checkin_state(r));
end $$;

-- ---------------------------------------------------------------------------
-- 5. Guest page: reduced once anyone has arrived
-- ---------------------------------------------------------------------------
create or replace function public.get_guest_reservation(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; rest public.restaurants;
        d public.deposits; v_terms text; v_local timestamp; v_first text; v_rest jsonb;
begin
  select * into t from public.reservation_guest_tokens
   where token_hash = app.token_hash(p_token) and revoked_at is null and expires_at > now();
  if t.token_hash is null then return null; end if;
  select * into r from public.reservations where id = t.reservation_id;
  if r.status in ('cancelled','no_show') then return null; end if;
  select * into rest from public.restaurants where id = r.restaurant_id;
  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;
  v_local := r.starts_at at time zone rest.timezone;
  v_rest := jsonb_build_object('name', rest.name,
                               'address', rest.settings -> 'public' ->> 'address',
                               'phone', rest.settings -> 'public' ->> 'phone',
                               'maps_query', rest.settings -> 'public' ->> 'maps_query');
  if r.arrived_count > 0 then
    -- A forwarded link must not reveal that the party is at the venue (ADR-0007 D4).
    return jsonb_build_object('state', 'active', 'date', to_char(v_local, 'YYYY-MM-DD'),
                              'time', to_char(v_local, 'HH24:MI'), 'restaurant', v_rest);
  end if;
  select * into d from public.deposits where reservation_id = r.id order by created_at desc limit 1;
  if d.terms_version is not null then
    select terms_text into v_terms from public.deposit_terms_versions
     where policy_id = d.terms_policy_id and version = d.terms_version;
  end if;
  select split_part(g.full_name, ' ', 1) into v_first from public.guests g where g.id = r.guest_id;
  return jsonb_build_object(
    'ref', r.confirmation_code,
    'status', r.status,
    'guest_first', v_first,
    'date', to_char(v_local, 'YYYY-MM-DD'),
    'time', to_char(v_local, 'HH24:MI'),
    'duration_min', (extract(epoch from (r.ends_at - r.starts_at)) / 60)::int,
    'covers', r.party_size,
    'restaurant', v_rest,
    'terms', case when v_terms is null then null else jsonb_build_object(
               'version', d.terms_version, 'text', v_terms,
               'accepted', d.terms_accepted, 'accepted_at', d.terms_accepted_at) end,
    'deposit', case when d.id is null or d.amount = 0 then null
                    else jsonb_build_object('amount', d.amount, 'currency', d.currency, 'status', d.status) end);
end $$;

-- ---------------------------------------------------------------------------
-- 6. Party size changes with manager approval
-- ---------------------------------------------------------------------------
create or replace function app.is_manager_user(p_user uuid, p_restaurant uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_profiles s join public.restaurants r on r.org_id = s.org_id
                  where s.user_id = p_user and s.is_active and s.org_role = 'owner' and r.id = p_restaurant)
      or exists (select 1 from public.staff_restaurant_access a join public.staff_profiles s on s.id = a.staff_id
                  where s.user_id = p_user and s.is_active and a.restaurant_id = p_restaurant and a.role = 'manager')
$$;

-- The manager generates a one-time code in their own signed-in session (5 minutes, single use).
create or replace function public.grant_manager_approval(p_reservation_id uuid, p_action text default 'party_size')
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
  v_code := lpad((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint % 1000000)::text, 6, '0');
  insert into public.manager_approvals (restaurant_id, reservation_id, action, code_hash, granted_by, expires_at)
  values (r.restaurant_id, r.id, p_action, sha256(convert_to(r.id::text || ':' || v_code, 'UTF8')),
          (select auth.uid()), now() + interval '5 minutes');
  return jsonb_build_object('code', v_code, 'expires_in_seconds', 300);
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

  -- When a manager is needed (computed here, never trusted from the client).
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
      return jsonb_build_object('result', 'approval_required', 'reasons', to_jsonb(v_reasons));
    end if;
    select * into a from public.manager_approvals
     where reservation_id = r.id and action = 'party_size' and used_at is null and expires_at > now()
       and code_hash = sha256(convert_to(r.id::text || ':' || p_approval_code, 'UTF8'))
     order by created_at desc limit 1 for update;
    if a.id is null then raise exception 'approval code invalid or expired' using errcode = '42501'; end if;
    if a.granted_by = v_actor then raise exception 'self_approval_not_allowed' using errcode = '42501'; end if;
    if not app.is_manager_user(a.granted_by, r.restaurant_id) then
      raise exception 'approver is no longer a manager' using errcode = '42501';
    end if;
    update public.manager_approvals set used_at = now(), used_by = v_actor where id = a.id;
    v_approver := a.granted_by;
  end if;

  -- Deposit consequence (money moves only through the payments integration).
  if d.id is not null and d.model = 'per_cover' and d.status in ('required','collected') then
    v_delta := (p_new_size - v_old) * d.unit_amount;
    v_action := case when d.status = 'required' then 'requote'
                     when v_delta > 0 then 'topup_due' else 'refund_review' end;
  end if;

  perform set_config('app.arrival_rpc', 'on', true);
  update public.reservations set party_size = p_new_size where id = r.id;
  perform set_config('app.arrival_rpc', '', true);
  insert into public.party_size_changes (reservation_id, restaurant_id, old_size, new_size, channel, reason_code, note,
                                         actor, approver, approval_reasons, deposit_delta, deposit_action)
  values (r.id, r.restaurant_id, v_old, p_new_size, p_channel, p_reason_code, nullif(btrim(p_note), ''),
          v_actor, v_approver, v_reasons, v_delta, v_action);
  return jsonb_build_object('result', 'changed', 'old_size', v_old, 'new_size', p_new_size,
                            'approval_reasons', to_jsonb(v_reasons), 'approved_by', v_approver,
                            'deposit_action', v_action, 'deposit_delta', v_delta);
end $$;

-- ---------------------------------------------------------------------------
-- 7. Reservation health notes (companions without a profile) + reservation-scoped consent
-- ---------------------------------------------------------------------------
alter table public.consents alter column guest_id drop not null;
alter table public.consents add column if not exists reservation_id uuid references public.reservations (id) on delete cascade;
alter table public.consents add column if not exists subject_label text;
alter table public.consents drop constraint if exists consents_subject_ok;
alter table public.consents add constraint consents_subject_ok check (
  (guest_id is not null and reservation_id is null and subject_label is null)
  or (guest_id is null and reservation_id is not null and subject_label ~ '^(Guest|Seat|Child) [0-9]{1,2}$'));

create or replace function app.consents_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.guest_id is not null then
    select g.org_id into strict new.org_id from public.guests g where g.id = new.guest_id;
  else
    select r.org_id into strict new.org_id from public.reservations r where r.id = new.reservation_id;
  end if;
  return new;
end $$;

create table if not exists public.reservation_health_notes (
  id              uuid primary key default gen_random_uuid(),
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  restaurant_id   uuid not null,
  seat_label      text not null check (seat_label ~ '^(Guest|Seat|Child) [0-9]{1,2}$'),
  allergen_code   text references public.allergen_catalog (code),
  severity        text check (severity in ('mild','moderate','severe','anaphylaxis')),
  epipen          boolean,
  note            text check (length(note) <= 140),
  consent_id      uuid not null references public.consents (id),
  created_by      uuid,
  created_at      timestamptz not null default now(),
  purged_at       timestamptz,
  check (purged_at is not null or (allergen_code is not null and severity is not null))
);
create index if not exists health_notes_res_idx on public.reservation_health_notes (reservation_id);
alter table public.reservation_health_notes enable row level security;
revoke all on public.reservation_health_notes from anon, authenticated;
revoke truncate on public.reservation_health_notes from service_role;
grant select on public.reservation_health_notes to authenticated;
drop policy if exists health_notes_select on public.reservation_health_notes;
create policy health_notes_select on public.reservation_health_notes for select to authenticated
  using (app.has_role(restaurant_id, 'host'));
drop trigger if exists reservation_health_notes_no_truncate on public.reservation_health_notes;
create trigger reservation_health_notes_no_truncate before truncate on public.reservation_health_notes
  for each statement execute function app.forbid_truncate();

-- Content can only be cleared by the purge; nothing else edits or deletes a note.
create or replace function app.health_notes_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if pg_trigger_depth() > 1 then return old; end if;
    raise exception 'health notes are purged, not deleted' using errcode = '42501';
  end if;
  if coalesce(current_setting('app.health_purge', true), '') <> 'on' then
    raise exception 'health notes are immutable' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists health_notes_protect on public.reservation_health_notes;
create trigger health_notes_protect before update or delete on public.reservation_health_notes
  for each row execute function app.health_notes_protect();
-- Audit without health content: who, which booking, which seat, created or purged.
create or replace function app.health_notes_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  select r.org_id, new.restaurant_id, 'reservation_health_notes', new.id::text, tg_op,
         jsonb_build_object('reservation_id', new.reservation_id, 'seat_label', new.seat_label,
                            'purged', new.purged_at is not null),
         (select auth.uid())
    from public.reservations r where r.id = new.reservation_id;
  return null;
end $$;
drop trigger if exists health_notes_audit on public.reservation_health_notes;
create trigger health_notes_audit after insert or update on public.reservation_health_notes
  for each row execute function app.health_notes_audit();

-- p_consent_source must be the person concerned, in person (lead-booker consent is an open legal item).
create or replace function public.add_health_note(
  p_reservation_id uuid, p_seat_label text, p_allergen_code text, p_severity text,
  p_epipen boolean, p_note text, p_consent_source text, p_wording_version text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_consent uuid; v_id uuid;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status in ('completed','cancelled','no_show') then
    raise exception 'booking is closed' using errcode = '22023';
  end if;
  if coalesce(p_consent_source, '') <> 'in_person' then
    raise exception 'consent must be given in person by the guest concerned' using errcode = '22023';
  end if;
  if coalesce(btrim(p_wording_version), '') = '' then
    raise exception 'consent wording version required' using errcode = '22023';
  end if;
  insert into public.consents (guest_id, reservation_id, subject_label, purpose, granted, source, evidence)
  values (null, r.id, p_seat_label, 'health_data_allergy', true, 'in_person', 'wording ' || p_wording_version)
  returning id into v_consent;
  insert into public.reservation_health_notes (reservation_id, restaurant_id, seat_label, allergen_code, severity,
                                               epipen, note, consent_id, created_by)
  values (r.id, r.restaurant_id, p_seat_label, p_allergen_code, p_severity, p_epipen,
          nullif(btrim(p_note), ''), v_consent, (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function app.purge_health_notes() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform set_config('app.health_purge', 'on', true);
  update public.reservation_health_notes h
     set allergen_code = null, severity = null, epipen = null, note = null, purged_at = now()
    from public.reservations r
   where r.id = h.reservation_id and h.purged_at is null and r.ends_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  perform set_config('app.health_purge', '', true);
  return v_n;
end $$;

-- ---------------------------------------------------------------------------
-- 8. Covers: actual and no-show
-- ---------------------------------------------------------------------------
alter table public.daily_covers add column if not exists no_show_covers int not null default 0;

create or replace function public.refresh_daily_covers(p_restaurant_id uuid, p_business_date date)
returns int language plpgsql security definer set search_path = '' as $$
declare v_tz text; v_cut int; v_rows int;
begin
  select timezone, (settings ->> 'business_day_cutoff_hour')::int into strict v_tz, v_cut
    from public.restaurants where id = p_restaurant_id;
  delete from public.daily_covers where restaurant_id = p_restaurant_id and business_date = p_business_date;
  insert into public.daily_covers (restaurant_id, service_period_id, business_date, reservations, booked_covers,
                                   seated_covers, completed_covers, no_shows, no_show_covers, cancellations, refreshed_at)
  select r.restaurant_id, r.service_period_id, p_business_date,
         count(*) filter (where r.status not in ('cancelled','no_show')),
         coalesce(sum(r.party_size) filter (where r.status not in ('cancelled','no_show')), 0),
         coalesce(sum(r.arrived_count) filter (where r.status = 'seated'), 0),
         coalesce(sum(r.arrived_count) filter (where r.status = 'completed'), 0),
         count(*) filter (where r.status = 'no_show'),
         coalesce(sum(r.no_show_count) filter (where r.status in ('completed','no_show')), 0),
         count(*) filter (where r.status = 'cancelled'),
         now()
    from public.reservations r
   where r.restaurant_id = p_restaurant_id and r.service_period_id is not null
     and r.starts_at >= (p_business_date::timestamp - interval '1 day') at time zone v_tz
     and r.starts_at <  (p_business_date::timestamp + interval '2 days') at time zone v_tz
     and app.business_date_at(r.starts_at, v_tz, v_cut) = p_business_date
   group by r.restaurant_id, r.service_period_id;
  get diagnostics v_rows = row_count;
  return v_rows;
end $$;

-- ---------------------------------------------------------------------------
-- 9. Grants
-- ---------------------------------------------------------------------------
revoke all on function public.check_in_by_token(uuid, text),
  public.check_in_by_token(uuid, text, int, text, text),
  public.record_arrival(uuid, int, text, text, text),
  public.grant_manager_approval(uuid, text),
  public.change_party_size(uuid, int, text, text, text, text),
  public.add_health_note(uuid, text, text, text, boolean, text, text, text)
  from public, anon;
grant execute on function public.check_in_by_token(uuid, text),
  public.check_in_by_token(uuid, text, int, text, text),
  public.record_arrival(uuid, int, text, text, text),
  public.grant_manager_approval(uuid, text),
  public.change_party_size(uuid, int, text, text, text, text),
  public.add_health_note(uuid, text, text, text, boolean, text, text, text)
  to authenticated, service_role;
revoke all on function app.check_in(uuid, text, int, text, text), app.checkin_fail(uuid, text, text, bytea, uuid),
  app.health_notes_audit(),
  app.purge_health_notes(), app.is_manager_user(uuid, uuid)
  from public, anon, authenticated;
grant execute on function app.purge_health_notes() to service_role;
revoke all on function public.refresh_daily_covers(uuid, date) from public, anon, authenticated;
grant execute on function public.refresh_daily_covers(uuid, date) to service_role;

commit;
