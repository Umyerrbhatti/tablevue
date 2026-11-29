-- ============================================================================
-- TableVue · Migration 0007l · Health-data retention (Saudi-law review, Tariq's rule)
-- Runs after 0007k. Idempotent.
-- Decision (Umair, 2026-11-28; replaces the withdrawn "keep until erasure" draft):
--   P1 Structured allergy data (code, severity, EpiPen) is kept ONLY on the guest profile
--      (guest_allergens), and ONLY under an explicit "remember for future visits" consent
--      (consents.purpose = 'health_data_allergy_profile').
--   P2 Profile allergies are deleted: 24 months after the later of the record's creation and
--      the guest's last visit (a visit = a booking that reached arrived, seated or completed;
--      cancelled and no-show bookings do not count; Umair Option A, 28 Nov); on withdrawal of that consent (immediately); on erasure (cascade).
--   P3 Free text is deleted after 30 days: all booking-level health
--      notes and notes-slip content, for guest and guestless bookings alike (30 days after the
--      booking ends). Slip records keep a content-free stub (who, when, how many notes).
--   P4 Profile allergies older than 12 months (since creation or last re-confirmation) are
--      flagged reconfirm_due; reconfirm_guest_allergy() clears the flag.
--   P5 LEGAL-BLOCKED: profile free-text notes (guest_allergens.notes) are kept until the guest
--      is deleted (Umair Option B, 28 Nov; replaces the 30-day rule for profile notes only).
--      Booking health notes and slip content keep the 30-day rule. MUST NOT GO LIVE until
--      legal signs off. The "clock starts at first seating after confirmation" part is not
--      built: it is unclear what that clock ends in when notes are kept until deletion.
-- !! LEGAL REVIEW REQUIRED BEFORE GO-LIVE: these rules were sent to legal via the coordinator.
-- !! DEPLOY NOTE (job held, not scheduled): the first retention run DELETES every existing profile allergy that has no
-- !! 'health_data_allergy_profile' consent. Collect consents before scheduling it.
-- Confirmed (Umair, 28 Nov): the 30-day rule covers health-related free text only; general staff
-- notes (reservation_staff_notes) stay out of it.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Consent purpose for "remember for future visits"
-- ---------------------------------------------------------------------------
alter table public.consents drop constraint if exists consents_purpose_check;
alter table public.consents add constraint consents_purpose_check check (purpose in
  ('service','marketing_whatsapp','marketing_email','health_data_allergy','health_data_allergy_profile',
   'feedback_request'));   -- purpose name and list as in Karim's 0008b draft
-- The profile consent belongs to the guest, never to a booking seat.
alter table public.consents drop constraint if exists consents_allergy_profile_guest;
alter table public.consents add constraint consents_allergy_profile_guest
  check (purpose <> 'health_data_allergy_profile' or guest_id is not null);

create or replace function app.allergy_profile_consented(p_guest uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select c.granted from public.consents c
                    where c.guest_id = p_guest and c.purpose = 'health_data_allergy_profile'
                    order by c.recorded_at desc, c.id desc limit 1), false)
$$;

-- ---------------------------------------------------------------------------
-- 2. Profile allergies: consent gate, free-text clock, re-confirmation flag
-- ---------------------------------------------------------------------------
alter table public.guest_allergens add column if not exists notes_recorded_at timestamptz;
alter table public.guest_allergens add column if not exists reconfirmed_at timestamptz;
alter table public.guest_allergens add column if not exists reconfirm_due boolean not null default false;

create or replace function app.guest_allergens_retention_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(current_setting('app.retention', true), '') = 'on' then return new; end if;
  if not app.allergy_profile_consented(new.guest_id) then
    raise exception 'allergy profile needs the guest''s "remember for future visits" consent'
      using errcode = '42501';
  end if;
  if new.notes is not null and (tg_op = 'INSERT' or new.notes is distinct from old.notes) then
    new.notes_recorded_at := now();
  elsif new.notes is null then
    new.notes_recorded_at := null;
  end if;
  return new;
end $$;
drop trigger if exists guest_allergens_retention_before on public.guest_allergens;
create trigger guest_allergens_retention_before before insert or update on public.guest_allergens
  for each row execute function app.guest_allergens_retention_before();

-- P2: withdrawal deletes the profile allergies at once.
create or replace function app.consents_allergy_withdrawal() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.purpose = 'health_data_allergy_profile' and not new.granted and new.guest_id is not null then
    delete from public.guest_allergens where guest_id = new.guest_id;
  end if;
  return null;
end $$;
drop trigger if exists consents_allergy_withdrawal on public.consents;
create trigger consents_allergy_withdrawal after insert on public.consents
  for each row execute function app.consents_allergy_withdrawal();

-- P4: staff re-confirm an allergy with the guest (RLS of the caller applies: invoker).
create or replace function public.reconfirm_guest_allergy(p_allergy_id uuid)
returns timestamptz language plpgsql security invoker set search_path = '' as $$
declare v_at timestamptz;
begin
  update public.guest_allergens set reconfirmed_at = now(), reconfirm_due = false
   where id = p_allergy_id
  returning reconfirmed_at into v_at;
  if v_at is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  return v_at;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Slip records: allow the content purge
-- ---------------------------------------------------------------------------
alter table public.notes_slip_records add column if not exists content_purged_at timestamptz;

create or replace function app.notes_slip_records_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- FK action (print job deleted -> print_job_id set null).
    if pg_trigger_depth() > 1 and new.print_job_id is null
       and (new.id, new.org_id, new.restaurant_id, new.reservation_id, new.guest_id, new.content, new.note_count,
            new.created_by, new.created_at, new.content_purged_at)
           is not distinct from
           (old.id, old.org_id, old.restaurant_id, old.reservation_id, old.guest_id, old.content, old.note_count,
            old.created_by, old.created_at, old.content_purged_at) then
      return new;
    end if;
    -- 0007l purge: content replaced by the stub, nothing else changes.
    if coalesce(current_setting('app.health_purge', true), '') = 'on'
       and new.content = '{"expired": true}'::jsonb and new.content_purged_at is not null
       and (new.id, new.org_id, new.restaurant_id, new.reservation_id, new.guest_id, new.print_job_id,
            new.note_count, new.created_by, new.created_at)
           is not distinct from
           (old.id, old.org_id, old.restaurant_id, old.reservation_id, old.guest_id, old.print_job_id,
            old.note_count, old.created_by, old.created_at) then
      return new;
    end if;
    raise exception 'notes slip records are append-only' using errcode = '42501';
  end if;
  if coalesce(current_setting('app.erasure', true), '') = 'on' or pg_trigger_depth() > 1 then
    return old;
  end if;
  raise exception 'notes slip records are deleted only by guest erasure' using errcode = '42501';
end $$;

-- ---------------------------------------------------------------------------
-- 4. P3: the 30-day purge covers booking notes AND slip content, guest or not.
-- ---------------------------------------------------------------------------
create or replace function app.purge_health_notes() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int; v_s int;
begin
  perform set_config('app.health_purge', 'on', true);
  update public.reservation_health_notes h
     set allergen_code = null, severity = null, epipen = null, note = null, purged_at = now()
    from public.reservations r
   where r.id = h.reservation_id and h.purged_at is null and r.ends_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  update public.notes_slip_records s
     set content = '{"expired": true}'::jsonb, content_purged_at = now()
    from public.reservations r
   where r.id = s.reservation_id and s.content_purged_at is null and r.ends_at < now() - interval '30 days';
  get diagnostics v_s = row_count;
  perform set_config('app.health_purge', '', true);
  return v_n + v_s;
end $$;

-- ---------------------------------------------------------------------------
-- 5. P1/P2/P3/P4: nightly profile retention
-- ---------------------------------------------------------------------------
create or replace function app.retain_allergy_profiles() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb := '{}'; n int;
begin
  perform set_config('app.retention', 'on', true);
  -- P1 safety net: no current consent -> delete.
  delete from public.guest_allergens ga where not app.allergy_profile_consented(ga.guest_id);
  get diagnostics n = row_count; v := v || jsonb_build_object('deleted_no_consent', n);
  -- P2: 24 months since the later of creation and the last visit.
  delete from public.guest_allergens ga
   where greatest(ga.created_at,
                  coalesce((select max(r.starts_at) from public.reservations r
                             where r.guest_id = ga.guest_id and r.status in ('arrived','seated','completed')),
                           '-infinity'::timestamptz))
         < now() - interval '24 months';
  get diagnostics n = row_count; v := v || jsonb_build_object('deleted_no_visit_24m', n);
  -- P5 LEGAL-BLOCKED: profile notes are no longer cleared after 30 days (kept until guest deletion).
  -- P4: re-confirmation flag after 12 months.
  update public.guest_allergens set reconfirm_due = true
   where not reconfirm_due and coalesce(reconfirmed_at, created_at) < now() - interval '12 months';
  get diagnostics n = row_count; v := v || jsonb_build_object('flagged_reconfirm', n);
  perform set_config('app.retention', '', true);
  return v;
end $$;

-- HOLD (Umair, 28 Nov): app.retain_allergy_profiles() is deliberately NOT scheduled. Its first run
-- deletes every profile allergy without a 'health_data_allergy_profile' consent. Enable it in
-- production only after consents have been collected.
do $$ begin
  raise notice 'app.retain_allergy_profiles is NOT scheduled (hold until consents are collected; deploy checklist)';
end $$;

revoke all on function app.allergy_profile_consented(uuid), app.guest_allergens_retention_before(),
  app.consents_allergy_withdrawal(), app.retain_allergy_profiles(), app.purge_health_notes()
  from public, anon, authenticated;
grant execute on function app.retain_allergy_profiles(), app.purge_health_notes() to service_role;
revoke all on function public.reconfirm_guest_allergy(uuid) from public, anon;
grant execute on function public.reconfirm_guest_allergy(uuid) to authenticated;

commit;
