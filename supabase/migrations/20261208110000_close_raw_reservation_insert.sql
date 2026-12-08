-- ============================================================================
-- TableVue · Migration 0007z · Staff create bookings only through create_staff_reservation
-- Runs after 0007y. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decision (8 Dec, Rami gate AV1/AV2): raw INSERT on reservations is closed for clients.
-- Every staff booking, walk-ins included (source 'walk_in'), goes through
-- create_staff_reservation, so the cover cap, the manager override and the 2 h back-date limit
-- cannot be skipped. Online requests keep their own SECURITY DEFINER path; service_role
-- (imports) is unaffected. UPDATE and DELETE grants are unchanged.
-- ============================================================================
begin;
revoke insert on public.reservations from authenticated;
commit;
