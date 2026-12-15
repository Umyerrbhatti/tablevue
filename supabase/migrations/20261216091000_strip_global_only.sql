-- ============================================================================
-- TableVue · Migration 0009g · strip_tag_scope_terms reads global tag-scope rows only (Tariq T-1)
-- Runs after 0009f (draft stage). Idempotent. READY FOR QA, NOT LIVE.
-- Pairs with 0007ak (CHECK scope = 'all' OR org_id IS NULL): even if an org-level tag-scope row
-- existed, it can no longer strip request text before the matcher.
-- ============================================================================
begin;
create or replace function app.strip_tag_scope_terms(p_org uuid, p_text text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v text := coalesce(p_text, ''); t record;
begin
  for t in select a.pattern from public.allergy_terms a
            where a.is_active and a.scope = 'tag' and a.org_id is null loop
    v := regexp_replace(v, t.pattern || '[[:alnum:]]*', ' ', 'gi');
  end loop;
  return v;
end $$;
revoke all on function app.strip_tag_scope_terms(uuid, text) from public, anon, authenticated;
commit;
