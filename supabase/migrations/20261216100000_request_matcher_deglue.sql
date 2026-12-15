-- ============================================================================
-- TableVue · Migration 0007al · Request matcher sees health words glued to tag-scope words (Rami PDPL, Medium)
-- Runs after 0007ak. Idempotent. READY FOR QA, NOT LIVE.
-- "halalpeanut", "kosherpeanut", "halalnuts", "halal_peanut" returned false from
-- app.request_is_health while the tag rule refused them: stripping consumed the glued health
-- word (pattern || '[[:alnum:]]*'), and on the chain '\mpeanut' cannot match inside a word.
--   D1 app.strip_tag_scope_terms removes ONLY the tag-scope word itself (global rows), wherever it
--      occurs, never the letters glued to it: "halalpeanut" -> " peanut", "peanuthalal" ->
--      "peanut ", "حلالفول" -> " فول". (Chain only: Karim's drafts redefine this function with
--      his whole-word rule, 0009g.1 on karim/tag-strip-whole-word, which fails closed through
--      his built-in list.)
--   D2 app.request_is_health ('all' rows) matches the raw text, the stripped text and the stripped
--      text with separators turned into spaces ("_peanut" -> " peanut"). Tag-scope words alone
--      still never flag a request ("halal only please" stays false).
--   D3 Fail closed on glued tag words (Rami's over-strip check): a word with a tag-scope term glued
--      to other letters ("halalfood", "jainuts") flags the request, matching Karim's whole-word
--      rule on the drafts. Trade-off accepted there too: "halalfood" is flagged.
-- ============================================================================
begin;

create or replace function app.strip_tag_scope_terms(p_org uuid, p_text text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v text := coalesce(p_text, ''); t record;
begin
  for t in select a.pattern from public.allergy_terms a
            where a.is_active and a.scope = 'tag' and a.org_id is null loop
    -- wherever it occurs (leading \m dropped), so both "halalpeanut" and "peanuthalal" un-glue
    v := regexp_replace(v, regexp_replace(t.pattern, '^\\m', ''), ' ', 'gi');
  end loop;
  return v;
end $$;
revoke all on function app.strip_tag_scope_terms(uuid, text) from public, anon, authenticated;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare s text; s2 text;
begin
  if coalesce(btrim(p_text), '') = '' then return false; end if;
  s := app.strip_tag_scope_terms(p_org, p_text);
  s2 := regexp_replace(s, '[^[:alnum:]]+', ' ', 'g');
  -- D3 fail closed (as Karim's whole-word rule on the drafts): a word in which a tag-scope term is
  -- glued to other letters ("halalfood", "jainuts", "حلالفول") is treated as health, so an overlap
  -- such as "jain"+"nuts" can never weaken a health term. A short ending is allowed
  -- ("zabiha", "zabihah", "jains").
  if exists (select 1
               from regexp_split_to_table(p_text, '[^[:alnum:]]+') w(tok),
                    public.allergy_terms a
              where a.is_active and a.scope = 'tag' and a.org_id is null and w.tok <> ''
                and w.tok ~* regexp_replace(a.pattern, '^\\m', '')
                and w.tok !~* ('^' || regexp_replace(a.pattern, '^\\m', '') || '[[:alpha:]]{0,2}$')) then
    return true;
  end if;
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
