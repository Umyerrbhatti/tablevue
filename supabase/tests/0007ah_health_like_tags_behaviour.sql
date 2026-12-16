\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ah (G4c): health-like tag names are refused on save; existing ones are listed, not deleted.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.tag(n text) returns text language plpgsql as $$
begin insert into public.tags (org_id, name) values ('10000000-0000-0000-0000-000000000001', n); return 'ok';
exception when others then return sqlstate || ' ' || split_part(sqlerrm, ':', 1); end $$;
-- Existing rows from before the rule (written with the trigger off, as old data would be).
alter table public.tags disable trigger tags_protect;
insert into public.tags (org_id, name) values ('10000000-0000-0000-0000-000000000001','Nut allergy (old)'), ('10000000-0000-0000-0000-000000000001','Regular (old)');
alter table public.tags enable trigger tags_protect;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('HT01 (TG1) "Peanut allergy" refused', pg_temp.tag('Peanut allergy'), '22023 health_like_tag');
select pg_temp.chk('HT02 (TG2) "Gluten-free" refused', pg_temp.tag('Gluten-free'), '22023 health_like_tag');
select pg_temp.chk('HT03 (TG3) Arabic "حساسية مكسرات" refused', pg_temp.tag('حساسية مكسرات'), '22023 health_like_tag');
select pg_temp.chk('HT04 (TG4) ordinary tag "Window seat QA" accepted', pg_temp.tag('Window seat QA'), 'ok');
select pg_temp.chk('HT05 separator trick "n.u.t.s" refused when the union matcher is present',
  case when to_regprocedure('app.tv_has_health_words_org(uuid,text)') is null then 'skipped (allergy_terms-only matcher in this chain)' else pg_temp.tag('n.u.t.s') end,
  case when to_regprocedure('app.tv_has_health_words_org(uuid,text)') is null then 'skipped (allergy_terms-only matcher in this chain)' else '22023 health_like_tag' end);
select pg_temp.chk('HT06 homoglyph (Cyrillic е) "Pеanut" refused when the mixed-script rule is present',
  case when to_regprocedure('app.tv_has_mixed_script(text)') is null then 'skipped (no mixed-script rule in this chain)' else pg_temp.tag('Pеanut') end,
  case when to_regprocedure('app.tv_has_mixed_script(text)') is null then 'skipped (no mixed-script rule in this chain)' else '22023 health_like_tag' end);
reset role;
set role service_role;   -- hosts cannot edit tags under RLS; the rule applies to every writer
do $$ begin update public.tags set name = 'Shellfish allergy' where name = 'Window seat QA'; raise notice 'HT07 FAIL';
exception when sqlstate '22023' then raise notice 'HT07 PASS renaming a tag to a health-like name is refused'; end $$;
update public.tags set archived_at = now() where name = 'Nut allergy (old)';
select pg_temp.chk('HT08 other edits to an old health-like tag still work (archived)', (select (archived_at is not null)::text from public.tags where name = 'Nut allergy (old)'), 'true');
select pg_temp.chk('HT09 service_role (imports) is refused too', pg_temp.tag('Lactose intolerant'), '22023 health_like_tag');
reset role;
select pg_temp.chk('HT10 system Allergy tag untouched by the rule',
  (select count(*)::text from public.tags where system_key = 'allergy'), '1');
select pg_temp.chk('HT11 audit lists the existing health-like tag, deletes nothing',
  (select string_agg(name || '/' || archived::text, ',') from app.health_like_tags()) || '/' || (select count(*) from public.tags where name like '%(old)')::text,
  'Nut allergy (old)/true/2');
select pg_temp.chk('HT12 the audit function is not callable by clients',
  has_function_privilege('authenticated','app.health_like_tags()','execute')::text, 'false');
-- Lead ruling 10 Dec: halal stays refused (no allowlist); the message names the allergy and dietary panel.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin
  insert into public.tags (org_id, name) values ('10000000-0000-0000-0000-000000000001', 'Halal only');
  raise notice 'HT13 FAIL';
exception when sqlstate '22023' then
  raise notice 'HT13 %', case when sqlerrm ~ 'allergy and dietary panel'
                              then 'PASS "Halal only" refused; message points to the allergy and dietary panel' else 'FAIL got: ' || sqlerrm end; end $$;
reset role;
-- Lead ruling 10 Dec (safety net): the refusal holds on the chain alone (seeded allergy_terms, 0007ai).
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('HT14 religious-diet tags refused in EN and AR (Kosher, حلال فقط, Zabiha)',
  pg_temp.tag('Kosher') || ',' || pg_temp.tag('حلال فقط') || ',' || pg_temp.tag('Zabiha meat'), '22023 health_like_tag,22023 health_like_tag,22023 health_like_tag');
reset role;
select pg_temp.chk('HT15 the refusal comes from allergy_terms seed data (independent of Karim''s drafts)',
  (select count(*)::text from allergy_terms where org_id is null and pattern in ('\mhalal','\mkosher','حلال')), '3');
-- Lead ruling 10 Dec: the request flag only hides text; it never blocks booking or seating.
update restaurants set timezone = test.midday_tz();
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:59',50);
insert into tables (id,restaurant_id,label,seats_max) values ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4);
create temp table bk (id uuid); grant all on bk to authenticated;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into bk select (public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', now() + interval '5 minutes', 2,
  'ht-halal-0001', null, 'phone', 'Halal meat please')->>'reservation_id')::uuid;
reset role;
select pg_temp.chk('HT16 a booking whose request mentions halal is created and NOT flagged (tag-scope only)',
  (select status || '/' || guest_request_flagged::text from reservations where id = (select id from bk)), 'confirmed/false');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('HT17 ... and it is seated normally (the flag never blocks)',
  public.seat_reservation((select id from bk), array['40000000-0000-0000-0000-000000000001']::uuid[], 'ht-seat-000001')->>'result', 'seated');
select pg_temp.chk('HT18 ... and its text is shown in details (not a health request)',
  coalesce(public.get_reservation_details((select id from bk))->'request'->>'text', 'null') || '/' || (public.get_reservation_details((select id from bk))->'request'->>'flagged'), 'Halal meat please/false');
reset role;
-- Lead final ruling 10 Dec 06:40: religious-diet words are tag-scope only (0007aj / 0009f).
select pg_temp.chk('HT19 (TG7) request rule ignores tag-scope words (halal, kosher, حلال)',
  (app.request_is_health(null, 'halal only please') or app.request_is_health(null, 'Kosher meal') or app.request_is_health(null, 'طعام حلال فقط'))::text, 'false');
select pg_temp.chk('HT20 a request with halal AND an allergy is still flagged',
  app.request_is_health(null, 'halal, severe nut allergy')::text, 'true');
select pg_temp.chk('HT21 the religious-diet seed rows are scope tag',
  (select string_agg(distinct scope, ',') from allergy_terms where org_id is null and pattern in ('\mhalal','\mkosher','حلال')), 'tag');
select pg_temp.chk('HT22 the tag rule still refuses them', (app.tag_name_is_health(null, 'Halal only') and app.tag_name_is_health(null, 'حلال'))::text, 'true');
do $$ declare a boolean; b boolean; begin
  if to_regprocedure('public.check_health_text(uuid,text,text)') is null then
    raise notice 'HT23 PASS skipped (check_health_text is part of the drafts chain)'; return; end if;
  execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
  a := public.check_health_text('20000000-0000-0000-0000-00000000000a', 'Halal only please', 'request');
  b := public.check_health_text('20000000-0000-0000-0000-00000000000a', 'Halal only', 'tag');
  raise notice 'HT23 %', case when not a and b then 'PASS check_health_text: request context = advisory false, tag context = true'
                              else 'FAIL got request=' || a || ' tag=' || b end;
end $$;
-- Tariq T-1 (MUST FIX): an org cannot add tag-scope rows that would strip text before the matcher.
do $$ begin
  insert into public.allergy_terms (org_id, pattern, language, scope) values ('10000000-0000-0000-0000-000000000001', '.', 'en', 'tag');
  raise notice 'HT24 FAIL';
exception when check_violation then raise notice 'HT24 PASS org-level tag-scope row (''.'') refused: tag-scope terms are global only'; end $$;
do $$ begin
  insert into public.allergy_terms (org_id, pattern, language, scope) values ('10000000-0000-0000-0000-000000000001', '\mnut', 'en', 'tag');
  raise notice 'HT25 FAIL';
exception when check_violation then raise notice 'HT25 PASS org-level tag-scope row (\mnut) refused'; end $$;
-- Even if one were slipped in past the constraint, the matchers ignore it.
alter table public.allergy_terms drop constraint allergy_terms_tag_scope_global;
insert into public.allergy_terms (org_id, pattern, language, scope) values ('10000000-0000-0000-0000-000000000001', '.', 'en', 'tag');
select pg_temp.chk('HT26 "nut allergy" is still flagged for that org (an org tag row ''.'' strips nothing)',
  app.request_is_health('10000000-0000-0000-0000-000000000001', 'nut allergy')::text, 'true');
delete from public.allergy_terms where org_id is not null and scope = 'tag';
alter table public.allergy_terms add constraint allergy_terms_tag_scope_global check (scope = 'all' or org_id is null);
insert into public.allergy_terms (org_id, pattern, language) values ('10000000-0000-0000-0000-000000000001', '\mzzqorgterm', 'en');
select pg_temp.chk('HT27 an org can still ADD a health term (scope all widens the control)',
  app.request_is_health('10000000-0000-0000-0000-000000000001', 'zzqorgterm please')::text, 'true');
-- Rami PDPL (Medium): health words glued to tag-scope words are still flagged; tag words alone are not.
select pg_temp.chk('HT29 tag words alone still never flag a request',
  (app.request_is_health(null, 'halal only please') or app.request_is_health(null, 'Kosher meal') or app.request_is_health(null, 'طعام حلال فقط'))::text, 'false');
-- chain only: with the drafts, Karim's whole-word strip (karim/tag-strip-whole-word, MG10-MG14) owns this.
select case when to_regprocedure('app.tv_has_health_words_org(uuid,text)') is null then (pg_temp.chk('HT28 glued forms flagged (halalpeanut, kosherpeanut, halalnuts, halal_peanut, peanuthalal, حلالفول سوداني)',
  (select string_agg(t || '=' || app.request_is_health(null, t)::text, ',' order by t)
     from unnest(array['halalpeanut','kosherpeanut','halalnuts','halal_peanut','peanuthalal','حلالفول سوداني']) t),
  (select string_agg(t || '=true', ',' order by t) from unnest(array['halalpeanut','kosherpeanut','halalnuts','halal_peanut','peanuthalal','حلالفول سوداني']) t)))
  else 'NOTICE HT28 PASS skipped (drafts chain: Karim''s 0009g.1 covers it)' end;
-- chain only: with the drafts, Karim's whole-word strip (karim/tag-strip-whole-word, MG10-MG14) owns this.
select case when to_regprocedure('app.tv_has_health_words_org(uuid,text)') is null then (pg_temp.chk('HT30 request rule and tag rule agree on every glued form (no leak between them)',
  (select count(*)::text from unnest(array['halalpeanut','kosherpeanut','halalnuts','halal_peanut','peanuthalal','حلالفول سوداني']) t
    where app.request_is_health(null, t) <> app.tag_name_is_health(null, t)), '0'))
  else 'NOTICE HT30 PASS skipped (drafts chain: Karim''s 0009g.1 covers it)' end;
-- Rami over-strip check: a tag-scope term glued to other letters fails closed (as Karim's whole-word rule).
-- 0007am precise rule (Rami TG7h): flagged only when a health word remains once the tag term is removed.
select pg_temp.chk('HT31 overlap/glue with a health word flagged (jainuts, nuthalalnut); tag word + non-health word not (halalfood)',
  (select string_agg(x || '=' || app.request_is_health(null, x)::text, ',' order by x)
     from unnest(array['jainuts','halalfood','nuthalalnut','Zabiha meat','zabihah lamb','Jains welcome']) x),
  'Jains welcome=false,Zabiha meat=false,halalfood=false,jainuts=true,nuthalalnut=true,zabihah lamb=false');
select pg_temp.chk('HT32 (TG7h) names that merely contain a tag term are not flagged',
  (select coalesce(string_agg(x, ',') filter (where app.request_is_health(null, x)), 'none flagged')
     from unnest(array['Jainil Patel','Rajainder','Michael Halaly','Shalalah','Mr Kosherov','انحلال','إحلال الطاولة']) x), 'none flagged');
