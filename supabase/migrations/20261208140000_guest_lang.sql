-- ============================================================================
-- TableVue · Migration 0007ac · Guest language for the guest page (lang / dir)
-- Runs after 0007ab. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decision (8 Dec): the guest page hard-codes lang="en". The server decides instead.
--   L1 reservations.guest_lang ('en' | 'ar', null = not given). Staff can set it (column UPDATE,
--      as for other booking fields).
--   L2 create_booking_request(..., p_client_key, p_lang): an 11-argument overload that sets
--      guest_lang from the booking request; the 10-argument version is unchanged (no lang).
--   L3 get_guest_reservation(token) also returns lang (guest_lang, else the restaurant's
--      settings.public.default_lang, else 'en') and dir ('rtl' for ar, else 'ltr'). The original
--      body is kept as app.get_guest_reservation_base and wrapped, so token checks, use
--      counting and the arrived-state redaction stay exactly as they were.
-- ============================================================================
begin;

alter table public.reservations add column if not exists guest_lang text;
alter table public.reservations drop constraint if exists reservations_guest_lang_check;
alter table public.reservations add constraint reservations_guest_lang_check check (guest_lang in ('en','ar'));
grant select (guest_lang) on public.reservations to authenticated;   -- 0007ab column grants do not cover new columns
-- guest_lang is a fixed code ('en'|'ar'), not free text: reviewed for the audit guard (0007g AC01).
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
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key']
$$;
revoke all on function app.audit_text_allowlist() from public, anon;

-- L2
create or replace function public.create_booking_request(
  p_booking_slug text, p_starts_at timestamptz, p_party_size int, p_name text, p_phone text,
  p_email text, p_request text, p_health_consent boolean, p_idempotency_key text,
  p_client_key text, p_lang text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_rest uuid;
begin
  if p_lang is not null and p_lang not in ('en','ar') then raise exception 'invalid_lang' using errcode = '22023'; end if;
  v := public.create_booking_request(p_booking_slug, p_starts_at, p_party_size, p_name, p_phone, p_email,
                                     p_request, p_health_consent, p_idempotency_key, p_client_key);
  select id into v_rest from public.restaurants where booking_slug = p_booking_slug;
  update public.reservations set guest_lang = p_lang
   where restaurant_id = v_rest and confirmation_code = v ->> 'request_ref' and guest_lang is distinct from p_lang;
  return v;
end $$;

-- L3: keep the existing body once, then wrap it.
do $$ begin
  if to_regprocedure('app.get_guest_reservation_base(text)') is null then
    alter function public.get_guest_reservation(text) set schema app;
    alter function app.get_guest_reservation(text) rename to get_guest_reservation_base;
  end if;
end $$;
create or replace function public.get_guest_reservation(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_lang text;
begin
  v := app.get_guest_reservation_base(p_token);
  if v is null then return null; end if;
  select coalesce(r.guest_lang, rest.settings -> 'public' ->> 'default_lang', 'en') into v_lang
    from public.reservation_guest_tokens t join public.reservations r on r.id = t.reservation_id
    join public.restaurants rest on rest.id = r.restaurant_id
   where t.token_hash = app.token_hash(p_token);
  if v_lang not in ('en','ar') then v_lang := 'en'; end if;
  return v || jsonb_build_object('lang', v_lang, 'dir', case when v_lang = 'ar' then 'rtl' else 'ltr' end);
end $$;

revoke all on function app.get_guest_reservation_base(text) from public, anon, authenticated;
-- Same grants as the originals (0006): guest-facing RPCs are called by the edge function only.
revoke all on function public.get_guest_reservation(text) from public, anon, authenticated;
grant execute on function public.get_guest_reservation(text) to service_role;
revoke all on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text, text)
  from public, anon, authenticated;
grant execute on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text, text) to service_role;

commit;
