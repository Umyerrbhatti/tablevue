-- ============================================================================
-- TableVue · Migration 0007r · Notes-slip records: viewers and retention (Umair, 30 Nov)
-- RENUMBERED 16 Dec (was 20261130110000).
-- Runs after 0007o. Idempotent. READY FOR QA, NOT LIVE.
-- !! LEGAL-BLOCKED: the consent wording covering slip retention is approved in principle but
-- !! stays a placeholder until counsel signs off. Tariq reviews the printed-health-data design
-- !! before go-live.
-- Decisions:
--   R1 Past slip records are viewable by managers (and owners). This replaces 0007k (all staff).
--      "Floor manager" is not a role in the schema today; see OPEN below.
--   R2 The full allergy text on a slip record is kept until the guest is erased, and erased with
--      the guest (erase_guest, 0007k). This replaces the 30-day slip purge of 0007l for slip
--      records only; booking-level health notes keep their 30-day purge. Slips for bookings with
--      no guest record stay until the booking is deleted (decided 28 Nov).
-- OPEN: how "floor manager" maps to roles (new role, or the existing manager role).
-- ============================================================================
begin;

create or replace function app.can_view_notes_slip_records(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.is_service() or app.has_role(p_restaurant_id, 'manager')
$$;
revoke all on function app.can_view_notes_slip_records(uuid) from public, anon, authenticated;

-- R2: the 30-day job purges booking notes only; slip records are no longer emptied.
create or replace function app.purge_health_notes() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform set_config('app.health_purge', 'on', true);
  update public.reservation_health_notes h
     set allergen_code = null, severity = null, epipen = null, note = null, purged_at = now()
    from public.reservations r
   where r.id = h.reservation_id and h.purged_at is null and r.ends_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  perform set_config('app.health_purge', '', true);
  return v_n;
end $$;
revoke all on function app.purge_health_notes() from public, anon, authenticated;
grant execute on function app.purge_health_notes() to service_role;

commit;
