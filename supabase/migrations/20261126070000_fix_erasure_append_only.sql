-- ============================================================================
-- TableVue · Migration 0005.1 · Fix: append-only tables vs FK cascades, and PDPL guest erasure
-- Target: Supabase, PostgreSQL 15+. Runs after 0005. Idempotent. Defect fix, no new features.
--
-- Defect (threat review #7, reproduced locally):
--   * Erasing a guest failed: consents is append-only, but guests -> consents is ON DELETE CASCADE.
--   * Deleting a reservation failed: table_session_events is append-only, but its FKs are ON DELETE SET NULL.
--   * Audit rows kept guest-authored text (guest_request, review comments, allergen notes) after erasure.
-- Fix:
--   * Append-only still blocks every direct UPDATE/DELETE. It now lets a nested FK action through:
--     a cascaded DELETE, or an UPDATE that only sets the listed FK columns to NULL.
--   * public.erase_guest(): owner-only erasure that scrubs guest-authored text, deletes the guest,
--     and redacts the matching audit rows under a transaction-local flag.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Append-only guard that allows referential actions only
-- ---------------------------------------------------------------------------
create or replace function app.forbid_change() returns trigger
language plpgsql set search_path = '' as $$
declare k text; v_old jsonb; v_new jsonb;
begin
  -- pg_trigger_depth() > 1: this statement was issued by another trigger, i.e. an FK action.
  if pg_trigger_depth() > 1 then
    if tg_op = 'DELETE' then return old; end if;
    v_old := to_jsonb(old); v_new := to_jsonb(new);
    foreach k in array tg_argv loop
      if v_new -> k = 'null'::jsonb then v_old := v_old - k; v_new := v_new - k; end if;
    end loop;
    if v_old = v_new then return new; end if;   -- only FK columns were nulled
  end if;
  raise exception '% is append-only', tg_table_name using errcode = 'insufficient_privilege';
end $$;

create or replace trigger table_session_events_append_only before update or delete on public.table_session_events
  for each row execute function app.forbid_change('table_session_id','reservation_id','table_id');
-- consents, payments, comps, deposit_terms_versions keep the no-argument form: cascaded DELETE allowed,
-- any UPDATE blocked. Their other FKs are RESTRICT, so financial records still block tenant deletion.

-- ---------------------------------------------------------------------------
-- 2. Audit log: append-only, except redaction inside erase_guest()
-- ---------------------------------------------------------------------------
create or replace function app.audit_append_only() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE'
     and coalesce(current_setting('app.audit_redaction', true), '') = 'on'
     and new.changes = '{"redacted": true}'::jsonb
     and (to_jsonb(new) - 'changes') = (to_jsonb(old) - 'changes') then
    return new;
  end if;
  raise exception 'audit_log is append-only' using errcode = '42501';
end $$;

-- ---------------------------------------------------------------------------
-- 3. reservations_before (from 0002): allow guest_request_original to be scrubbed during erasure
-- ---------------------------------------------------------------------------
create or replace function app.reservations_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_erasure boolean := coalesce(current_setting('app.erasure', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    select r.org_id into strict new.org_id from public.restaurants r where r.id = new.restaurant_id;
    if new.ends_at is null then
      new.ends_at := new.starts_at + make_interval(mins =>
        case when new.party_size <= 2 then 75 when new.party_size <= 4 then 90 else 120 end);
    end if;
    new.guest_request_original := new.guest_request;
    new.guest_request_edited_at := null;
    new.guest_request_edited_by := null;
    new.version := 1;
    if new.created_by is null and (select auth.uid()) is not null then
      select s.id into new.created_by from public.staff_profiles s
      where s.user_id = (select auth.uid()) and s.org_id = new.org_id;
    end if;
    return new;
  end if;

  new.org_id := old.org_id;
  new.restaurant_id := old.restaurant_id;
  if not v_erasure then
    new.guest_request_original := old.guest_request_original;
  end if;
  new.confirmation_code := old.confirmation_code;
  new.created_by := old.created_by;
  if new.guest_request is distinct from old.guest_request then
    if not v_erasure and not app.is_service() and not app.has_role(old.restaurant_id, 'host') then
      raise exception 'guest_request is read-only after booking' using errcode = '42501';
    end if;
    new.guest_request_edited_at := now();
    new.guest_request_edited_by := (select auth.uid());
  else
    new.guest_request_edited_at := old.guest_request_edited_at;
    new.guest_request_edited_by := old.guest_request_edited_by;
  end if;
  new.version := old.version + 1;
  new.updated_at := now();
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- 4. PDPL erasure
--    Keeps: reservations (guest_id nulled, request text removed) for covers/revenue history,
--           payments/invoices/deposits (statutory retention). Removes: the guest, tags, allergens,
--           consents, links, staff notes on their bookings, review comments, matching audit text.
-- ---------------------------------------------------------------------------
create or replace function public.erase_guest(p_guest_id uuid, p_reason text default 'data subject request')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org uuid; v_res uuid[]; v_keys text[]; v_counts jsonb := '{}'; n int;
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

  delete from public.guests where id = p_guest_id;   -- cascades tags, allergens, consents, links; nulls guest_id

  -- Redact last, so the audit rows written by the steps above are covered too.
  update public.audit_log a set changes = '{"redacted": true}'::jsonb
   where a.org_id = v_org and a.changes <> '{"redacted": true}'::jsonb
     and (a.row_key = any (v_keys)
          or exists (select 1 from unnest(v_keys) k where a.row_key like '%' || k || '%'));
  get diagnostics n = row_count; v_counts := v_counts || jsonb_build_object('audit_rows_redacted', n);

  insert into public.audit_log (org_id, table_name, row_key, action, changes, actor_user_id, reason)
  values (v_org, 'guests', p_guest_id::text, 'DELETE', jsonb_build_object('erased', true), (select auth.uid()), p_reason);

  perform set_config('app.erasure', 'off', true);
  perform set_config('app.audit_redaction', 'off', true);
  return v_counts;
end $$;
revoke all on function public.erase_guest(uuid, text) from public, anon;
grant execute on function public.erase_guest(uuid, text) to authenticated, service_role;

commit;
