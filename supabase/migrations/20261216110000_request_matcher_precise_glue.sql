-- ============================================================================
-- TableVue · Migration 0007am · Glued tag-scope terms: the precise rule (Rami TG7h, 16 Dec)
-- Runs after 0007al. Idempotent. READY FOR QA, NOT LIVE.
-- 0007al (Karim's "glued tag term fails closed") flagged real names: "Jainil Patel", "Rajainder",
-- "Michael Halaly", "Shalalah", "Mr Kosherov", "انحلال", "إحلال الطاولة". Those guests would never get
-- messages and their requests would be hidden. Rami's precise rule replaces it:
--   P1 Mask every occurrence of every global tag-scope term in the text (not only whole words), so
--      neither the allergy_terms rows nor Karim's built-in list can see a tag term inside a name.
--      No 'all' allergy pattern contains a tag-scope substring (checked), so masking never removes
--      part of a health word.
--   P2 A request is health iff the masked text matches a health term (Karim's union when his
--      drafts are installed, else the 'all' allergy_terms rows), on the text and with separators
--      turned into spaces.
--   P3 Overlap ("jain"+"nuts" = "jainuts"): app.tag_scope_glued also masks each tag term minus its
--      last or first letter, so a health word sharing a letter with the tag term survives ("nuts").
--   Result: halalpeanut, peanuthalal, halal_peanut, حلالفول سوداني, nuthalalnut, jainuts flagged;
--   names above, "halal only please", Zabiha, Jains, والحلال not flagged. "halalfood" is NOT flagged
--   (nothing health remains after "halal"): consistent with the tag-scope ruling.
-- Single definition (sorts after Karim's 20261211100000); strip_tag_scope_terms is unchanged.
-- ============================================================================
begin;

create or replace function app.health_match(p_org uuid, p_text text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare v boolean := false; s2 text;
begin
  if coalesce(btrim(p_text), '') = '' then return false; end if;
  s2 := regexp_replace(p_text, '[^[:alnum:]]+', ' ', 'g');
  if to_regprocedure('app.tv_has_health_words_org(uuid,text)') is not null then   -- Karim's union
    execute 'select app.tv_has_health_words_org($1, $2) or app.tv_has_health_words_org($1, $3)'
      into v using p_org, p_text, s2;
    return coalesce(v, false);
  end if;
  return exists (
    select 1 from public.allergy_terms t
     where t.is_active and t.scope = 'all' and (t.org_id is null or t.org_id = p_org)
       and (p_text ~* t.pattern or s2 ~* t.pattern));
end $$;
revoke all on function app.health_match(uuid, text) from public, anon, authenticated;

-- p_mode 0: the whole term; 1: the term minus its last letter; 2: minus its first letter.
create or replace function app.mask_tag_terms(p_text text, p_mode int) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v text := coalesce(p_text, ''); t record; w text;
begin
  for t in select regexp_replace(a.pattern, '^\\m', '') as term from public.allergy_terms a
            where a.is_active and a.scope = 'tag' and a.org_id is null loop
    w := case p_mode when 1 then left(t.term, -1) when 2 then right(t.term, -1) else t.term end;
    if length(w) >= 3 then
      v := regexp_replace(v, w, ' ', 'gi');
    end if;
  end loop;
  return v;
end $$;
revoke all on function app.mask_tag_terms(text, int) from public, anon, authenticated;

-- P3: health found only once an overlapping tag term is removed.
create or replace function app.tag_scope_glued(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.health_match(p_org, app.mask_tag_terms(p_text, 1))
      or app.health_match(p_org, app.mask_tag_terms(p_text, 2))
$$;
revoke all on function app.tag_scope_glued(uuid, text) from public, anon, authenticated;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> ''
     and (app.health_match(p_org, app.mask_tag_terms(p_text, 0)) or app.tag_scope_glued(p_org, p_text))
$$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);

commit;
