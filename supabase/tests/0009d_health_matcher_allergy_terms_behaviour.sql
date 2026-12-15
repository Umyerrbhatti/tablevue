-- UNREVIEWED DRAFT. Behaviour tests for 20261208090000_health_matcher_allergy_terms.sql (one matcher: built-in UNION allergy_terms) (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a5'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
                                                ('10000000-0000-0000-0000-000000000002','Lima Group','lima');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','Lima Riyadh','lima-ruh');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a5','Host C'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a4','Host Lima');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','host');
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504'),
 ('50000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000002','Lima Guest','+966509999999');
-- 0009h: create_reservation books through create_staff_reservation, which needs an open service period.
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:59:59',100);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed');

-- Org-specific and inactive terms (allergy_terms is on main since 0002, seeded with global terms)
insert into allergy_terms (org_id, pattern, language, is_active) values
 ('10000000-0000-0000-0000-000000000002', '\mhalal', 'en', true),
 ('10000000-0000-0000-0000-000000000001', '\mkiwi', 'en', true),
 ('10000000-0000-0000-0000-000000000002', '\mmango', 'en', true),
 (null, '\mlychee', 'en', false);
create temp table r(id text, ok boolean, label text);
insert into r values
 ('U01', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','lactose intolerant'), 'global allergy_terms-only word (intoleran) flagged'),
 ('U02', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','kiwi please'), 'org''s own term flagged for that org'),
 ('U03', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000002','kiwi please'), 'another org''s term not applied (tenant-scoped)'),
 ('U04', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','lychee'), 'inactive term ignored'),
 ('U05', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','coconut'), 'coconut is not a nut match (Idris parity case)'),
 ('U06', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','k.i.w.i'), 'org term also matched on the normalised (evasion) form'),
 ('U07', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','diabetic'), 'built-in conditions kept (not in allergy_terms)'),
 ('U08', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','walnut'), 'built-in allergens kept (walnut)'),
 ('U09', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','p.e.a.n.u.t'), 'built-in evasion handling kept'),
 ('U10', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001',''), 'empty text is not flagged'),
 ('U11', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','Window seat for a birthday'), 'ordinary request not flagged'),
 ('U18', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','Halal only'), 'tag-scope: halal does not flag'),
 ('U19', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','kosher, zabiha please'), 'tag-scope: kosher / zabiha do not flag'),
 ('U19b', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','Jain meal'), 'tag-scope: jain does not flag'),
 ('U20', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','حلال فقط'), 'tag-scope: Arabic halal does not flag'),
 ('U21', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','halal, peanut allergy'), 'tag-scope word does not mask a real health word'),
 ('U22', not app.tv_has_health_words_org('10000000-0000-0000-0000-000000000002','HALAL'), 'tag-scope: an org term "halal" is ignored'),
 ('U23', app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001','halalpeanut'), 'stripping is whole-word only (no glue-word bypass)');
-- Parity: every active global allergy_terms pattern's own sample text is flagged by the union
-- (Idris's request_is_health rule is p_text ~* pattern; the union is a superset of it by construction).
create temp table corpus(txt text);
insert into corpus values ('severe allergy'),('gluten free'),('peanuts'),('tree nut'),('lactose'),('dairy free'),('shellfish'),
 ('sesame'),('anaphylaxis'),('epi-pen'),('coeliac'),('حساسية'),('جلوتين'),('لاكتوز'),('مكسرات'),('فول سوداني'),('سمسم'),('روبيان');
insert into r select 'U12', bool_and(app.tv_has_health_words_org('10000000-0000-0000-0000-000000000001', c.txt)
                         or not exists (select 1 from allergy_terms t where t.is_active and t.org_id is null and c.txt ~* t.pattern)),
  'parity: everything request_is_health''s rule flags (global terms, fixed corpus) the union also flags' from corpus c;
insert into r select 'U13', bool_and(exists (select 1 from allergy_terms t where t.is_active and t.org_id is null and c.txt ~* t.pattern)),
  'corpus sanity: every corpus line is actually matched by an allergy_terms pattern' from corpus c;
select case when ok then id || ' PASS ' || label else id || ' FAIL ' || label end from r order by id;

-- Wiring: the outbox guard and create_reservation use the org-aware matcher
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp','{"guest_first_name":"Kiwi"}','blocked','legal_signoff_pending');
  raise notice 'U14 FAIL org term passed the outbox guard';
exception when sqlstate '22023' then raise notice 'U14 PASS outbox guard refuses the org''s own allergy term'; end $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select 'U15 ' || case when (create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-u15-0001',
                              p_full_name=>'Rana', p_guest_request=>'lactose intolerant'))->>'request_flagged' = 'true'
                      then 'PASS request_flagged uses allergy_terms too' else 'FAIL request_flagged ignores allergy_terms' end;
select 'U16 ' || case when (create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-u16-0001',
                              p_full_name=>'Rana', p_guest_request=>'Coconut cake for dessert'))->>'request_flagged' = 'false'
                      then 'PASS coconut request not flagged' else 'FAIL coconut flagged' end;
reset role;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp','{"guest_first_name":"Halal"}','blocked','legal_signoff_pending');
  raise notice 'U24 PASS outbox guard accepts a halal param (tag-scope ruling)';
exception when sqlstate '22023' then raise notice 'U24 FAIL outbox guard still refuses halal'; end $$;
select 'U17 ' || case when not has_function_privilege('authenticated','app.tv_has_health_words_org(uuid,text)','execute')
                      then 'PASS matcher not callable by clients' else 'FAIL matcher exposed' end;
