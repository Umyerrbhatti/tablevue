-- ============================================================================
-- TableVue · Migration 0007ae · allergy_terms write guard (Tariq, merge condition on c71f17f)
-- Runs after 0007ad. Idempotent. READY FOR QA, NOT LIVE.
-- Every allergy_terms pattern runs against guest text in the matcher (request flags, staff-note
-- notice, message guard), so a bad pattern is a slow-input risk. On INSERT/UPDATE:
--   * pattern length 1-120 characters;
--   * it must compile as a PostgreSQL regex (invalid -> 22023 'invalid_pattern');
--   * back-references (\1-\9) are refused: they force PostgreSQL's regex engine onto its slow
--     backtracking path. PostgreSQL's engine does not otherwise blow up on nested quantifiers.
-- Existing rows are checked here: the migration fails if any current row breaks the rule.
-- ============================================================================
begin;

create or replace function app.allergy_terms_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.pattern is null or length(new.pattern) not between 1 and 120 then
    raise exception 'invalid_pattern: length must be 1-120' using errcode = '22023';
  end if;
  if new.pattern ~ '\\[1-9]' then
    raise exception 'invalid_pattern: back-references are not allowed' using errcode = '22023';
  end if;
  begin
    perform '' ~* new.pattern;
  exception when invalid_regular_expression then
    raise exception 'invalid_pattern: does not compile' using errcode = '22023';
  end;
  return new;
end $$;
drop trigger if exists allergy_terms_guard on public.allergy_terms;
create trigger allergy_terms_guard before insert or update of pattern on public.allergy_terms
  for each row execute function app.allergy_terms_guard();
revoke all on function app.allergy_terms_guard() from public, anon, authenticated;

do $$ begin
  if exists (select 1 from public.allergy_terms where length(pattern) not between 1 and 120 or pattern ~ '\\[1-9]') then
    raise exception 'existing allergy_terms rows break the pattern rule; fix them first';
  end if;
end $$;

commit;
