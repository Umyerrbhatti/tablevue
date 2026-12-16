-- ============================================================================
-- TableVue · Migration 0007ap · Reconcile the waitlist (0007q/q2) and slips (0007r/r2) with the MVP stack
-- Runs after 20261216143000. Idempotent. READY FOR QA, NOT LIVE.
-- The four waitlist/slips migrations were renumbered after the stack (they were never merged), so
-- Supabase applies them in the intended order. This migration settles what they and the stack both
-- define (merge note, lead 9 Dec: "whichever lands second carries the union"):
--   R1 app.audit_text_allowlist = the stack's list (incl. request_resolved_seat, guest_lang) plus
--      'waitlist_entries.status' (0007q).
--   R2 app.audit_sensitive_keys = 0007e's keys plus 'phone_e164', 'party_name', 'phone_last4' (0007q/q2).
--   R3 seat_waitlist_entry books through create_staff_reservation (source 'walk_in'), so a seated
--      walk-in from the waitlist obeys the cover cap, the manager override, the back-date rule and
--      covers_outside_service like every other staff booking (0007z: no raw staff INSERT path).
--      A host over the cap gets 22023 over_cover_cap; a manager can seat with an override reason.
--   app.purge_health_notes stays as 0007r2 defines it (guestless slips purged at 30 days, S-a).
-- ============================================================================
begin;

-- R1
create or replace function app.audit_text_allowlist() returns text[]
language sql immutable set search_path = '' as $$
  select array[
    'deposit_policies.currency','deposit_policies.model','deposit_policies.terms_text',
    'deposits.currency','deposits.external_ref','deposits.method','deposits.model','deposits.status',
    'guest_allergens.source','guest_tags.source','reservation_tags.source',
    'invoices.invoice_hash','invoices.invoice_type','invoices.previous_hash','invoices.qr_payload','invoices.zatca_status',
    'reservations.cancelled_by',
    'reservations.confirmation_code','reservations.source','reservations.status','reservations.request_resolved_seat',
    'reservations.guest_lang',
    'restaurants.booking_slug','restaurants.cr_number','restaurants.name','restaurants.settings',
    'restaurants.slug','restaurants.timezone','restaurants.vat_number',
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key',
    'waitlist_entries.status']
$$;
revoke all on function app.audit_text_allowlist() from public, anon;

-- R2
create or replace function app.audit_sensitive_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['guest_request','guest_request_original','body','comment','notes','note',
               'allergen_code','severity','epipen_carried','evidence','reason','waived_reason',
               'phone_e164','party_name','phone_last4']
$$;

-- R3
create or replace function public.seat_waitlist_entry(p_entry_id uuid, p_table_ids uuid[], p_idempotency_key text,
                                                      p_override_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.waitlist_entries; v_res uuid; v_seat jsonb; v_created jsonb;
begin
  select * into w from public.waitlist_entries where id = p_entry_id for update;
  if w.id is null or not app.has_role(w.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if w.status not in ('waiting','notified') then raise exception 'entry is %', w.status using errcode = '22023'; end if;
  v_created := public.create_staff_reservation(w.restaurant_id, now(), w.party_size, 'wl-create-' || w.id::text,
                                               null, 'walk_in', null, null, p_override_reason);
  v_res := (v_created ->> 'reservation_id')::uuid;
  perform public.record_arrival(v_res, w.party_size, 'wl-arrive-' || w.id::text);
  v_seat := public.seat_reservation(v_res, p_table_ids, p_idempotency_key);
  update public.table_sessions set waitlist_entry_id = w.id
   where reservation_id = v_res and cleared_at is null;
  update public.waitlist_entries set status = 'seated', closed_at = now(), reservation_id = v_res where id = w.id;
  return jsonb_build_object('result', 'seated', 'reservation_id', v_res, 'seat', v_seat);
end $$;
drop function if exists public.seat_waitlist_entry(uuid, uuid[], text);
revoke all on function public.seat_waitlist_entry(uuid, uuid[], text, text) from public, anon;
grant execute on function public.seat_waitlist_entry(uuid, uuid[], text, text) to authenticated;

commit;
