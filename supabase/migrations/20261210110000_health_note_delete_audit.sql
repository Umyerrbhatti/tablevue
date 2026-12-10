-- ============================================================================
-- TableVue · Migration 0007ag · Health-note deletes are audited (L-1, Tariq)
-- Runs after 0007af. Idempotent. READY FOR QA, NOT LIVE.
-- L-1: reservation_health_notes rows can be deleted only by a cascade (the booking deleted, or
-- guest erasure); a direct DELETE is refused (0007b/0007f). Those cascade deletes left no audit
-- row, because health_notes_audit fired on INSERT and UPDATE only. Now every DELETE writes a
-- content-free audit row: note id, booking, seat, whether it was already purged, and the path
-- ('erasure' when app.erasure is on, else 'cascade'). No allergen, severity or note text.
-- The org is taken from the restaurant: on a booking cascade the parent row is already gone.
-- ============================================================================
begin;

create or replace function app.health_notes_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  if tg_op = 'DELETE' then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    select rs.org_id, old.restaurant_id, 'reservation_health_notes', old.id::text, 'DELETE',
           jsonb_build_object('reservation_id', old.reservation_id, 'seat_label', old.seat_label,
                              'purged', old.purged_at is not null,
                              'via', case when coalesce(current_setting('app.erasure', true), '') = 'on'
                                          then 'erasure' else 'cascade' end),
           (select auth.uid())
      from public.restaurants rs where rs.id = old.restaurant_id;
    return null;
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  select r.org_id, new.restaurant_id, 'reservation_health_notes', new.id::text, tg_op,
         jsonb_build_object('reservation_id', new.reservation_id, 'seat_label', new.seat_label,
                            'purged', new.purged_at is not null),
         (select auth.uid())
    from public.reservations r where r.id = new.reservation_id;
  return null;
end $$;
drop trigger if exists health_notes_audit on public.reservation_health_notes;
create trigger health_notes_audit after insert or update or delete on public.reservation_health_notes
  for each row execute function app.health_notes_audit();

commit;
