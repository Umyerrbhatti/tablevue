-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009g.1 (draft) · Tag-scope words are stripped whole-word only (Rami TG7d/e, MS79f)
-- Runs after 20261211090000_message_guard_request_is_health. Idempotent.
-- 0009f's app.strip_tag_scope_terms removed pattern || '[[:alnum:]]*', so a glued token lost its
-- health part too: "halalpeanut", "kosherpeanut", "halalnuts", "حلالفول سوداني" were not flagged and,
-- through request_is_health, reached queued messages (PDPL regression vs 0ed880c's U23).
-- Now a token is dropped only when the tag-scope term IS the token, allowing an Arabic clitic prefix
-- (و ف ب ل ال وال فال بال لل) and a short ending (a ah s i e / ي ه ة ات): "halal", "Zabihah",
-- "والحلال" go; "halalpeanut" stays and is matched (the union still sees the tag row, so an
-- unrecognised glued token fails closed). Separators are kept as they were.
-- Same name and signature as 0009f, so request_is_health is unchanged.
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
                where a.is_active and a.scope = 'tag' and (a.org_id is null or a.org_id = p_org) loop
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

-- Rami TG7f (Low): a tag-scope word glued INSIDE a token ("nuthalalnut") is not stripped (above) and
-- was not matched either: allergy_terms patterns are \m-anchored and "nut" is too short for the stem
-- pass. Fail closed: any tag-scope term found anywhere in a token that was NOT stripped is a hit.
-- Tag rows only ('all' rows keep their anchors: "coconut" must not match \mnut).
create or replace function app.tag_scope_glued(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.allergy_terms a
     where a.is_active and a.scope = 'tag' and (a.org_id is null or a.org_id = p_org)
       and regexp_replace(app.strip_tag_scope_terms(p_org, p_text), '[^[:alnum:]]+', '', 'g')
           ~* regexp_replace(a.pattern, '^\\m', ''))
$$;
revoke all on function app.tag_scope_glued(uuid, text) from public, anon, authenticated;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> ''
     and (app.tv_has_health_words_org(p_org, app.strip_tag_scope_terms(p_org, p_text))
          or app.tag_scope_glued(p_org, p_text))
$$;
revoke all on function app.request_is_health(uuid, text) from public, anon, authenticated;

commit;
