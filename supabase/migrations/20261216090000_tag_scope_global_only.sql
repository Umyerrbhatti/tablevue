-- ============================================================================
-- TableVue · Migration 0007ak · Tag-scope terms are global only (Tariq MUST FIX T-1, lead ruling (a))
-- Runs after 0007aj. Idempotent. READY FOR QA, NOT LIVE.
-- Tag-scope rows are stripped from text before the request matcher runs (0009f), so an org owner
-- who could add an org-level tag-scope row such as '.' or '\mnut' could switch the health control
-- off for their own org. Tag-scope terms are therefore global only, added by a reviewed
-- migration: CHECK (scope = 'all' OR org_id IS NULL). Org-level rows can still ADD health terms
-- (scope 'all'), which only widens the control (fails closed).
-- ============================================================================
begin;

do $$ begin
  if exists (select 1 from public.allergy_terms where scope = 'tag' and org_id is not null) then
    raise exception 'org-level tag-scope allergy_terms rows exist; remove them before this migration';
  end if;
end $$;
alter table public.allergy_terms drop constraint if exists allergy_terms_tag_scope_global;
alter table public.allergy_terms add constraint allergy_terms_tag_scope_global check (scope = 'all' or org_id is null);

-- Defence in depth: the matchers ignore any org-level tag-scope row even if one existed.
create or replace function app.tag_scope_hit(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> '' and exists (
    select 1 from public.allergy_terms t
     where t.is_active and t.scope = 'tag' and t.org_id is null
       and (p_text ~* t.pattern or regexp_replace(p_text, '[^[:alnum:]]+', '', 'g') ~* t.pattern))
$$;
revoke all on function app.tag_scope_hit(uuid, text) from public, anon, authenticated;

commit;
