-- ============================================================================
-- TableVue · Migration 0007h · Covers frozen once the invoice is final (Tariq, defence in depth)
-- Runs after 0007g. Idempotent.
-- When any invoice linked to the reservation (invoices -> pos_checks.reservation_id) has
-- finalized_at set, party_size, arrived_count and no_show_count cannot change for ANY role,
-- the owner and service_role included. No bypass flag. Corrections go through a credit note.
-- A genuine data fix is a reviewed migration that drops and re-creates this trigger in one
-- transaction and writes an audit_log row (see README runbook).
-- ============================================================================
begin;

create or replace function app.reservation_invoice_lock() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.party_size is distinct from old.party_size
      or new.arrived_count is distinct from old.arrived_count
      or new.no_show_count is distinct from old.no_show_count)
     and exists (select 1 from public.invoices i join public.pos_checks pc on pc.id = i.check_id
                  where pc.reservation_id = old.id and i.finalized_at is not null) then
    raise exception 'invoice_finalized: covers are frozen, correct with a credit note' using errcode = '55000';
  end if;
  return new;
end $$;
drop trigger if exists reservations_invoice_lock on public.reservations;
create trigger reservations_invoice_lock before update on public.reservations
  for each row execute function app.reservation_invoice_lock();
revoke all on function app.reservation_invoice_lock() from public, anon, authenticated;

commit;
