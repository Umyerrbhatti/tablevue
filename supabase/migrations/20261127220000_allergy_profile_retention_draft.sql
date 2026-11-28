-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production. Legal review gates go-live.
-- TableVue · Migration 0008b (draft) · Allergy data on the guest profile: consent and retention
-- Runs after 0008 (20261127210000). Idempotent.
--
-- Rule (Umair, 2026-11-28; see docs/messaging/consent_wording_v1.md section 3):
--   * Structured allergy data stays on the guest profile ONLY with a separate, explicit
--     "remember for future visits" consent (purpose health_data_allergy_profile).
--   * Profile allergy data is deleted after 24 months without a visit, on withdrawal of that
--     consent, or on erasure (erasure already cascades from guests).
--   * Free text is cleared after 30 days: guest_allergens.notes here; companion notes in
--     reservation_health_notes are already purged after 30 days by 0007b.
-- OPEN (docs/messaging/OPEN_QUESTIONS.md Q13-Q16): what counts as a visit, how to handle legacy
-- rows that have no consent, whether 30 days for profile notes runs from created_at, and scheduling.
-- ============================================================================
begin;

-- 1. New consent purpose
alter table public.consents drop constraint if exists consents_purpose_check;
alter table public.consents add constraint consents_purpose_check check (purpose in
  ('service','marketing_whatsapp','marketing_email','health_data_allergy','health_data_allergy_profile',
   'feedback_request'));

-- 2. No profile allergy row without a granted "remember" consent (latest consent row wins)
create or replace function app.guest_allergens_consent_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not app.consent_granted(new.guest_id, 'health_data_allergy_profile') then
    raise exception 'allergy_profile_consent_required' using errcode = '23514';
  end if;
  return new;
end $$;
create or replace trigger guest_allergens_consent_guard before insert or update of guest_id, allergen_code, severity
  on public.guest_allergens for each row execute function app.guest_allergens_consent_guard();

-- 3. Withdrawal deletes the guest's profile allergy data at once
create or replace function app.consents_allergy_withdrawal() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.purpose = 'health_data_allergy_profile' and not new.granted and new.guest_id is not null then
    delete from public.guest_allergens where guest_id = new.guest_id;
  end if;
  return null;
end $$;
create or replace trigger consents_allergy_withdrawal after insert on public.consents
  for each row execute function app.consents_allergy_withdrawal();

-- 4. Retention purge. Not scheduled here (pg_cron is not stubbed locally; OPEN Q16).
--    Returns a summary; no allergy content is written to the result or the audit log.
create or replace function app.purge_allergy_profiles() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_no_consent int; v_stale int; v_notes int;
begin
  -- a) rows whose guest has no granted "remember" consent (legacy data; OPEN Q14)
  delete from public.guest_allergens ga
   where not app.consent_granted(ga.guest_id, 'health_data_allergy_profile');
  get diagnostics v_no_consent = row_count;

  -- b) 24 months without a visit. A visit = a reservation that reached arrived/seated/completed
  --    (OPEN Q13). With no visit at all, the clock starts at created_at.
  delete from public.guest_allergens ga
   where coalesce((select max(r.starts_at) from public.reservations r
                    where r.guest_id = ga.guest_id and r.status in ('arrived','seated','completed')),
                  ga.created_at) < now() - interval '24 months';
  get diagnostics v_stale = row_count;

  -- c) free text on the profile row is cleared 30 days after it was recorded (OPEN Q15)
  update public.guest_allergens set notes = null
   where notes is not null and created_at < now() - interval '30 days';
  get diagnostics v_notes = row_count;

  return jsonb_build_object('deleted_no_consent', v_no_consent, 'deleted_24_months', v_stale,
                            'notes_cleared', v_notes);
end $$;

revoke all on function app.guest_allergens_consent_guard(), app.consents_allergy_withdrawal(),
                       app.purge_allergy_profiles() from public, anon, authenticated;
grant execute on function app.purge_allergy_profiles() to service_role;
commit;
