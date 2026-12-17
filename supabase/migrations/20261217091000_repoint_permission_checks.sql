-- ============================================================================
-- TableVue · Migration 0007ar · Re-point manager checks to permission keys
-- Target: Supabase, PostgreSQL 15+. Runs after 0007aq. Idempotent.
--
-- Every live has_role(..., 'manager') / accessible_restaurant_ids('manager') check (12 functions,
-- 21 policies; sra_write moved in 0007aq) now reads the per-restaurant permission set instead of a
-- role name. The two 'owner'-rank policies (res_delete, reviews_delete) read org ownership (Rami RX4). Seeded defaults (0007aq) give the system roles exactly today's rights, so behaviour is
-- unchanged on day one. Membership checks (has_role(..., 'host')) are unchanged: any assignment
-- is membership.
-- Generated from the 0007ap function definitions; only the role test was substituted.
-- Production applies by version, so this redefinition wins over every earlier one, drafts included.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Functions (bodies as of 0007ap; only the role test changes)
-- ---------------------------------------------------------------------------
-- app.can_view_notes_slip_records: has_role(...,'manager') -> has_permission(..., 'health.read_slip_records')
CREATE OR REPLACE FUNCTION app.can_view_notes_slip_records(p_restaurant_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  -- 0007aq: restricted key, held by the system manager role and owners (floor manager open item closed).
  select app.is_service() or app.has_permission(p_restaurant_id, 'health.read_slip_records')
$function$;

-- app.comps_guard: has_role(...,'manager') -> has_permission(..., 'billing.comps')
CREATE OR REPLACE FUNCTION app.comps_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not app.is_service() then
    if not app.has_permission(new.restaurant_id, 'billing.comps') then
      raise exception 'comps need a manager' using errcode = '42501';
    end if;
    new.approved_by := (select auth.uid());
  end if;
  return new;
end $function$;

-- app.deposits_guard: has_role(...,'manager') -> has_permission(..., 'billing.deposits')
CREATE OR REPLACE FUNCTION app.deposits_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'UPDATE' then
    new.restaurant_id := old.restaurant_id;
    new.reservation_id := old.reservation_id;
    new.updated_at := now();
  end if;
  if new.status in ('waived','refunded','forfeited')
     and (tg_op = 'INSERT' or new.status is distinct from old.status)
     and not app.is_service() and not app.has_permission(new.restaurant_id, 'billing.deposits') then
    raise exception 'only a manager can mark a deposit %', new.status using errcode = '42501';
  end if;
  return new;
end $function$;

-- public.create_staff_reservation: has_role(...,'manager') -> has_permission(..., 'covers.override_cap')
CREATE OR REPLACE FUNCTION public.create_staff_reservation(p_restaurant_id uuid, p_starts_at timestamp with time zone, p_party_size integer, p_idempotency_key text, p_guest_id uuid DEFAULT NULL::uuid, p_source text DEFAULT 'phone'::text, p_guest_request text DEFAULT NULL::text, p_table_ids uuid[] DEFAULT NULL::uuid[], p_override_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare rest public.restaurants; sp public.service_periods; r public.reservations; v_prev public.floor_request_keys;
        v_hash text; v_local timestamp; v_booked int := 0; v_cap int; v_kind text; v_mgr boolean;
        v_stay interval; v_hold interval; v_result jsonb; v_n int;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if p_party_size is null or p_party_size not between 1 and 50 then
    raise exception 'party_size must be 1-50' using errcode = '22023';
  end if;
  if p_starts_at is null then raise exception 'starts_at required' using errcode = '22023'; end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'invalid_idempotency_key' using errcode = '22023';
  end if;
  if p_override_reason is not null and p_override_reason not in
     ('vip_guest','private_event','kitchen_agreed','large_party_agreed','service_recovery') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into strict rest from public.restaurants where id = p_restaurant_id;
  if p_table_ids is not null then
    select coalesce(array_agg(distinct x order by x), '{}') into p_table_ids from unnest(p_table_ids) x;
  end if;

  -- C6 idempotency
  v_hash := app.hash_key(concat_ws('|', 'create', p_restaurant_id, p_starts_at::text, p_party_size, p_guest_id, p_source,
                                   coalesce(p_guest_request, ''), array_to_string(p_table_ids, ','), p_override_reason));
  select * into v_prev from public.floor_request_keys
   where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.rpc <> 'create_staff_reservation' or v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    return v_prev.result || jsonb_build_object('result', 'replay');
  end if;

  -- C4 back-dating
  if p_starts_at < now() - interval '2 hours' then
    raise exception 'backdate_limit: a booking can start at most 2 hours in the past' using errcode = '22023';
  end if;
  if p_guest_id is not null and not exists (select 1 from public.guests g where g.id = p_guest_id and g.org_id = rest.org_id) then
    raise exception 'guest not found' using errcode = 'P0002';
  end if;

  -- C2 cover cap
  v_local := p_starts_at at time zone rest.timezone;
  select s.* into sp from public.service_periods s
   where s.restaurant_id = p_restaurant_id and s.active
     and extract(dow from v_local)::smallint = any (s.weekdays)
     and case when s.last_seating >= s.first_seating
              then v_local::time between s.first_seating and s.last_seating
              else v_local::time >= s.first_seating or v_local::time <= s.last_seating end
   order by s.sort_order, s.first_seating limit 1;
  v_hold := make_interval(mins => coalesce((rest.settings -> 'online_booking' ->> 'pending_hold_minutes')::int, 20));
  select coalesce(sum(x.party_size), 0)::int into v_booked from public.reservations x
   where x.restaurant_id = p_restaurant_id
     and (x.status in ('booked','confirmed','arrived','seated')
          or (x.status = 'pending' and x.created_at > now() - v_hold))
     and x.starts_at >= p_starts_at - interval '15 minutes' and x.starts_at < p_starts_at + interval '15 minutes';
  if sp.id is null then
    v_kind := 'outside_service';
  else
    v_cap := sp.covers_cap_per_30;
    if v_booked + p_party_size > v_cap then v_kind := 'over_cover_cap'; end if;
  end if;

  -- C3 override
  if v_kind is not null then
    v_mgr := app.has_permission(p_restaurant_id, 'covers.override_cap');
    if not v_mgr then
      raise exception '%: a manager override is needed', v_kind using errcode = '22023',
        hint = format('covers_booked=%s covers_cap=%s', v_booked, coalesce(v_cap::text, 'none'));
    end if;
    if p_override_reason is null then
      raise exception '%: an override needs a reason code', v_kind using errcode = '22023';
    end if;
  elsif p_override_reason is not null then
    raise exception 'no override is needed for this booking' using errcode = '22023';
  end if;

  insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request, service_period_id)
  values (p_restaurant_id, p_guest_id, p_party_size, p_starts_at, 'confirmed', coalesce(p_source, 'phone'),
          nullif(btrim(p_guest_request), ''), sp.id)
  returning * into r;

  -- C5 tables
  if p_table_ids is not null and cardinality(p_table_ids) > 0 then
    select count(*) into v_n from public.tables where id = any (p_table_ids) and restaurant_id = p_restaurant_id;
    if v_n <> cardinality(p_table_ids) then raise exception 'table not found at this restaurant' using errcode = 'P0002'; end if;
    if exists (select 1 from public.tables where id = any (p_table_ids) and config_status <> 'active') then
      raise exception 'table_blocked' using errcode = '22023';
    end if;
    if r.starts_at < now() and r.ends_at > now() and exists (select 1 from public.table_sessions s
         where s.table_id = any (p_table_ids) and s.cleared_at is null) then
      raise exception 'table_occupied' using errcode = '22023';
    end if;
    if cardinality(p_table_ids) > 1 and not app.tables_joined(p_restaurant_id, p_table_ids) then
      raise exception 'tables_not_joined' using errcode = '22023';
    end if;
    if (select coalesce(sum(seats_max), 0) from public.tables where id = any (p_table_ids)) < p_party_size then
      raise exception 'not_enough_seats' using errcode = '22023';
    end if;
    begin
      insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
      select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(p_table_ids) x;
    exception when exclusion_violation then raise exception 'table_conflict' using errcode = '22023';
    end;
  end if;

  if v_kind is not null then
    insert into public.reservation_overrides (reservation_id, restaurant_id, kind, reason_code, approved_by, covers_booked, covers_cap)
    values (r.id, r.restaurant_id, v_kind, p_override_reason, (select auth.uid()), v_booked, v_cap);
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'reservations', r.id::text, 'INSERT',
          jsonb_build_object('action', 'staff_create', 'party_size', r.party_size, 'source', r.source,
                             'backdated', r.starts_at < now(), 'override', v_kind, 'reason_code', p_override_reason,
                             'covers_booked', v_booked, 'covers_cap', v_cap), (select auth.uid()));

  v_result := jsonb_build_object('result', 'created', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                                 'starts_at', r.starts_at, 'ends_at', r.ends_at, 'service_period_id', sp.id,
                                 'covers_booked', v_booked, 'covers_cap', v_cap, 'override', v_kind,
                                 'tables', coalesce(to_jsonb(p_table_ids), '[]'::jsonb));
  insert into public.floor_request_keys (restaurant_id, idempotency_key, rpc, reservation_id, request_hash, result)
  values (r.restaurant_id, p_idempotency_key, 'create_staff_reservation', r.id, v_hash, v_result);
  return v_result;
end $function$;

-- public.get_covers_exceptions: has_role(...,'manager') -> has_permission(..., 'covers.view_exceptions')
CREATE OR REPLACE FUNCTION public.get_covers_exceptions(p_restaurant_id uuid, p_business_date date)
 RETURNS TABLE(reservation_id uuid, confirmation_code text, local_time text, party_size integer, status text, source text, counted boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_tz text; v_cut int; v_mode text;
begin
  if not app.has_permission(p_restaurant_id, 'covers.view_exceptions') then raise exception 'not_found' using errcode = 'P0002'; end if;
  select timezone, (settings ->> 'business_day_cutoff_hour')::int into strict v_tz, v_cut
    from public.restaurants where id = p_restaurant_id;
  v_mode := app.covers_outside_service_mode(p_restaurant_id);
  return query
  select r.id, r.confirmation_code, to_char(r.starts_at at time zone v_tz, 'HH24:MI'), r.party_size, r.status,
         r.source, v_mode = 'count'
    from public.reservations r
   where r.restaurant_id = p_restaurant_id and r.service_period_id is null
     and r.starts_at >= (p_business_date::timestamp - interval '1 day') at time zone v_tz
     and r.starts_at <  (p_business_date::timestamp + interval '2 days') at time zone v_tz
     and app.business_date_at(r.starts_at, v_tz, v_cut) = p_business_date
   order by r.starts_at;
end $function$;

-- public.get_reservation_details: has_role(...,'manager') -> has_permission(..., 'audit.read_activity')
CREATE OR REPLACE FUNCTION public.get_reservation_details(p_reservation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.reservations; g public.guests; v_phone text; v_mgr boolean; v_tz text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_mgr := app.has_permission(r.restaurant_id, 'audit.read_activity');
  select timezone into v_tz from public.restaurants where id = r.restaurant_id;
  select * into g from public.guests where id = r.guest_id;
  select coalesce(g.phone_e164, br.phone_e164) into v_phone from public.booking_requests br where br.reservation_id = r.id;
  v_phone := coalesce(v_phone, g.phone_e164);
  return jsonb_build_object(
    'booking', jsonb_build_object(
      'id', r.id, 'confirmation_code', r.confirmation_code, 'status', r.status, 'source', r.source,
      'starts_at', r.starts_at, 'ends_at', r.ends_at,
      'local_date', to_char(r.starts_at at time zone v_tz, 'YYYY-MM-DD'),
      'local_time', to_char(r.starts_at at time zone v_tz, 'HH24:MI'),
      'party_size', r.party_size, 'arrived_count', r.arrived_count, 'no_show_count', r.no_show_count,
      'service_period_id', r.service_period_id, 'cancelled_by', r.cancelled_by),
    'guest', case when g.id is null and v_phone is null then null else jsonb_build_object(
      'guest_id', g.id, 'name', coalesce(g.full_name, (select full_name from public.booking_requests where reservation_id = r.id)),
      'phone_masked', app.mask_phone(v_phone),
      'blocked', case when g.id is null then false else app.guest_is_blocked(g.id) end) end,
    'request', jsonb_build_object(
      'flagged', r.guest_request_flagged,
      'purged', r.guest_request_purged_at is not null,
      'resolved', r.request_resolved_at is not null,
      'resolved_seat', r.request_resolved_seat,
      'resolved_at', r.request_resolved_at,
      -- flagged text is never returned; after the purge the content-free stub is.
      'text', case when r.guest_request_purged_at is not null then r.guest_request
                   when r.guest_request_flagged then null else r.guest_request end),
    'tables', coalesce((select jsonb_agg(jsonb_build_object('table_id', t.id, 'label', t.label) order by t.label)
                          from public.reservation_tables rt join public.tables t on t.id = rt.table_id
                         where rt.reservation_id = r.id and rt.is_active), '[]'::jsonb),
    'status_history', coalesce((select jsonb_agg(jsonb_build_object('from', h.from_status, 'to', h.to_status,
                                                                     'actor', h.actor_user_id, 'at', h.at) order by h.id)
                                  from public.reservation_status_history h where h.reservation_id = r.id), '[]'::jsonb),
    -- D-a (Tariq): a staff note that matches the allergy terms is not shown here; a fixed notice
    -- points to the per-seat panel (allergy text only there).
    'staff_note', (select case when app.request_is_health(r.org_id, n.body)
                               then 'Health information noted: see the per-seat allergy panel' else n.body end
                     from public.reservation_staff_notes n where n.reservation_id = r.id),
    'staff_note_flagged', coalesce((select app.request_is_health(r.org_id, n.body)
                                      from public.reservation_staff_notes n where n.reservation_id = r.id), false),
    'allergy_markers', coalesce((select jsonb_agg(jsonb_build_object('seat', m.seat_label, 'has_allergy', true,
                                                                      'highest_severity', m.sev) order by m.seat_label)
                                   from (select h.seat_label,
                                                (array['mild','moderate','severe','anaphylaxis'])[max(array_position(
                                                   array['mild','moderate','severe','anaphylaxis'], h.severity))] as sev
                                           from public.reservation_health_notes h
                                          where h.reservation_id = r.id and h.purged_at is null
                                          group by h.seat_label) m), '[]'::jsonb),
    'activity', case when not v_mgr then null else coalesce((
                  select jsonb_agg(jsonb_build_object('at', a.occurred_at, 'table', a.table_name, 'action', a.action,
                                                      'actor', a.actor_user_id, 'changes', a.changes) order by a.id)
                    from public.audit_log a
                   where a.restaurant_id = r.restaurant_id
                     and (a.row_key = r.id::text or a.changes ->> 'reservation_id' = r.id::text)), '[]'::jsonb) end);
end $function$;

-- public.grant_manager_approval: has_role(...,'manager') -> has_permission(..., 'approvals.grant')
CREATE OR REPLACE FUNCTION public.grant_manager_approval(p_reservation_id uuid, p_new_size integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.reservations; v_code text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if not app.has_permission(r.restaurant_id, 'approvals.grant') then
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
end $function$;

-- public.reveal_guest_contact: has_role(...,'manager') -> has_permission(..., 'contact.reveal_full')
CREATE OR REPLACE FUNCTION public.reveal_guest_contact(p_guest_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare g public.guests; v_rest uuid;
begin
  if p_reason is null or p_reason not in ('call_guest','confirm_booking','service_recovery','guest_request','data_request') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into g from public.guests where id = p_guest_id;
  select l.restaurant_id into v_rest from public.guest_restaurant_links l
   where l.guest_id = g.id and app.has_permission(l.restaurant_id, 'contact.reveal_full') order by l.restaurant_id limit 1;
  if v_rest is null and g.created_at_restaurant_id is not null and app.has_permission(g.created_at_restaurant_id, 'contact.reveal_full') then
    v_rest := g.created_at_restaurant_id;
  end if;
  if g.id is null or v_rest is null then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (g.org_id, g.created_at_restaurant_id, 'contact_reveal', coalesce(p_guest_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when g.id is null then 'no_such_guest' else 'not_permitted' end,
                               'reason_code', p_reason), (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (g.org_id, v_rest, 'contact_reveal', g.id::text, 'ACCESS',
          jsonb_build_object('reason_code', p_reason, 'has_phone', g.phone_e164 is not null, 'has_email', g.email is not null),
          (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', g.phone_e164, 'email', g.email::text);
end $function$;

-- public.reveal_guest_phone: has_role(...,'manager') -> has_permission(..., 'contact.reveal_full')
CREATE OR REPLACE FUNCTION public.reveal_guest_phone(p_reservation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.reservations; v_phone text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_permission(r.restaurant_id, 'contact.reveal_full') then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (r.org_id, r.restaurant_id, 'phone_reveal', coalesce(p_reservation_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when r.id is null then 'no_such_booking' else 'not_permitted' end),
            (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  select coalesce(g.phone_e164, br.phone_e164) into v_phone
    from public.reservations x left join public.guests g on g.id = x.guest_id
    left join public.booking_requests br on br.reservation_id = x.id where x.id = r.id;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'phone_reveal', r.id::text, 'ACCESS',
          jsonb_build_object('has_phone', v_phone is not null), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', v_phone);
end $function$;

-- public.reveal_waitlist_phone: has_role(...,'manager') -> has_permission(..., 'contact.reveal_full')
CREATE OR REPLACE FUNCTION public.reveal_waitlist_phone(p_entry_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.waitlist_entries;
begin
  if p_reason is null or p_reason not in ('call_guest','table_ready','service_recovery') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into w from public.waitlist_entries where id = p_entry_id;
  -- Lead (9 Dec): hosts may reveal with reason table_ready (to call the party); other reasons are managers only.
  if w.id is null or not (app.has_permission(w.restaurant_id, 'contact.reveal_full')
                          or (p_reason = 'table_ready' and app.has_permission(w.restaurant_id, 'waitlist.reveal_table_ready'))) then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (w.org_id, w.restaurant_id, 'waitlist_phone_reveal', coalesce(p_entry_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when w.id is null then 'no_such_entry' else 'not_permitted' end,
                               'reason_code', p_reason), (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (w.org_id, w.restaurant_id, 'waitlist_phone_reveal', w.id::text, 'ACCESS',
          jsonb_build_object('reason_code', p_reason, 'has_phone', w.phone_e164 is not null), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', w.phone_e164);
end $function$;

-- public.unblock_guest: has_role(...,'manager') -> has_permission(..., 'guests.unblock')
CREATE OR REPLACE FUNCTION public.unblock_guest(p_guest_id uuid, p_reason_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_org uuid; v_ok boolean;
begin
  select org_id into v_org from public.guests where id = p_guest_id;
  v_ok := v_org is not null and (
            v_org in (select app.owned_org_ids())
            or exists (select 1 from public.guest_restaurant_links l
                        where l.guest_id = p_guest_id
                          and l.restaurant_id in (select app.permitted_restaurant_ids('guests.unblock'))));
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
end $function$;

-- public.undo_seat: has_role(...,'manager') -> has_permission(..., 'floor.undo_others_seat')
CREATE OR REPLACE FUNCTION public.undo_seat(p_reservation_id uuid, p_reason_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.reservations; e public.table_session_events; v_sessions uuid[]; v_added uuid[];
        v_uid uuid := (select auth.uid()); v_manager boolean;
begin
  if p_reason_code not in ('wrong_table','wrong_party','guest_moved','staff_error') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status <> 'seated' then raise exception 'booking is not seated' using errcode = '22023'; end if;
  select * into e from public.table_session_events
   where reservation_id = r.id and event = 'seated' order by id desc limit 1;
  if e.id is null then raise exception 'no seating to undo' using errcode = '22023'; end if;
  if exists (select 1 from public.table_session_events x
              where x.reservation_id = r.id and x.event = 'seat_voided' and x.id > e.id) then
    raise exception 'seating already undone' using errcode = '22023';
  end if;
  if now() - e.occurred_at > interval '60 seconds' then
    raise exception 'undo window (60 s) has passed' using errcode = '22023';
  end if;
  v_manager := app.has_permission(r.restaurant_id, 'floor.undo_others_seat');
  if e.actor_user_id is distinct from v_uid and not v_manager then
    raise exception 'only the staff member who seated, or a manager, can undo' using errcode = '42501';
  end if;
  if exists (select 1 from public.table_session_events x
              where x.reservation_id = r.id and x.id > e.id
                and x.event in ('course_fired','course_served','check_dropped','paid')) then
    raise exception 'service has started: use move/clear instead' using errcode = '22023';
  end if;

  select array(select jsonb_array_elements_text(e.meta -> 'sessions')::uuid),
         array(select jsonb_array_elements_text(e.meta -> 'added_tables')::uuid)
    into v_sessions, v_added;
  insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
  select r.restaurant_id, s.id, r.id, s.table_id, 'seat_voided', v_uid,
         jsonb_build_object('reason_code', p_reason_code, 'voided_event', e.id,
                            'by_manager', e.actor_user_id is distinct from v_uid)
    from public.table_sessions s where s.id = any (v_sessions);
  update public.table_sessions set cleared_at = now() where id = any (v_sessions) and cleared_at is null;
  delete from public.reservation_tables where reservation_id = r.id and table_id = any (v_added);

  perform set_config('app.seat_undo', 'on', true);
  update public.reservations set status = 'arrived' where id = r.id;
  perform set_config('app.seat_undo', '', true);
  perform public.refresh_daily_covers(r.restaurant_id, app.business_date(r.restaurant_id, r.starts_at));
  return jsonb_build_object('result', 'undone', 'status', 'arrived');
end $function$;

-- Approval codes: the granter must hold approvals.grant at that restaurant (owners included).
create or replace function app.is_manager_user(p_user uuid, p_restaurant uuid)
 returns boolean language sql stable security definer set search_path to ''
as $function$
  select app.user_has_permission(p_user, p_restaurant, 'approvals.grant')
$function$;

-- ---------------------------------------------------------------------------
-- 2. Policies (same command, roles and shape; only the role test changes)
-- ---------------------------------------------------------------------------
-- agents.agents_select: 'integrations.view'
drop policy if exists agents_select on public.agents;
create policy agents_select on public.agents as permissive for select to authenticated
  using (((restaurant_id IN ( SELECT app.permitted_restaurant_ids('integrations.view'::text) AS accessible_restaurant_ids)) OR (auth_user_id = ( SELECT auth.uid() AS uid))));
-- audit_log.audit_select: 'audit.read_activity'
drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log as permissive for select to authenticated
  using (((restaurant_id IN ( SELECT app.permitted_restaurant_ids('audit.read_activity'::text) AS accessible_restaurant_ids)) OR (org_id IN ( SELECT app.owned_org_ids() AS owned_org_ids))));
-- comps.comps_insert: 'billing.comps'
drop policy if exists comps_insert on public.comps;
create policy comps_insert on public.comps as permissive for insert to authenticated
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('billing.comps'::text) AS accessible_restaurant_ids)));
-- daily_covers.daily_covers_select: 'covers.view_exceptions'
drop policy if exists daily_covers_select on public.daily_covers;
create policy daily_covers_select on public.daily_covers as permissive for select to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('covers.view_exceptions'::text) AS accessible_restaurant_ids)));
-- deposit_policies.deposit_policies_write: 'billing.deposits'
drop policy if exists deposit_policies_write on public.deposit_policies;
create policy deposit_policies_write on public.deposit_policies as permissive for all to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('billing.deposits'::text) AS accessible_restaurant_ids)))
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('billing.deposits'::text) AS accessible_restaurant_ids)));
-- guest_allergens.guest_allergens_delete: 'health.delete_allergy_data'
drop policy if exists guest_allergens_delete on public.guest_allergens;
create policy guest_allergens_delete on public.guest_allergens as permissive for delete to authenticated
  using (((org_id IN ( SELECT app.owned_org_ids() AS owned_org_ids)) OR (guest_id IN ( SELECT l.guest_id
   FROM guest_restaurant_links l
  WHERE (l.restaurant_id IN ( SELECT app.permitted_restaurant_ids('health.delete_allergy_data'::text) AS accessible_restaurant_ids))))));
-- guest_tags.guest_tags_delete: 'tags.remove_system'
drop policy if exists guest_tags_delete on public.guest_tags;
create policy guest_tags_delete on public.guest_tags as permissive for delete to authenticated
  using (((org_id IN ( SELECT app.owned_org_ids() AS owned_org_ids)) OR ((guest_id IN ( SELECT app.linked_guest_ids() AS linked_guest_ids)) AND ((NOT (EXISTS ( SELECT 1
   FROM tags t
  WHERE ((t.id = guest_tags.tag_id) AND t.is_system)))) OR (EXISTS ( SELECT 1
   FROM guest_restaurant_links l
  WHERE ((l.guest_id = guest_tags.guest_id) AND (l.restaurant_id IN ( SELECT app.permitted_restaurant_ids('tags.remove_system'::text) AS accessible_restaurant_ids)))))))));
-- invoices.invoices_select: 'billing.view_invoices'
drop policy if exists invoices_select on public.invoices;
create policy invoices_select on public.invoices as permissive for select to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('billing.view_invoices'::text) AS accessible_restaurant_ids)));
-- pos_integrations.pos_select: 'integrations.view'
drop policy if exists pos_select on public.pos_integrations;
create policy pos_select on public.pos_integrations as permissive for select to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('integrations.view'::text) AS accessible_restaurant_ids)));
-- reservation_overrides.reservation_overrides_select: 'covers.view_exceptions'
drop policy if exists reservation_overrides_select on public.reservation_overrides;
create policy reservation_overrides_select on public.reservation_overrides as permissive for select to authenticated
  using (app.has_permission(restaurant_id, 'covers.view_exceptions'::text));
-- reservation_tags.res_tags_delete: 'tags.remove_system'
drop policy if exists res_tags_delete on public.reservation_tags;
create policy res_tags_delete on public.reservation_tags as permissive for delete to authenticated
  using (((restaurant_id IN ( SELECT app.permitted_restaurant_ids('tags.remove_system'::text) AS accessible_restaurant_ids)) OR ((restaurant_id IN ( SELECT app.accessible_restaurant_ids('host'::text) AS accessible_restaurant_ids)) AND (NOT (EXISTS ( SELECT 1
   FROM tags t
  WHERE ((t.id = reservation_tags.tag_id) AND t.is_system)))))));
-- restaurants.restaurants_update: 'settings.manage'
drop policy if exists restaurants_update on public.restaurants;
create policy restaurants_update on public.restaurants as permissive for update to authenticated
  using ((id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)))
  with check ((id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)));
-- reviews.reviews_update: 'reviews.respond'
drop policy if exists reviews_update on public.reviews;
create policy reviews_update on public.reviews as permissive for update to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('reviews.respond'::text) AS accessible_restaurant_ids)))
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('reviews.respond'::text) AS accessible_restaurant_ids)));
-- service_periods.service_periods_write: 'settings.manage'
drop policy if exists service_periods_write on public.service_periods;
create policy service_periods_write on public.service_periods as permissive for all to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)))
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)));
-- staff_profiles.staff_select: 'staff.view'
drop policy if exists staff_select on public.staff_profiles;
create policy staff_select on public.staff_profiles as permissive for select to authenticated
  using (((user_id = ( SELECT auth.uid() AS uid)) OR (org_id IN ( SELECT app.owned_org_ids() AS owned_org_ids)) OR (id IN ( SELECT a.staff_id
   FROM staff_restaurant_access a
  WHERE (a.restaurant_id IN ( SELECT app.permitted_restaurant_ids('staff.view'::text) AS accessible_restaurant_ids))))));
-- staff_restaurant_access.sra_select: 'staff.view'
drop policy if exists sra_select on public.staff_restaurant_access;
create policy sra_select on public.staff_restaurant_access as permissive for select to authenticated
  using (((restaurant_id IN ( SELECT app.permitted_restaurant_ids('staff.view'::text) AS accessible_restaurant_ids)) OR (staff_id IN ( SELECT s.id
   FROM staff_profiles s
  WHERE (s.user_id = ( SELECT auth.uid() AS uid))))));
-- table_joins.table_joins_delete: 'floor.manage_tables'
drop policy if exists table_joins_delete on public.table_joins;
create policy table_joins_delete on public.table_joins as permissive for delete to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('floor.manage_tables'::text) AS accessible_restaurant_ids)));
-- table_joins.table_joins_write: 'floor.manage_tables'
drop policy if exists table_joins_write on public.table_joins;
create policy table_joins_write on public.table_joins as permissive for insert to authenticated
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('floor.manage_tables'::text) AS accessible_restaurant_ids)));
-- tables.tables_write: 'floor.manage_tables'
drop policy if exists tables_write on public.tables;
create policy tables_write on public.tables as permissive for all to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('floor.manage_tables'::text) AS accessible_restaurant_ids)))
  with check ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('floor.manage_tables'::text) AS accessible_restaurant_ids)));
-- tags.tags_update: 'settings.manage'
drop policy if exists tags_update on public.tags;
create policy tags_update on public.tags as permissive for update to authenticated
  using ((org_id IN ( SELECT r.org_id
   FROM restaurants r
  WHERE (r.id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)))))
  with check ((org_id IN ( SELECT r.org_id
   FROM restaurants r
  WHERE (r.id IN ( SELECT app.permitted_restaurant_ids('settings.manage'::text) AS accessible_restaurant_ids)))));
-- webhook_endpoints.webhooks_select: 'integrations.view'
drop policy if exists webhooks_select on public.webhook_endpoints;
create policy webhooks_select on public.webhook_endpoints as permissive for select to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('integrations.view'::text) AS accessible_restaurant_ids)));

-- ---------------------------------------------------------------------------
-- 3. Pre-existing defect fixed here: staff_select and sra_select queried each other's table under RLS,
--    so any member reading staff_restaurant_access hit "infinite recursion detected in policy"
--    (reproduced on the 0007ap chain). The cross-table lookups now run in SECURITY DEFINER helpers.
-- ---------------------------------------------------------------------------
create or replace function app.my_staff_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select id from public.staff_profiles where user_id = (select auth.uid())
$$;
create or replace function app.visible_staff_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select a.staff_id from public.staff_restaurant_access a
   where a.restaurant_id in (select app.permitted_restaurant_ids('staff.view'))
$$;
grant execute on function app.my_staff_ids(), app.visible_staff_ids() to authenticated, service_role;

drop policy if exists staff_select on public.staff_profiles;
create policy staff_select on public.staff_profiles as permissive for select to authenticated
  using ((user_id = ( SELECT auth.uid() AS uid)) OR (org_id IN ( SELECT app.owned_org_ids() AS owned_org_ids))
         OR (id IN ( SELECT app.visible_staff_ids() AS visible_staff_ids)));
drop policy if exists sra_select on public.staff_restaurant_access;
create policy sra_select on public.staff_restaurant_access as permissive for select to authenticated
  using ((restaurant_id IN ( SELECT app.permitted_restaurant_ids('staff.view'::text) AS permitted_restaurant_ids))
         OR (staff_id IN ( SELECT app.my_staff_ids() AS my_staff_ids)));

-- ---------------------------------------------------------------------------
-- 4. Rami RX4 (17 Dec): the two owner-rank policies read real org ownership, not a rank that an
--    assignment could carry. Same behaviour: owner rank only ever came from org_role = 'owner'.
-- ---------------------------------------------------------------------------
create or replace function app.owned_restaurant_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select r.id from public.restaurants r where r.org_id in (select app.owned_org_ids())
$$;
grant execute on function app.owned_restaurant_ids() to authenticated, service_role;

drop policy if exists res_delete on public.reservations;
create policy res_delete on public.reservations as permissive for delete to authenticated
  using ((restaurant_id IN ( SELECT app.owned_restaurant_ids() AS owned_restaurant_ids)));
drop policy if exists reviews_delete on public.reviews;
create policy reviews_delete on public.reviews as permissive for delete to authenticated
  using ((restaurant_id IN ( SELECT app.owned_restaurant_ids() AS owned_restaurant_ids)));

commit;
