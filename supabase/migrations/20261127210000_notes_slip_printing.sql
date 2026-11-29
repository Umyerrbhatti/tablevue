-- ============================================================================
-- TableVue · Migration 0007j · Host-printable health-notes slip + slip records (D9 revision)
-- Runs after 0007i. Idempotent.
-- Decisions (Umair):
--   2026-11-27  Hosts may print a notes slip for the floor manager. It shows table number(s),
--               date, time and the notes. It shows NO guest name.
--   2026-11-28  Keep a notes-slip record for as long as the guest record exists. erase_guest()
--               deletes the records and their print jobs. The record is created in the same
--               server-side step as the print. Records are visible only to permitted roles;
--               access and deletion are audited with no health text in the log.
-- Rules implemented:
--   R1 Notes never travel as client payload. enqueue_notes_slip() reads the notes server-side,
--      writes the slip record (the only copy of the printed content) and the print job in one
--      transaction. The job's payload must be '{}'; the agent reads the content from the record
--      via get_notes_slip() only while it holds the claim.
--   R2 Records are append-only. They are deleted only by erase_guest() (or by cascade when the
--      booking itself is deleted). Agent error text for a notes slip is not stored.
--   R3 Audit rows (print, record access, erasure) carry ids and counts only, never health text.
--   R4 Allow-list: health keys are refused in the payload of every other job kind.
--   R5 Only unpurged notes whose latest consent for that seat is a grant are printed.
--   R6 No client role can read records directly (no RLS policy). Reading goes through
--      get_notes_slip_record(), gated by app.can_view_notes_slip_records().
-- OPEN (Umair) - deliberately NOT decided here:
--   * Who may view past records (managers only, or managers + floor manager). Until decided,
--     app.can_view_notes_slip_records() grants NO staff role; only service_role can read.
--   * Full text vs summary for past-record views. The record stores the full printed content
--     (needed to reprint/answer either way); the view RPC returns it whole for service_role only.
--   * Consent wording covering retention.
--   * Paper retention / shredding SOP (outside the database).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Audit log: allow an ACCESS action for audited reads.
-- ---------------------------------------------------------------------------
alter table public.audit_log drop constraint if exists audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check
  check (action in ('INSERT','UPDATE','DELETE','ACCESS'));

-- ---------------------------------------------------------------------------
-- 2. Print jobs: notes_slip kind, booking reference, payload rules.
-- ---------------------------------------------------------------------------
alter table public.print_jobs add column if not exists reservation_id uuid;
alter table public.print_jobs drop constraint if exists print_jobs_reservation_fk;
alter table public.print_jobs add constraint print_jobs_reservation_fk
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade;
create index if not exists print_jobs_reservation_idx on public.print_jobs (reservation_id)
  where reservation_id is not null;

alter table public.print_jobs drop constraint if exists print_jobs_kind_check;
alter table public.print_jobs add constraint print_jobs_kind_check
  check (kind in ('check','chit','test','notes_slip'));

-- R1: a notes slip job carries a booking reference and nothing else.
alter table public.print_jobs drop constraint if exists print_jobs_notes_slip_shape;
alter table public.print_jobs add constraint print_jobs_notes_slip_shape
  check (kind <> 'notes_slip' or (reservation_id is not null and payload = '{}'::jsonb));

-- R4: health content refused on every other kind. 'note'/'notes' are not listed because kitchen
-- chits carry item notes ("no onions"). NOT VALID so existing rows cannot block the deploy.
alter table public.print_jobs drop constraint if exists print_jobs_no_health_payload;
alter table public.print_jobs add constraint print_jobs_no_health_payload
  check (not (payload ?| array['allergen_code','allergens','severity','epipen','epipen_carried',
                               'health_notes','health_note','seat_label'])) not valid;

-- ---------------------------------------------------------------------------
-- 3. Slip records
-- ---------------------------------------------------------------------------
create table if not exists public.notes_slip_records (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null,
  restaurant_id   uuid not null,
  reservation_id  uuid not null,
  guest_id        uuid,               -- the booking's guest at print time; null for a booking without one
  print_job_id    uuid unique references public.print_jobs (id) on delete set null,
  content         jsonb not null,     -- exactly what was printed: tables, date, time, notes. No name.
  note_count      int not null check (note_count > 0),
  created_by      uuid,
  created_at      timestamptz not null default now(),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade,
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete cascade,
  check (not (content ?| array['guest_name','name','first_name','last_name','phone','phone_e164','email']))
);
create index if not exists notes_slip_records_guest_idx on public.notes_slip_records (guest_id) where guest_id is not null;
create index if not exists notes_slip_records_res_idx on public.notes_slip_records (reservation_id);

alter table public.notes_slip_records enable row level security;
revoke all on public.notes_slip_records from public, anon, authenticated;
revoke truncate, update on public.notes_slip_records from service_role;
-- R6: no policies; reads go through get_notes_slip_record().

create or replace function app.notes_slip_records_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- Only the FK action (print job deleted -> print_job_id set null) may touch a record.
    if pg_trigger_depth() > 1 and new.print_job_id is null
       and (new.id, new.org_id, new.restaurant_id, new.reservation_id, new.guest_id, new.content, new.note_count,
            new.created_by, new.created_at)
           is not distinct from
           (old.id, old.org_id, old.restaurant_id, old.reservation_id, old.guest_id, old.content, old.note_count,
            old.created_by, old.created_at) then
      return new;
    end if;
    raise exception 'notes slip records are append-only' using errcode = '42501';
  end if;
  -- DELETE: only guest erasure, or a cascade from deleting the booking itself.
  if coalesce(current_setting('app.erasure', true), '') = 'on' or pg_trigger_depth() > 1 then
    return old;
  end if;
  raise exception 'notes slip records are deleted only by guest erasure' using errcode = '42501';
end $$;
drop trigger if exists notes_slip_records_protect on public.notes_slip_records;
create trigger notes_slip_records_protect before update or delete on public.notes_slip_records
  for each row execute function app.notes_slip_records_protect();
drop trigger if exists notes_slip_records_no_truncate on public.notes_slip_records;
create trigger notes_slip_records_no_truncate before truncate on public.notes_slip_records
  for each statement execute function app.forbid_truncate();

-- ---------------------------------------------------------------------------
-- 4. Helpers
-- ---------------------------------------------------------------------------
-- R5: notes that may be printed for a booking right now.
create or replace function app.printable_health_notes(p_reservation_id uuid)
returns setof public.reservation_health_notes
language sql stable security definer set search_path = '' as $$
  select h.* from public.reservation_health_notes h
   where h.reservation_id = p_reservation_id and h.purged_at is null
     and coalesce((select c.granted from public.consents c
                    where c.reservation_id = h.reservation_id and c.subject_label = h.seat_label
                      and c.purpose = 'health_data_allergy'
                    order by c.recorded_at desc, (c.id = h.consent_id) limit 1), false)
$$;

-- R6 / OPEN: who may view past records. No staff role until Umair decides; service_role only.
create or replace function app.can_view_notes_slip_records(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_service()
$$;

-- ---------------------------------------------------------------------------
-- 5. RPCs
-- ---------------------------------------------------------------------------
-- The generic RPC cannot create notes slips.
create or replace function public.enqueue_print_job(
  p_restaurant_id uuid, p_printer_id text, p_kind text, p_payload jsonb, p_agent_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_org uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  if p_kind = 'notes_slip' then
    raise exception 'notes slips are printed with enqueue_notes_slip' using errcode = '22023';
  end if;
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  insert into public.print_jobs (org_id, restaurant_id, agent_id, printer_id, kind, payload, created_by)
  values (v_org, p_restaurant_id, p_agent_id, p_printer_id, p_kind, coalesce(p_payload, '{}'), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

-- Host RPC: build the slip server-side, store the record and queue the job in one step.
create or replace function public.enqueue_notes_slip(
  p_reservation_id uuid, p_printer_id text, p_agent_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_org uuid; v_tz text; v_n int; v_job uuid; v_rec uuid; v_content jsonb;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status in ('completed','cancelled','no_show') then
    raise exception 'booking is closed' using errcode = '22023';
  end if;
  select count(*) into v_n from app.printable_health_notes(r.id);
  if v_n = 0 then
    raise exception 'no printable health notes for this booking' using errcode = '22023';
  end if;
  select org_id, timezone into strict v_org, v_tz from public.restaurants where id = r.restaurant_id;
  v_content := jsonb_build_object(
    'tables', coalesce((select jsonb_agg(t.label order by t.label)
                          from public.reservation_tables rt join public.tables t on t.id = rt.table_id
                         where rt.reservation_id = r.id and rt.is_active), '[]'::jsonb),
    'date',  to_char(r.starts_at at time zone v_tz, 'YYYY-MM-DD'),
    'time',  to_char(r.starts_at at time zone v_tz, 'HH24:MI'),
    'notes', (select jsonb_agg(jsonb_build_object(
                       'seat', h.seat_label, 'allergen_code', h.allergen_code, 'allergen', a.name_en,
                       'allergen_ar', a.name_ar, 'severity', h.severity, 'epipen', h.epipen, 'note', h.note)
                     order by h.seat_label)
                from app.printable_health_notes(r.id) h
                left join public.allergen_catalog a on a.code = h.allergen_code));

  insert into public.print_jobs (org_id, restaurant_id, agent_id, printer_id, kind, payload, reservation_id, created_by)
  values (v_org, r.restaurant_id, p_agent_id, p_printer_id, 'notes_slip', '{}', r.id, (select auth.uid()))
  returning id into v_job;
  insert into public.notes_slip_records (org_id, restaurant_id, reservation_id, guest_id, print_job_id,
                                         content, note_count, created_by)
  values (v_org, r.restaurant_id, r.id, r.guest_id, v_job, v_content, v_n, (select auth.uid()))
  returning id into v_rec;

  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (v_org, r.restaurant_id, 'notes_slip_records', v_rec::text, 'INSERT',
          jsonb_build_object('reservation_id', r.id, 'print_job_id', v_job, 'note_count', v_n),
          (select auth.uid()));
  return v_job;
end $$;

-- Agent RPC: the content of a claimed notes slip, read from its record.
create or replace function public.get_notes_slip(p_job_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_agent public.agents; v_content jsonb;
begin
  v_agent := app.current_agent();
  if v_agent.id is null or v_agent.kind <> 'print' then
    raise exception 'not an active print agent' using errcode = '42501';
  end if;
  select s.content into v_content
    from public.print_jobs j join public.notes_slip_records s on s.print_job_id = j.id
   where j.id = p_job_id and j.kind = 'notes_slip' and j.status = 'claimed' and j.claimed_by = v_agent.id;
  if v_content is null then
    raise exception 'job % is not a notes slip claimed by this agent', p_job_id using errcode = 'P0002';
  end if;
  return v_content;
end $$;

-- R6: audited read of a past record (volatile: it writes the audit row).
create or replace function public.get_notes_slip_record(p_record_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s public.notes_slip_records;
begin
  select * into s from public.notes_slip_records where id = p_record_id;
  if s.id is null or not app.can_view_notes_slip_records(s.restaurant_id) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (s.org_id, s.restaurant_id, 'notes_slip_records', s.id::text, 'ACCESS',
          jsonb_build_object('reservation_id', s.reservation_id), (select auth.uid()));
  return jsonb_build_object('id', s.id, 'reservation_id', s.reservation_id, 'created_at', s.created_at,
                            'note_count', s.note_count, 'content', s.content);
end $$;

-- R2: do not keep agent error text for notes slips.
create or replace function public.complete_print_job(p_job_id uuid, p_success boolean, p_error text default null)
returns public.print_jobs language plpgsql security definer set search_path = '' as $$
declare v_agent public.agents; v_job public.print_jobs;
begin
  v_agent := app.current_agent();
  if v_agent.id is null then raise exception 'not an active agent' using errcode = '42501'; end if;
  update public.print_jobs j
     set status = case when p_success then 'done'
                       when j.attempts >= j.max_attempts then 'failed' else 'pending' end,
         error = case when p_success then null
                      when j.kind = 'notes_slip' then 'print failed (detail not stored for notes slips)'
                      else left(p_error, 500) end,
         finished_at = case when p_success or j.attempts >= j.max_attempts then now() end,
         claimed_by = case when p_success or j.attempts >= j.max_attempts then j.claimed_by end,
         claimed_at = case when p_success or j.attempts >= j.max_attempts then j.claimed_at end
   where j.id = p_job_id and j.claimed_by = v_agent.id and j.status = 'claimed'
  returning j.* into v_job;
  if v_job.id is null then
    raise exception 'job % is not claimed by this agent', p_job_id using errcode = 'P0002';
  end if;
  return v_job;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Erasure: also delete slip records and their print jobs (audited, no health text).
--    Same body as 0005.1 plus the slip step, which runs before the guest row is deleted.
-- ---------------------------------------------------------------------------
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
                             'notes_slip_records_deleted', (v_counts ->> 'notes_slip_records_deleted')::int),
          (select auth.uid()), p_reason);

  perform set_config('app.erasure', 'off', true);
  perform set_config('app.audit_redaction', 'off', true);
  return v_counts;
end $$;

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
revoke all on function public.enqueue_notes_slip(uuid, text, uuid), public.get_notes_slip(uuid),
  public.get_notes_slip_record(uuid) from public, anon;
grant execute on function public.enqueue_notes_slip(uuid, text, uuid), public.get_notes_slip(uuid),
  public.get_notes_slip_record(uuid) to authenticated, service_role;
revoke all on function app.printable_health_notes(uuid), app.can_view_notes_slip_records(uuid),
  app.notes_slip_records_protect() from public, anon, authenticated;
revoke all on function public.erase_guest(uuid, text) from public, anon;
grant execute on function public.erase_guest(uuid, text) to authenticated, service_role;

commit;
