-- ============================================================================
-- TableVue · Migration 0009f · Tag-scope terms on top of Karim's union matcher; check_health_text context
-- Runs after 0009e (draft stage, with Karim's drafts). Idempotent. READY FOR QA, NOT LIVE.
-- Lead final ruling (10 Dec 06:40): religious-diet words are tag-scope only.
--   F1 app.request_is_health(org, text) = Karim's union applied to the text with tag-scope terms
--      removed first. Karim's built-in list contains "halal" (message guard), so filtering
--      allergy_terms by scope alone is not enough; stripping the tag-scope words keeps
--      "halal only please" unflagged while "halal, nut allergy" is still flagged.
--      OPEN for Karim: his message guard calls app.tv_has_health_words_org directly, so it still
--      refuses "halal" in message params; per the ruling it should call app.request_is_health.
--   F2 public.check_health_text(restaurant, text, p_context 'request'|'tag' default 'request'):
--      'request' -> the request rule (advisory warning on the iPad; never blocks seating);
--      'tag' -> the tag rule (what tags_protect enforces). Replaces the 2-argument version.
-- ============================================================================
begin;

create or replace function app.strip_tag_scope_terms(p_org uuid, p_text text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v text := coalesce(p_text, ''); t record;
begin
  for t in select a.pattern from public.allergy_terms a
            where a.is_active and a.scope = 'tag' and (a.org_id is null or a.org_id = p_org) loop
    v := regexp_replace(v, t.pattern || '[[:alnum:]]*', ' ', 'gi');
  end loop;
  return v;
end $$;
revoke all on function app.strip_tag_scope_terms(uuid, text) from public, anon, authenticated;

-- F1
create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> ''
     and app.tv_has_health_words_org(p_org, app.strip_tag_scope_terms(p_org, p_text))
$$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);

-- F2
drop function if exists public.check_health_text(uuid, text);
create or replace function public.check_health_text(p_restaurant_id uuid, p_text text, p_context text default 'request')
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_org uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if p_context is null or p_context not in ('request','tag') then raise exception 'invalid_context' using errcode = '22023'; end if;
  if p_text is not null and length(p_text) > 2000 then raise exception 'text_too_long' using errcode = '22023'; end if;
  perform app.rate_limit('health-check:' || coalesce((select auth.uid())::text, 'service'), 120, interval '1 minute');
  select org_id into v_org from public.restaurants where id = p_restaurant_id;
  return case p_context when 'tag' then app.tag_name_is_health(v_org, p_text) else app.request_is_health(v_org, p_text) end;
end $$;
revoke all on function public.check_health_text(uuid, text, text) from public, anon;
grant execute on function public.check_health_text(uuid, text, text) to authenticated;

commit;
