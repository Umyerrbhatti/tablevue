-- ============================================================================
-- TableVue · Migration 0007k · Notes-slip viewers, refused-access logging, erasure purge
-- Runs after 0007j. Idempotent.
-- Decisions (Umair, 2026-11-28):
--   * Past notes-slip records are viewable by all staff roles at that restaurant
--     (host, manager, and the org owner). Staff of other restaurants are refused.
--   * Refused access attempts are logged (audit action DENIED, no health text).
--     get_notes_slip_record() therefore returns {"result":"not_found"} instead of raising,
--     so the DENIED audit row is not rolled back.
--   * erase_guest() purges the companion health notes on the guest's bookings immediately.
--     Slip records stay until the guest is erased (unchanged from 0007j).
-- ============================================================================
begin;

alter table public.audit_log drop constraint if exists audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check
  check (action in ('INSERT','UPDATE','DELETE','ACCESS','DENIED'));

create or replace function app.can_view_notes_slip_records(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_service() or app.has_role(p_restaurant_id, 'host')
$$;

-- Audited read. Refusals return not_found (same answer for "no such record" and "not
-- permitted", so ids cannot be probed) and are logged.
create or replace function public.get_notes_slip_record(p_record_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s public.notes_slip_records;
begin
  select * into s from public.notes_slip_records where id = p_record_id;
  if s.id is null or not app.can_view_notes_slip_records(s.restaurant_id) then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (s.org_id, s.restaurant_id, 'notes_slip_records', coalesce(p_record_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when s.id is null then 'no_such_record' else 'not_permitted' end),
            (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (s.org_id, s.restaurant_id, 'notes_slip_records', s.id::text, 'ACCESS',
          jsonb_build_object('reservation_id', s.reservation_id), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'id', s.id, 'reservation_id', s.reservation_id,
                            'created_at', s.created_at, 'note_count', s.note_count, 'content', s.content);
end $$;

-- Erasure: 0007j body plus the immediate health-note purge.
create or replace function public.erase_guest(p_guest_id uuid, p_reason text default 'data subject request')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org uuid; v_res uuid[]; v_keys text[]; v_counts jsonb := '{}'; n int; v_jobs uuid[];
begin
  select org_id into v_org from public.guests where id = p_guest_id;
  if v_org is null then raise exception 'guest not found' using errcode = 'P0002'; end if;
  if not app.is_service() and v_org not in (select app.owned_org_ids()) then
    raise exception 'only an owner can erase a guest' using errcode = '42501';
  end if;

  perform set_config('app.erasure', 'on', true);
  perform set_config('app.audit_redaction', 'on', true);

  select coalesce(array_agg(id), '{}') into v_res from public.reservations where guest_id = p_guest_id;
  select array[p_guest_id::text] || coalesce(array_agg(r::text), '{}')
         || coalesce((select array_agg(ga.id::text) from public.guest_allergens ga where ga.guest_id = p_guest_id), '{}')
         || coalesce((select array_agg(rv.id::text) from public.reviews rv where rv.guest_id = p_guest_id), '{}')
    into v_keys from unnest(v_res) r;

  update public.reservations set guest_request = null, guest_request_original = null where id = any (v_res);
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('reservations_scrubbed', n);
  delete from public.reservation_staff_notes where reservation_id = any (v_res);
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('staff_notes_deleted', n);
  update public.reviews set comment = null where guest_id = p_guest_id;
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('review_comments_removed', n);

  -- 0007j: slip records (by guest at print time, or by any of the guest's bookings) and their jobs.
  select coalesce(array_agg(s.print_job_id) filter (where s.print_job_id is not null), '{}') into v_jobs
    from public.notes_slip_records s where s.guest_id = p_guest_id or s.reservation_id = any (v_res);
  delete from public.notes_slip_records s where s.guest_id = p_guest_id or s.reservation_id = any (v_res);
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('notes_slip_records_deleted', n);
  delete from public.print_jobs j
   where j.kind = 'notes_slip' and (j.id = any (v_jobs) or j.reservation_id = any (v_res));
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('notes_slip_jobs_deleted', n);

  -- 0007k: purge the companion health notes on the guest's bookings now, not at the 30-day purge.
  perform set_config('app.health_purge', 'on', true);
  update public.reservation_health_notes h
     set allergen_code = null, severity = null, epipen = null, note = null, purged_at = now()
   where h.reservation_id = any (v_res) and h.purged_at is null;
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('health_notes_purged', n);
  perform set_config('app.health_purge', '', true);

  delete from public.guests where id = p_guest_id;   -- cascades tags, allergens, consents, links; nulls guest_id

  -- Redact last, so the audit rows written by the steps above are covered too.
  update public.audit_log a set changes = '{"redacted": true}'::jsonb
   where a.org_id = v_org and a.changes <> '{"redacted": true}'::jsonb
     and (a.row_key = any (v_keys)
          or exists (select 1 from unnest(v_keys) k where a.row_key like '%' || k || '%'));
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('audit_rows_redacted', n);

  insert into public.audit_log (org_id, table_name, row_key, action, changes, actor_user_id, reason)
  values (v_org, 'guests', p_guest_id::text, 'DELETE',
          jsonb_build_object('erased', true,
                             'notes_slip_records_deleted', (v_counts ->> 'notes_slip_records_deleted')::int,
                             'health_notes_purged', (v_counts ->> 'health_notes_purged')::int),
          (select auth.uid()), p_reason);

  perform set_config('app.erasure', 'off', true);
  perform set_config('app.audit_redaction', 'off', true);
  return v_counts;
end $$;

revoke all on function app.can_view_notes_slip_records(uuid) from public, anon, authenticated;
revoke all on function public.get_notes_slip_record(uuid) from public, anon;
grant execute on function public.get_notes_slip_record(uuid) to authenticated, service_role;
revoke all on function public.erase_guest(uuid, text) from public, anon;
grant execute on function public.erase_guest(uuid, text) to authenticated, service_role;

commit;
