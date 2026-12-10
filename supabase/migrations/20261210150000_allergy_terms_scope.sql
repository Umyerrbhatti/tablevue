-- ============================================================================
-- TableVue · Migration 0007aj · allergy_terms scope: 'all' or 'tag' (lead final ruling, 10 Dec 06:40)
-- Runs after 0007ai. Idempotent. READY FOR QA, NOT LIVE.
-- Halal, kosher, zabiha, jain and their Arabic equivalents are TAG-SCOPE ONLY: tags refuse them
-- (PDPL special category), but they never flag guest requests or messages ("halal only please"
-- must not hide the request or affect seating). This supersedes the 0007ai side effect.
--   S1 allergy_terms.scope ('all' default | 'tag'); the 0007ai religious-diet rows are 'tag'.
--   S2 app.request_is_health (request flag, staff-note notice, 30-day purge) reads 'all' rows only.
--      With Karim's drafts, 0009f applies the same rule to the union matcher.
--   S3 app.tag_name_is_health = request rule OR any 'tag' row OR the mixed-script rule.
--   get_allergy_terms keeps its shape (pattern, language): 0007ab redefines it on every chain run.
-- ============================================================================
begin;

alter table public.allergy_terms add column if not exists scope text not null default 'all';
alter table public.allergy_terms drop constraint if exists allergy_terms_scope_check;
alter table public.allergy_terms add constraint allergy_terms_scope_check check (scope in ('all','tag'));
update public.allergy_terms set scope = 'tag'
 where org_id is null and pattern in ('\mhalal','\mkosher','\mzabih','\mjain','حلال','كوشر','ذبيحة') and scope <> 'tag';

-- S2 (chain version; 0009f redefines it on top of Karim's union)
create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> '' and exists (
    select 1 from public.allergy_terms t
     where t.is_active and t.scope = 'all' and (t.org_id is null or t.org_id = p_org) and p_text ~* t.pattern)
$$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

-- Tag-scope terms only (used by the tag rule, and by 0009f to strip them before request matching).
create or replace function app.tag_scope_hit(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> '' and exists (
    select 1 from public.allergy_terms t
     where t.is_active and t.scope = 'tag' and (t.org_id is null or t.org_id = p_org)
       and (p_text ~* t.pattern or regexp_replace(p_text, '[^[:alnum:]]+', '', 'g') ~* t.pattern))
$$;
revoke all on function app.tag_scope_hit(uuid, text) from public, anon, authenticated;

-- S3
create or replace function app.tag_name_is_health(p_org uuid, p_name text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare v boolean := false;
begin
  if app.request_is_health(p_org, p_name) or app.tag_scope_hit(p_org, p_name) then return true; end if;
  if to_regprocedure('app.tv_has_mixed_script(text)') is not null then
    execute 'select app.tv_has_mixed_script($1)' into v using p_name;
  end if;
  return coalesce(v, false);
end $$;
revoke all on function app.tag_name_is_health(uuid, text) from public, anon;
grant execute on function app.tag_name_is_health(uuid, text) to authenticated, service_role;

-- Re-flag live requests under the narrower request rule (purged stubs keep their flag).
update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);

commit;
