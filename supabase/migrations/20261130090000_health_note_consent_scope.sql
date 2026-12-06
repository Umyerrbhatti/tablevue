-- ============================================================================
-- TableVue · Migration 0007p · Health-note consent stays booking-scoped (Tariq H-1)
-- Runs after 0007o. Idempotent. READY FOR QA, NOT LIVE.
-- H-1 (security review a0f0358) feared that erasing a guest cascades to a consent that a
-- health note still references (FK NO ACTION -> 23503 -> erasure rolls back). Verified on
-- 834391f and on 8cdf8f5: it does not happen, because add_health_note() records the consent
-- against the BOOKING (guest_id NULL), which guest erasure never deletes; and since 0007k
-- erase_guest() purges the notes on the guest's bookings. This migration makes that
-- invariant structural so no future path can link a note to a guest-scoped consent.
-- ============================================================================
begin;

create or replace function app.health_note_consent_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.consents c
                  where c.id = new.consent_id and c.guest_id is null
                    and c.reservation_id = new.reservation_id
                    and c.purpose = 'health_data_allergy') then
    raise exception 'a health note needs a booking-scoped health_data_allergy consent for the same booking'
      using errcode = '23514';
  end if;
  return new;
end $$;
drop trigger if exists health_note_consent_guard on public.reservation_health_notes;
create trigger health_note_consent_guard before insert or update of consent_id on public.reservation_health_notes
  for each row execute function app.health_note_consent_guard();
revoke all on function app.health_note_consent_guard() from public, anon, authenticated;

commit;
