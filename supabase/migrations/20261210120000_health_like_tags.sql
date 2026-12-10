-- ============================================================================
-- TableVue · Migration 0007ah · Health-like tag names refused on save (G4c, lead ruling 10 Dec)
-- Runs after 0007ag. Idempotent. READY FOR QA, NOT LIVE. Required for MVP (not client-only).
--   T1 tags_protect refuses a non-system tag whose name the health matcher flags, on INSERT and
--      on rename (22023 'health_like_tag'), for clients and service_role alike. The matcher is
--      app.request_is_health (with Karim's union after 0009e: built-in rules + allergy_terms,
--      Arabic normalisation, separator stripping) plus the mixed-script (homoglyph) rule
--      app.tv_has_mixed_script when it exists. Same rules as the request flag and messages.
--   T2 System tags (Allergy, VIP) are unchanged.
--   T3 One-off audit: app.health_like_tags() lists existing non-system tags that the rule would
--      refuse (id, org, name, created_at, archived). It deletes nothing; service_role only.
-- Note: the union matcher fails closed and flags dietary/religious words such as "halal". Lead ruling
-- (10 Dec): keep the refusal, no allowlist exception; the message points to the allergy and
-- dietary panel.
-- ============================================================================
begin;

create or replace function app.tag_name_is_health(p_org uuid, p_name text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare v boolean := false;
begin
  if app.request_is_health(p_org, p_name) then return true; end if;
  if to_regprocedure('app.tv_has_mixed_script(text)') is not null then
    execute 'select app.tv_has_mixed_script($1)' into v using p_name;
  end if;
  return coalesce(v, false);
end $$;
revoke all on function app.tag_name_is_health(uuid, text) from public, anon;
-- tags_protect runs as the caller (invoker), so the caller needs it; it returns only a boolean.
grant execute on function app.tag_name_is_health(uuid, text) to authenticated, service_role;

create or replace function app.tags_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  -- T1 (G4c): applies to everyone, service_role included, for non-system tags.
  if tg_op in ('INSERT','UPDATE') and not coalesce(new.is_system, false)
     and (tg_op = 'INSERT' or new.name is distinct from old.name)
     and app.tag_name_is_health(new.org_id, new.name) then
    raise exception 'health_like_tag: health and dietary details belong in the per-seat allergy and dietary panel, not in tags'
      using errcode = '22023';
  end if;
  if app.is_service() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'INSERT' then
    if new.is_system or new.system_key is not null then
      raise exception 'system tags are managed by TableVue' using errcode = '42501';
    end if;
    new.created_by := (select auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    new.org_id := old.org_id;
    new.is_system := old.is_system;
    new.system_key := old.system_key;
    if old.is_system and (new.name is distinct from old.name or new.archived_at is not null) then
      raise exception 'system tags cannot be renamed or archived' using errcode = '42501';
    end if;
    return new;
  else
    if old.is_system then
      raise exception 'system tags cannot be deleted' using errcode = '42501';
    end if;
    return old;
  end if;
end $$;

-- T3
create or replace function app.health_like_tags()
returns table (tag_id uuid, org_id uuid, name text, created_at timestamptz, archived boolean)
language sql stable security definer set search_path = '' as $$
  select t.id, t.org_id, t.name, t.created_at, t.archived_at is not null
    from public.tags t
   where not t.is_system and app.tag_name_is_health(t.org_id, t.name)
   order by t.org_id, t.name
$$;
revoke all on function app.health_like_tags() from public, anon, authenticated;
grant execute on function app.health_like_tags() to service_role;

commit;
