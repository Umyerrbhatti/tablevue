-- ============================================================================
-- TableVue · Migration 0007f · QA (Rami) and security (Tariq) follow-ups on 0007b–0007e
-- Target: Supabase, PostgreSQL 15+. Runs after 0007e. Idempotent.
--
-- B8   A manager can correct the party size after completion, until an invoice for the booking
--      is finalized (then only a credit note). no_show_count is recomputed.
-- B6   When the party size changes, ends_at follows the default duration for the new size, but
--      only if it still equals the default for the old size (a host-set duration is kept).
--      A resulting table overlap is reported as 'table_overlap'.
-- E2   party_size_changes keeps no free text (reason code only), so erasure has nothing to scrub.
-- M-5+ Guards are an allowlist: only the table owner (our SECURITY DEFINER RPCs) or the server
--      (app.is_service) may bypass them. Any other role, including future ones, is checked.
-- L-4  Until guardian consent exists, health notes for 'Child N' seats are refused (fail closed).
-- M-3  (confirmation) The deposit action is derived, never chosen, so binding the size binds it.
-- ============================================================================
begin;

create or replace function app.is_trusted_writer() returns boolean
language sql stable set search_path = '' as $$
  select current_user = (select r.rolname from pg_class c join pg_roles r on r.oid = c.relowner
                          where c.oid = 'public.reservations'::regclass)
      or app.is_service()
$$;
grant execute on function app.is_trusted_writer() to authenticated, anon, service_role;

create or replace function app.default_duration(p_party int) returns interval
language sql immutable set search_path = '' as $$
  select make_interval(mins => case when p_party <= 2 then 75 when p_party <= 4 then 90 else 120 end)
$$;
grant execute on function app.default_duration(int) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Guards (allowlist)
-- ---------------------------------------------------------------------------
create or replace function app.pending_request_guard() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if not app.is_trusted_writer()
     and ((old.status = 'pending' and new.status not in ('pending','cancelled'))
          or new.guest_id is distinct from old.guest_id)
     and app.has_unlinked_request(new.id) then
    raise exception 'use confirm_booking_request to accept a web request' using errcode = '42501';
  end if;
  return new;
end $$;

create or replace function app.reservations_arrivals_before() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if not app.is_trusted_writer() then
    if new.arrived_count is distinct from old.arrived_count or new.no_show_count is distinct from old.no_show_count then
      raise exception 'arrived_count is changed only by check-in or record_arrival' using errcode = '42501';
    end if;
    if new.party_size is distinct from old.party_size then
      raise exception 'party size is changed only by change_party_size' using errcode = '42501';
    end if;
    perform set_config('app.arrival_method', '', true);
    perform set_config('app.arrival_reason', '', true);
    perform set_config('app.arrival_key', '', true);
    perform set_config('app.arrival_device', '', true);
    perform set_config('app.arrival_token', '', true);
  end if;

  if new.status in ('arrived','seated') and old.status not in ('arrived','seated') and new.arrived_count = 0 then
    new.arrived_count := new.party_size;
    perform set_config('app.arrival_method', 'status_default', true);
  end if;
  if new.arrived_count > 0 and new.status = 'confirmed' and old.arrived_count = 0 then
    new.status := 'arrived';
  elsif new.arrived_count = 0 and old.arrived_count > 0 and new.status = 'arrived' then
    new.status := 'confirmed';
  end if;
  if new.status = 'completed' and old.status <> 'completed' then
    if new.arrived_count = 0 then
      raise exception 'no arrivals recorded: mark the booking as no_show' using errcode = '22023';
    end if;
    new.no_show_count := new.party_size - new.arrived_count;
  elsif new.status = 'completed' and new.party_size is distinct from old.party_size then
    new.no_show_count := new.party_size - new.arrived_count;      -- B8 correction
  elsif new.status = 'no_show' and old.status <> 'no_show' then
    if new.arrived_count > 0 then
      raise exception 'guests have arrived: complete the booking instead (the rest count as no-show covers)'
        using errcode = '22023';
    end if;
    new.no_show_count := new.party_size;
  end if;
  return new;
end $$;

create or replace function app.health_notes_protect() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if pg_trigger_depth() > 1 then return old; end if;
    raise exception 'health notes are purged, not deleted' using errcode = '42501';
  end if;
  if current_user <> (select r.rolname from pg_class c join pg_roles r on r.oid = c.relowner
                       where c.oid = 'public.reservation_health_notes'::regclass)
     or coalesce(current_setting('app.health_purge', true), '') <> 'on' then
    raise exception 'health notes are immutable' using errcode = '42501';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- E2: no free text in the party-size log
-- ---------------------------------------------------------------------------
alter table public.party_size_changes drop constraint if exists psc_no_free_text;
alter table public.party_size_changes add constraint psc_no_free_text check (note is null) not valid;
alter table public.party_size_changes drop constraint if exists party_size_changes_reason_code_check;
alter table public.party_size_changes add constraint party_size_changes_reason_code_check
  check (reason_code in ('guests_added','guests_not_coming','guest_request','booking_error','headcount_correction','other'));

-- ---------------------------------------------------------------------------
-- B6 / B8: change_party_size
-- ---------------------------------------------------------------------------
create or replace function public.change_party_size(
  p_reservation_id uuid, p_new_size int, p_channel text, p_reason_code text,
  p_note text default null, p_approval_code text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
-- p_note is accepted for compatibility and ignored: the log keeps reason codes only (E2).
declare r public.reservations; rest public.restaurants; v_reasons text[] := '{}'; v_hours int; v_cap int;
        v_covers int; v_seats int; d public.deposits; v_delta numeric(10,2); v_action text := 'none';
        a public.manager_approvals; v_actor uuid := (select auth.uid()); v_approver uuid; v_old int;
        v_new_end timestamptz;
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status not in ('booked','confirmed','arrived','seated','completed') then
    raise exception 'party size cannot change in status %', r.status using errcode = '22023';
  end if;
  if r.status = 'completed' and exists (
       select 1 from public.invoices i join public.pos_checks pc on pc.id = i.check_id
        where pc.reservation_id = r.id and i.finalized_at is not null) then
    raise exception 'invoice_finalized: correct with a credit note' using errcode = '22023';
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
  if r.status = 'completed' then v_reasons := array_append(v_reasons, 'after_completion');
  elsif now() >= r.starts_at - make_interval(hours => v_hours) then v_reasons := array_append(v_reasons, 'near_slot'); end if;
  if r.arrived_count > 0 and r.status <> 'completed' then v_reasons := array_append(v_reasons, 'after_arrival'); end if;
  select * into d from public.deposits where reservation_id = r.id order by created_at desc limit 1;
  if d.id is not null and d.status = 'collected' and p_new_size < v_old then
    v_reasons := array_append(v_reasons, 'deposit_decrease');
  end if;
  if p_new_size > v_old and r.service_period_id is not null and r.status <> 'completed' then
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
  if v_seats is not null and p_new_size > v_seats and r.status <> 'completed' then
    v_reasons := array_append(v_reasons, 'over_seats');
  end if;

  if cardinality(v_reasons) > 0 then
    if p_approval_code is null then
      return jsonb_build_object('result', 'approval_required', 'reasons', to_jsonb(v_reasons), 'new_size', p_new_size);
    end if;
    if exists (select 1 from public.approval_failures
                where reservation_id = r.id and created_at > now() - interval '15 minutes'
                having count(*) >= 5) then
      return jsonb_build_object('result', 'approval_locked');
    end if;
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

  -- Deposit consequence is derived from the stored deposit, never chosen by the caller.
  if d.id is not null and d.model = 'per_cover' and d.status in ('required','collected') then
    v_delta := (p_new_size - v_old) * d.unit_amount;
    v_action := case when d.status = 'required' then 'requote'
                     when v_delta > 0 then 'topup_due' else 'refund_review' end;
  end if;

  -- B6: follow the default duration only if the host has not set their own.
  v_new_end := r.ends_at;
  if r.status <> 'completed' and r.ends_at = r.starts_at + app.default_duration(v_old) then
    v_new_end := r.starts_at + app.default_duration(p_new_size);
  end if;
  begin
    update public.reservations set party_size = p_new_size, ends_at = v_new_end where id = r.id;
  exception when exclusion_violation then
    raise exception 'table_overlap: the longer booking collides with the next one on this table' using errcode = '23P01';
  end;
  insert into public.party_size_changes (reservation_id, restaurant_id, old_size, new_size, channel, reason_code, note,
                                         actor, approver, approval_reasons, deposit_delta, deposit_action)
  values (r.id, r.restaurant_id, v_old, p_new_size, p_channel, p_reason_code, null,
          v_actor, v_approver, v_reasons, v_delta, v_action);
  return jsonb_build_object('result', 'changed', 'old_size', v_old, 'new_size', p_new_size,
                            'approval_reasons', to_jsonb(v_reasons), 'approved_by', v_approver,
                            'deposit_action', v_action, 'deposit_delta', v_delta,
                            'ends_at', v_new_end);
end $$;

-- ---------------------------------------------------------------------------
-- L-4: children's health notes refused until guardian consent exists
-- ---------------------------------------------------------------------------
create or replace function app.health_note_child_block() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if new.seat_label like 'Child %' then
    raise exception 'health notes for children need guardian consent (not available yet)' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists health_note_child_block on public.reservation_health_notes;
create trigger health_note_child_block before insert on public.reservation_health_notes
  for each row execute function app.health_note_child_block();

revoke all on function public.change_party_size(uuid, int, text, text, text, text) from public, anon;
grant execute on function public.change_party_size(uuid, int, text, text, text, text) to authenticated, service_role;

commit;
