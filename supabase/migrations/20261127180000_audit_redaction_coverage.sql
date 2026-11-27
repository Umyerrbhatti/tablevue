-- ============================================================================
-- TableVue · Migration 0007g · Audit redaction coverage (Tariq M-6 follow-up)
-- Runs after 0007f. Idempotent.
-- Staff free text in comps.reason and deposits.waived_reason is redacted like other free text.
-- A catalogue test (0007g suite) fails if an audited table gains a text/jsonb column that is
-- neither redacted nor on the reviewed allowlist (app.audit_text_allowlist).
-- ============================================================================
begin;

create or replace function app.audit_sensitive_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['guest_request','guest_request_original','body','comment','notes','note',
               'allergen_code','severity','epipen_carried','evidence','reason','waived_reason']
$$;

-- Reviewed text columns that are not personal free text (codes, enums, fiscal data, restaurant
-- configuration). Adding a column here is a security-review decision.
create or replace function app.audit_text_allowlist() returns text[]
language sql immutable set search_path = '' as $$
  select array[
    'deposit_policies.currency','deposit_policies.model','deposit_policies.terms_text',
    'deposits.currency','deposits.external_ref','deposits.method','deposits.model','deposits.status',
    'guest_allergens.source','guest_tags.source','reservation_tags.source',
    'invoices.invoice_hash','invoices.invoice_type','invoices.previous_hash','invoices.qr_payload','invoices.zatca_status',
    'reservations.confirmation_code','reservations.source','reservations.status',
    'restaurants.booking_slug','restaurants.cr_number','restaurants.name','restaurants.settings',
    'restaurants.slug','restaurants.timezone','restaurants.vat_number',
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key']
$$;

do $$ declare v_n int; begin
  perform set_config('app.audit_redaction', 'on', true);
  update public.audit_log a set changes = '{"redacted": true}'::jsonb
   where a.changes <> '{"redacted": true}'::jsonb
     and exists (select 1 from unnest(array['reason','waived_reason']) k
                  where a.changes ? k and jsonb_typeof(a.changes -> k) <> 'null'
                    and not (jsonb_typeof(a.changes -> k) = 'object'
                             and ((a.changes -> k) ? 'present' or (a.changes -> k) ? 'changed')));
  get diagnostics v_n = row_count;
  perform set_config('app.audit_redaction', '', true);
  raise notice 'audit rows redacted (reason fields): %', v_n;
end $$;

revoke all on function app.audit_text_allowlist() from public, anon;

commit;
