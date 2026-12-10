-- ============================================================================
-- TableVue · Migration 0009e · One health matcher for stored flags, live checks and messages
-- Runs after 0009d (Karim, 20261208090000_health_matcher_allergy_terms) and 0007ae.
-- Idempotent. READY FOR QA, NOT LIVE. Integration branch (Idris stack + c71f17f).
-- Tariq (merge condition, Medium) and lead decisions B3 (9 Dec):
--   M1 app.request_is_health(org, text) := app.tv_has_health_words_org(org, text): the built-in
--      matcher (normalisation, separator stripping, mixed script) UNION allergy_terms. It now
--      drives reservations.guest_request_flagged, the staff-note notice (0007ab D-a) and the
--      30-day purge (0007v D5), so they agree with create_reservation's request_flagged and the
--      message guard. The union fails closed ("coconut milk" is flagged via "milk").
--   M2 Backfill: every live request is re-flagged with the union (flags can only widen for text
--      the old rule matched). Purged stubs keep their flag.
--   M3 public.check_health_text(restaurant, text) -> boolean: the iPad's live warning asks the
--      server (host+, rate limited 120/min per user, text up to 2000 chars). The stored flag and
--      create_reservation's request_flagged stay authoritative; get_allergy_terms is for admin
--      and display only (it cannot express the built-in rules).
-- ============================================================================
begin;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> '' and app.tv_has_health_words_org(p_org, p_text)
$$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

-- M2: the reservations_flag_request trigger recomputes the flag when it changes.
update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);

-- M3
create or replace function public.check_health_text(p_restaurant_id uuid, p_text text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_org uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if p_text is not null and length(p_text) > 2000 then raise exception 'text_too_long' using errcode = '22023'; end if;
  perform app.rate_limit('health-check:' || coalesce((select auth.uid())::text, 'service'), 120, interval '1 minute');
  select org_id into v_org from public.restaurants where id = p_restaurant_id;
  return app.request_is_health(v_org, p_text);
end $$;
revoke all on function public.check_health_text(uuid, text) from public, anon;
grant execute on function public.check_health_text(uuid, text) to authenticated;

commit;
