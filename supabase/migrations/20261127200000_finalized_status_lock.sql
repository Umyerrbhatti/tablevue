-- ============================================================================
-- TableVue · Migration 0007i · A completed booking with a finalized invoice stays completed (QA P-6)
-- Runs after 0007h. Idempotent.
-- Extends the 0007h lock: once an invoice linked to the reservation is finalized, status cannot
-- leave 'completed' for any role. Reopening would re-hold the table and move covers out of
-- completed in daily_covers. Corrections go through a credit note.
-- ============================================================================
begin;

create or replace function app.reservation_invoice_lock() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.party_size is distinct from old.party_size
      or new.arrived_count is distinct from old.arrived_count
      or new.no_show_count is distinct from old.no_show_count
      or (old.status = 'completed' and new.status is distinct from old.status))
     and exists (select 1 from public.invoices i join public.pos_checks pc on pc.id = i.check_id
                  where pc.reservation_id = old.id and i.finalized_at is not null) then
    raise exception 'invoice_finalized: booking and covers are frozen, correct with a credit note' using errcode = '55000';
  end if;
  return new;
end $$;

commit;
