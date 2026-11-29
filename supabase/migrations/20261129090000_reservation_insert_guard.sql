-- ============================================================================
-- TableVue · Migration 0007o · Client inserts create only bookable states (QA, Rami)
-- Runs after 0007n. Idempotent. READY FOR QA, NOT LIVE.
-- Decision (Umair, 29 Nov): a client INSERT into reservations may only create a booking in
-- status pending, booked or confirmed, with arrived_count = 0 and no_show_count = 0. Arrivals,
-- seating and completion then go through check_in_by_token / record_arrival / seat_reservation,
-- so a client cannot skip the seat rules (0007n) by inserting a booking already 'seated'.
-- Walk-ins keep working: insert as confirmed, record_arrival(count), seat_reservation(tables).
-- service_role (imports) is exempt.
-- ============================================================================
begin;

create or replace function app.reservations_insert_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if app.is_service() then return new; end if;
  if new.status not in ('pending','booked','confirmed') then
    raise exception 'a new booking starts as pending, booked or confirmed (got %); arrive and seat it through the RPCs', new.status
      using errcode = '42501';
  end if;
  if coalesce(new.arrived_count, 0) <> 0 or coalesce(new.no_show_count, 0) <> 0 then
    raise exception 'arrivals are recorded by check-in or record_arrival, not on insert' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists reservations_insert_guard on public.reservations;
create trigger reservations_insert_guard before insert on public.reservations
  for each row execute function app.reservations_insert_guard();
revoke all on function app.reservations_insert_guard() from public, anon, authenticated;

commit;
