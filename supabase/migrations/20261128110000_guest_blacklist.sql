-- ============================================================================
-- TableVue · Migration 0007m · Guest blacklist after 3 strikes in a row
-- Runs after 0007l. Idempotent.
-- !! LEGAL-BLOCKED: an automatic block is an automated decision about a person (PDPL).
-- !! MUST NOT GO LIVE until legal signs off the rule, the guest-facing wording and the
-- !! right to contest.
-- Decisions (Umair, 28 Nov 2026):
--   B1 A strike is a no_show, or a cancellation the GUEST initiated
--      (reservations.cancelled_by = 'guest'). Restaurant-side or unrecorded cancellations
--      do not count.
--   B2 Group-wide: strikes and blocks are per guest (guests are org-level).
--   B3 Managers and owners can unblock; hosts cannot. Every unblock is audited with a reason
--      code; refused attempts are logged too.
--   B4 Phone and walk-in bookings stay allowed; staff see a warning (guest_block_status).
--      Online requests matching a blocked guest get a neutral "please call" refusal, and a
--      host cannot link a web request to a blocked guest.
--   B5 All streaks start at zero on deploy: only events recorded after this migration count.
-- Streak rule: 3 strikes in a row -> blocked. Any arrived/seated/completed booking resets the
-- streak (a partial no-show is completed with arrivals, so it resets). After an unblock the
-- streak restarts from zero. P-7 (Rami QA): correcting a mistaken strike reverses it and lifts an
-- automatic block that no longer has 3 strikes; the remaining strikes keep counting.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Who cancelled (B1)
-- ---------------------------------------------------------------------------
alter table public.reservations add column if not exists cancelled_by text;
alter table public.reservations drop constraint if exists reservations_cancelled_by_check;
alter table public.reservations add constraint reservations_cancelled_by_check
  check (cancelled_by is null or (cancelled_by in ('guest','restaurant') and status = 'cancelled'));

-- Reviewed code column on an audited table (0007g guard): an enum, not free text.
create or replace function app.audit_text_allowlist() returns text[]
language sql immutable set search_path = '' as $$
  select array[
    'deposit_policies.currency','deposit_policies.model','deposit_policies.terms_text',
    'deposits.currency','deposits.external_ref','deposits.method','deposits.model','deposits.status',
    'guest_allergens.source','guest_tags.source','reservation_tags.source',
    'invoices.invoice_hash','invoices.invoice_type','invoices.previous_hash','invoices.qr_payload','invoices.zatca_status',
    'reservations.cancelled_by',
    'reservations.confirmation_code','reservations.source','reservations.status',
    'restaurants.booking_slug','restaurants.cr_number','restaurants.name','restaurants.settings',
    'restaurants.slug','restaurants.timezone','restaurants.vat_number',
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key']
$$;
revoke all on function app.audit_text_allowlist() from public, anon;

-- ---------------------------------------------------------------------------
-- 2. Attendance events (B5: only events from now on) and blocks
-- ---------------------------------------------------------------------------
create table if not exists public.guest_attendance_events (
  id              bigint generated always as identity primary key,
  org_id          uuid not null,
  guest_id        uuid not null,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  kind            text not null check (kind in ('strike','visit')),
  at              timestamptz not null default now(),
  unique (reservation_id, kind),
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete cascade
);
create index if not exists guest_attendance_events_guest_idx on public.guest_attendance_events (guest_id, at);

create table if not exists public.guest_blocks (
  id              bigint generated always as identity primary key,
  org_id          uuid not null,
  guest_id        uuid not null,
  action          text not null check (action in ('blocked','unblocked')),
  reason_code     text not null check (reason_code in
                    ('auto_streak_3','auto_strike_reversed','guest_contacted','staff_error','manager_discretion')),
  actor_user_id   uuid,               -- null = system (auto block only)
  at              timestamptz not null default now(),
  check ((action = 'blocked' and reason_code = 'auto_streak_3' and actor_user_id is null)
         or (action = 'unblocked' and reason_code = 'auto_strike_reversed' and actor_user_id is null)
         or (action = 'unblocked' and reason_code in ('guest_contacted','staff_error','manager_discretion')
             and actor_user_id is not null)),
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete cascade
);
-- P-7: re-assert the checks on an existing table (system reversal of an automatic block).
alter table public.guest_blocks drop constraint if exists guest_blocks_reason_code_check;
alter table public.guest_blocks add constraint guest_blocks_reason_code_check check (reason_code in
  ('auto_streak_3','auto_strike_reversed','guest_contacted','staff_error','manager_discretion'));
alter table public.guest_blocks drop constraint if exists guest_blocks_check;
alter table public.guest_blocks add constraint guest_blocks_check check (
  (action = 'blocked' and reason_code = 'auto_streak_3' and actor_user_id is null)
  or (action = 'unblocked' and reason_code = 'auto_strike_reversed' and actor_user_id is null)
  or (action = 'unblocked' and reason_code in ('guest_contacted','staff_error','manager_discretion')
      and actor_user_id is not null));
create index if not exists guest_blocks_guest_idx on public.guest_blocks (guest_id, at desc);

alter table public.guest_attendance_events enable row level security;
alter table public.guest_blocks enable row level security;
revoke all on public.guest_attendance_events, public.guest_blocks from public, anon, authenticated;
revoke truncate, update, delete on public.guest_attendance_events, public.guest_blocks from service_role;
drop trigger if exists guest_blocks_append_only on public.guest_blocks;
create trigger guest_blocks_append_only before update on public.guest_blocks
  for each row execute function app.forbid_change();
drop trigger if exists guest_blocks_no_truncate on public.guest_blocks;
create trigger guest_blocks_no_truncate before truncate on public.guest_blocks
  for each statement execute function app.forbid_truncate();

-- ---------------------------------------------------------------------------
-- 3. Helpers
-- ---------------------------------------------------------------------------
create or replace function app.guest_is_blocked(p_guest uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select b.action = 'blocked' from public.guest_blocks b
                    where b.guest_id = p_guest order by b.at desc, b.id desc limit 1), false)
$$;

-- Strikes since the later of the last visit and the last MANUAL unblock (a system reversal,
-- P-7, does not reset the streak: the remaining strikes still count).
create or replace function app.guest_strike_streak(p_guest uuid) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.guest_attendance_events e
   where e.guest_id = p_guest and e.kind = 'strike'
     and e.id > coalesce((select max(v.id) from public.guest_attendance_events v
                           where v.guest_id = p_guest and v.kind = 'visit'), 0)
     and e.at > coalesce((select max(b.at) from public.guest_blocks b
                           where b.guest_id = p_guest and b.action = 'unblocked'
                             and b.actor_user_id is not null), '-infinity'::timestamptz)
$$;

-- ---------------------------------------------------------------------------
-- 4. Record events on status changes; auto-block at 3
-- ---------------------------------------------------------------------------
create or replace function app.reservations_attendance() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_kind text; v_was_strike boolean; v_n int;
begin
  if new.guest_id is null
     or (new.status is not distinct from old.status and new.cancelled_by is not distinct from old.cancelled_by) then
    return null;
  end if;
  -- P-7: a status correction away from a strike reverses that strike.
  v_was_strike := old.status = 'no_show' or (old.status = 'cancelled' and old.cancelled_by = 'guest');
  if v_was_strike and not (new.status = 'no_show' or (new.status = 'cancelled' and new.cancelled_by = 'guest')) then
    delete from public.guest_attendance_events where reservation_id = new.id and kind = 'strike';
    get diagnostics v_n = row_count;
    -- Lift an automatic block that no longer has three strikes. A manual decision is never overridden:
    -- only a block whose latest entry is the system's auto_streak_3 is lifted.
    if v_n > 0 and app.guest_is_blocked(new.guest_id) and app.guest_strike_streak(new.guest_id) < 3
       and exists (select 1 from public.guest_blocks b where b.guest_id = new.guest_id
                    and b.id = (select max(id) from public.guest_blocks where guest_id = new.guest_id)
                    and b.reason_code = 'auto_streak_3') then
      insert into public.guest_blocks (org_id, guest_id, action, reason_code, actor_user_id)
      values (new.org_id, new.guest_id, 'unblocked', 'auto_strike_reversed', null);
      insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
      values (new.org_id, new.restaurant_id, 'guest_blocks', new.guest_id::text, 'INSERT',
              jsonb_build_object('action', 'unblocked', 'reason_code', 'auto_strike_reversed',
                                 'corrected_reservation', new.id), (select auth.uid()));
    end if;
  end if;
  v_kind := case when new.status in ('arrived','seated','completed') then 'visit'
                 when new.status = 'no_show' then 'strike'
                 when new.status = 'cancelled' and new.cancelled_by = 'guest' then 'strike'
            end;
  if v_kind is null then return null; end if;
  insert into public.guest_attendance_events (org_id, guest_id, reservation_id, kind)
  values (new.org_id, new.guest_id, new.id, v_kind) on conflict (reservation_id, kind) do nothing;
  if v_kind = 'strike' and not app.guest_is_blocked(new.guest_id)
     and app.guest_strike_streak(new.guest_id) >= 3 then
    insert into public.guest_blocks (org_id, guest_id, action, reason_code, actor_user_id)
    values (new.org_id, new.guest_id, 'blocked', 'auto_streak_3', null);
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (new.org_id, new.restaurant_id, 'guest_blocks', new.guest_id::text, 'INSERT',
            jsonb_build_object('action', 'blocked', 'reason_code', 'auto_streak_3', 'trigger_reservation', new.id),
            null);
  end if;
  return null;
end $$;
drop trigger if exists reservations_attendance on public.reservations;
create trigger reservations_attendance after update of status, cancelled_by on public.reservations
  for each row execute function app.reservations_attendance();

-- ---------------------------------------------------------------------------
-- 5. Unblock (B3): managers and owners only; audited; refusals logged
-- ---------------------------------------------------------------------------
create or replace function public.unblock_guest(p_guest_id uuid, p_reason_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_ok boolean;
begin
  select org_id into v_org from public.guests where id = p_guest_id;
  v_ok := v_org is not null and (
            v_org in (select app.owned_org_ids())
            or exists (select 1 from public.guest_restaurant_links l
                        where l.guest_id = p_guest_id
                          and l.restaurant_id in (select app.accessible_restaurant_ids('manager'))));
  if not v_ok then
    insert into public.audit_log (org_id, table_name, row_key, action, changes, actor_user_id)
    values (v_org, 'guest_blocks', coalesce(p_guest_id::text, 'null'), 'DENIED',
            jsonb_build_object('action', 'unblock'), (select auth.uid()));
    return jsonb_build_object('result', 'forbidden');
  end if;
  if p_reason_code not in ('guest_contacted','staff_error','manager_discretion') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  if not app.guest_is_blocked(p_guest_id) then
    return jsonb_build_object('result', 'not_blocked');
  end if;
  insert into public.guest_blocks (org_id, guest_id, action, reason_code, actor_user_id)
  values (v_org, p_guest_id, 'unblocked', p_reason_code, (select auth.uid()));
  insert into public.audit_log (org_id, table_name, row_key, action, changes, actor_user_id)
  values (v_org, 'guest_blocks', p_guest_id::text, 'INSERT',
          jsonb_build_object('action', 'unblocked', 'reason_code', p_reason_code), (select auth.uid()));
  return jsonb_build_object('result', 'ok');
end $$;

-- B4: staff warning for phone and walk-in bookings (any staff who can see the guest).
create or replace function public.guest_block_status(p_guest_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_org uuid; v_at timestamptz;
begin
  select org_id into v_org from public.guests where id = p_guest_id;
  if v_org is null or not (v_org in (select app.owned_org_ids())
                           or p_guest_id in (select app.linked_guest_ids())) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select max(at) into v_at from public.guest_blocks where guest_id = p_guest_id and action = 'blocked';
  return jsonb_build_object('blocked', app.guest_is_blocked(p_guest_id),
                            'blocked_since', case when app.guest_is_blocked(p_guest_id) then v_at end,
                            'strike_streak', app.guest_strike_streak(p_guest_id));
end $$;

-- ---------------------------------------------------------------------------
-- 6. Online (B4): neutral refusal at request time; no linking to a blocked guest
-- ---------------------------------------------------------------------------
create or replace function app.booking_requests_block_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_guest uuid;
begin
  if tg_op = 'INSERT' then
    select org_id into v_org from public.restaurants where id = new.restaurant_id;
    select id into v_guest from public.guests
     where org_id = v_org and phone_e164 = new.phone_e164 and deleted_at is null;
    if v_guest is not null and app.guest_is_blocked(v_guest) then
      -- Same message as any other "can't book online" case: the block itself is not disclosed.
      raise exception 'please_call_restaurant' using errcode = '22023';
    end if;
  elsif new.linked_guest_id is not null and old.linked_guest_id is null
        and app.guest_is_blocked(new.linked_guest_id) then
    raise exception 'guest_blocked: book by phone or at the desk' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists booking_requests_block_guard on public.booking_requests;
create trigger booking_requests_block_guard before insert or update of linked_guest_id on public.booking_requests
  for each row execute function app.booking_requests_block_guard();

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
revoke all on function app.guest_is_blocked(uuid), app.guest_strike_streak(uuid), app.reservations_attendance(),
  app.booking_requests_block_guard() from public, anon, authenticated;
revoke all on function public.unblock_guest(uuid, text), public.guest_block_status(uuid) from public, anon;
grant execute on function public.unblock_guest(uuid, text), public.guest_block_status(uuid) to authenticated;

commit;
