-- ============================================================================
-- TableVue · Migration 0007al · ONE request matcher for chain and drafts; glued tag-scope words (Rami PDPL)
-- Runs after 0007ak. Idempotent. READY FOR QA, NOT LIVE.
-- Rami (Medium): "halalpeanut", "kosherpeanut", "halalnuts", "halal_peanut", "peanuthalal",
-- "حلالفول سوداني", "nuthalalnut", "jainuts" escaped app.request_is_health (request flag, 30-day purge,
-- message guard) while the tag rule refused them.
-- Lead (16 Dec): Karim's 0009g.1 (2780ca0) redefined the same functions, and whichever migration
-- sorts later silently wins. This migration is the single definition (it sorts after his); it adopts
-- Karim's algorithm unchanged in substance and works with or without his drafts:
--   M1 app.strip_tag_scope_terms: a token is dropped only when a tag-scope term IS the token,
--      allowing an Arabic clitic prefix (و ف ب ل ال وال فال بال لل) and a short ending
--      (a ah s i e / ي ه ة ات): "halal", "Zabihah", "والحلال" go; "halalpeanut" stays. Separators kept.
--   M2 app.tag_scope_glued: a tag-scope term found anywhere in a token that was NOT stripped is a
--      hit (fails closed): "nuthalalnut", "jainuts", "halalfood".
--   M3 app.request_is_health = health match on the stripped text OR tag_scope_glued, where the
--      health match is Karim's union (app.tv_has_health_words_org) when his drafts are installed,
--      else the 'all' allergy_terms rows on the stripped text and its separator-to-space form.
--   Global tag-scope rows only (0007ak CHECK). Karim drops his redefinitions of these three.
-- ============================================================================
begin;

create or replace function app.strip_tag_scope_terms(p_org uuid, p_text text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_out text := ''; piece text; t record; m text[]; v_drop boolean;
begin
  for piece in select (regexp_matches(coalesce(p_text, ''), '[[:alnum:]]+|[^[:alnum:]]+', 'g'))[1] loop
    v_drop := false;
    if piece ~ '^[[:alnum:]]+$' then
      for t in select a.pattern from public.allergy_terms a
                where a.is_active and a.scope = 'tag' and a.org_id is null loop
        m := regexp_match(piece, '^(.*?)(' || t.pattern || ')(.*)$', 'i');
        if m is not null
           and m[1] ~ '^(و|ف|ب|ل|ال|وال|فال|بال|لل)?$'
           and m[array_length(m, 1)] ~* '^(a|ah|s|i|e|ي|ه|ة|ات)?$' then
          v_drop := true; exit;
        end if;
      end loop;
    end if;
    v_out := v_out || case when v_drop then ' ' else piece end;
  end loop;
  return v_out;
end $$;
revoke all on function app.strip_tag_scope_terms(uuid, text) from public, anon, authenticated;

create or replace function app.tag_scope_glued(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.allergy_terms a
     where a.is_active and a.scope = 'tag' and a.org_id is null
       and regexp_replace(app.strip_tag_scope_terms(p_org, p_text), '[^[:alnum:]]+', '', 'g')
           ~* regexp_replace(a.pattern, '^\\m', ''))
$$;
revoke all on function app.tag_scope_glued(uuid, text) from public, anon, authenticated;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare s text; s2 text; v boolean := false;
begin
  if coalesce(btrim(p_text), '') = '' then return false; end if;
  if app.tag_scope_glued(p_org, p_text) then return true; end if;
  s := app.strip_tag_scope_terms(p_org, p_text);
  if to_regprocedure('app.tv_has_health_words_org(uuid,text)') is not null then
    execute 'select app.tv_has_health_words_org($1, $2)' into v using p_org, s;   -- Karim's union
    return coalesce(v, false);
  end if;
  s2 := regexp_replace(s, '[^[:alnum:]]+', ' ', 'g');
  return exists (
    select 1 from public.allergy_terms t
     where t.is_active and t.scope = 'all' and (t.org_id is null or t.org_id = p_org)
       and (s ~* t.pattern or s2 ~* t.pattern));
end $$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);

commit;
