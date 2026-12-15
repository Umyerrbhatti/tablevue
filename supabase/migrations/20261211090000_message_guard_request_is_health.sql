-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009g (draft) · Message guard uses the one matcher (app.request_is_health)
-- Runs after 20261210160000_matcher_tag_scope (Idris 0009f). Idempotent.
-- Lead (10 Dec / 15 Dec): tag-scope terms (halal, kosher, zabiha, jain + Arabic, and any allergy_terms
-- row with scope 'tag') must never flag messages. 0009f's request_is_health strips them before
-- calling the union matcher; the message guard and the send-anyway hit check now call it too, so
-- requests and messages share one rule. The containment checks (guest_request echo) and the
-- mixed-script rule are unchanged.
-- Still on the union directly: create_reservation's request_flagged (0009d). It moves to
-- request_is_health in the create_reservation wrapper (B2), which replaces that function.
-- ============================================================================
begin;

create or replace function app.message_outbox_param_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v text; t text; req text; req_trim text; v_rname text; v_org uuid;
begin
  select name, org_id into v_rname, v_org from public.restaurants where id = new.restaurant_id;
  select lower(trim(coalesce(r.guest_request,''))) into req_trim from public.reservations r where r.id = new.reservation_id;
  select lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req from public.reservations r where r.id = new.reservation_id;
  for k, v, t in select key, value #>> '{}', jsonb_typeof(value) from jsonb_each(new.params) loop
    if t not in ('string','number') then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    if length(v) > 200 or v ~ '[\r\n\t]' then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    continue when k = 'restaurant_name' and v = v_rname;
    if app.request_is_health(v_org, v) or app.tv_has_mixed_script(v) then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
  end loop;
  return new;
end $$;

create or replace function app.message_params_health_hit(p_params jsonb, p_restaurant uuid, p_reservation uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare k text; v text; req text; req_trim text; v_rname text; v_org uuid;
begin
  select name, org_id into v_rname, v_org from public.restaurants where id = p_restaurant;
  select lower(trim(coalesce(r.guest_request,''))),
         lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req_trim, req from public.reservations r where r.id = p_reservation;
  for k, v in select key, value #>> '{}' from jsonb_each(p_params) loop
    continue when k = 'restaurant_name' and v = v_rname;
    if app.request_is_health(v_org, v) or app.tv_has_mixed_script(v) then return true; end if;
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then return true; end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then return true; end if;
  end loop;
  return false;
end $$;
revoke all on function app.message_params_health_hit(jsonb, uuid, uuid) from public, anon, authenticated;

commit;
