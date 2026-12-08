-- ============================================================================
-- TableVue · Migration 0007ab · Guest request columns closed to direct reads; staff-note health
-- notice; allergy terms RPC (Tariq, conditional PASS on 0007v)
-- Runs after 0007aa. Idempotent. READY FOR QA, NOT LIVE.
--   P-2 (Medium): SELECT on reservations becomes column-level for authenticated: every column
--       except guest_request and guest_request_original. get_reservation_details is the read path
--       (flagged text never returned). Hosts keep column UPDATE on guest_request (edits) but cannot
--       read it back or filter on it.
--       !! A column added to reservations later is NOT readable by clients until it is granted
--       !! (column grants do not cover new columns). Test DP04 lists the closed columns.
--   D-a: a staff note matching the allergy terms (app.request_is_health) is shown in
--       get_reservation_details as a fixed notice, with staff_note_flagged = true.
--   D-b/matcher: allergy_terms stays the single word list. get_allergy_terms(restaurant) returns
--       the active patterns (global + org) read-only for host+, so the iPad builds ALLERGY_RE from
--       it. Patterns are PostgreSQL regexes (\m = start of word).
-- Placed in its own migration so the accepted 0007y (2149350) is unchanged.
-- ============================================================================
begin;

-- P-2
revoke select on public.reservations from authenticated;
do $$
declare v_cols text;
begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into v_cols
    from pg_attribute where attrelid = 'public.reservations'::regclass and attnum > 0 and not attisdropped
     and attname not in ('guest_request', 'guest_request_original');
  execute format('grant select (%s) on public.reservations to authenticated', v_cols);
end $$;

-- D-a
create or replace function public.get_reservation_details(p_reservation_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r public.reservations; g public.guests; v_phone text; v_mgr boolean; v_tz text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_mgr := app.has_role(r.restaurant_id, 'manager');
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
end $$;

-- Matcher: single word list
create or replace function public.get_allergy_terms(p_restaurant_id uuid)
returns table (pattern text, language text) language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  return query select t.pattern, t.language from public.allergy_terms t
    where t.is_active and (t.org_id is null or t.org_id = (select org_id from public.restaurants where id = p_restaurant_id))
    order by t.language, t.pattern;
end $$;
revoke all on function public.get_allergy_terms(uuid) from public, anon;
grant execute on function public.get_allergy_terms(uuid) to authenticated;

commit;
