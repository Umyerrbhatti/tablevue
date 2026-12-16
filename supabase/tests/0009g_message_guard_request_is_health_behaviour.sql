-- UNREVIEWED DRAFT. Behaviour tests for 20261211090000_message_guard_request_is_health.sql (0009g) (local throwaway PG16 only).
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
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed');

-- Org terms: one 'all' (health), one 'tag' (religious/lifestyle diet: tag-scope only)
insert into allergy_terms (org_id, pattern, language, is_active, scope) values
 ('10000000-0000-0000-0000-000000000001', '\mkiwi', 'en', true, 'all'),
 ('10000000-0000-0000-0000-000000000001', '\mpescatarian', 'en', true, 'tag');
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'Halal only please'),'blocked','legal_signoff_pending');
  raise notice 'MG01 PASS outbox guard accepts "Halal only please" (tag scope)';
exception when sqlstate '22023' then raise notice 'MG01 FAIL outbox guard accepts "Halal only please" (tag scope)'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'Zabih meat'),'blocked','legal_signoff_pending');
  raise notice 'MG02 PASS outbox guard accepts "Zabih" (global tag row \mzabih, stripped by request_is_health)';
exception when sqlstate '22023' then raise notice 'MG02 FAIL outbox guard accepts "Zabih" (global tag row \mzabih, stripped by request_is_health)'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'Pescatarian'),'blocked','legal_signoff_pending');
  raise notice 'MG03 PASS outbox guard accepts an org tag-scope term';
exception when sqlstate '22023' then raise notice 'MG03 FAIL outbox guard accepts an org tag-scope term'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'Kiwi'),'blocked','legal_signoff_pending');
  raise notice 'MG04 FAIL outbox guard still refuses an org all-scope term';
exception when sqlstate '22023' then raise notice 'MG04 PASS outbox guard still refuses an org all-scope term'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'halal, nut allergy'),'blocked','legal_signoff_pending');
  raise notice 'MG05 FAIL outbox guard still refuses health words next to a tag-scope word';
exception when sqlstate '22023' then raise notice 'MG05 PASS outbox guard still refuses health words next to a tag-scope word'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',jsonb_build_object('guest_first_name', 'Ahmеd'),'blocked','legal_signoff_pending');
  raise notice 'MG06 FAIL mixed-script rule unchanged (Cyrillic e)';
exception when sqlstate '22023' then raise notice 'MG06 PASS mixed-script rule unchanged (Cyrillic e)'; end $$;
create temp table r(id text, ok boolean, label text);
insert into r values
 ('MG07', not app.message_params_health_hit('{"guest_first_name":"Halal only"}', '20000000-0000-0000-0000-00000000000a', null), 'send-anyway hit check: tag-scope text is not a hit'),
 ('MG08', app.message_params_health_hit('{"guest_first_name":"nut allergy"}', '20000000-0000-0000-0000-00000000000a', null), 'send-anyway hit check: health text is a hit'),
 ('MG10', app.request_is_health('10000000-0000-0000-0000-000000000001','halalpeanut') and app.request_is_health('10000000-0000-0000-0000-000000000001','kosherpeanut') and app.request_is_health('10000000-0000-0000-0000-000000000001','halalnuts'), 'glued tag word + health word is flagged (TG7d, MS79f)'),
 ('MG11', app.request_is_health('10000000-0000-0000-0000-000000000001','حلالفول سوداني') and app.request_is_health('10000000-0000-0000-0000-000000000001','halal_peanut'), 'glued Arabic / underscore forms are flagged (TG7e)'),
 ('MG12', not app.request_is_health('10000000-0000-0000-0000-000000000001','Zabihah') and not app.request_is_health('10000000-0000-0000-0000-000000000001','والحلال فقط') and not app.request_is_health('10000000-0000-0000-0000-000000000001','HALAL'), 'tag word alone (endings, Arabic clitics, case) is still not flagged'),
 ('MG13', app.strip_tag_scope_terms('10000000-0000-0000-0000-000000000001','halal, peanut allergy') = ' , peanut allergy', 'separators kept; only the tag word is removed'),
 ('MG15', app.request_is_health('10000000-0000-0000-0000-000000000001','nuthalalnut') and not app.request_is_health('10000000-0000-0000-0000-000000000001','Zabiha meat') and not app.request_is_health('10000000-0000-0000-0000-000000000001','Jains welcome') and not app.request_is_health('10000000-0000-0000-0000-000000000001','coconut'), 'tag word glued mid-token fails closed (TG7f); whole tag words and coconut still pass (TG7g)'),
 ('MG16', not exists (select 1 from unnest(array['Jainil Patel','Rajainder','Michael Halaly','Shalalah','Mr Kosherov','انحلال','إحلال الطاولة','halalfood']) x where app.request_is_health('10000000-0000-0000-0000-000000000001', x)) and app.request_is_health('10000000-0000-0000-0000-000000000001','jainuts'), 'names/words merely containing a tag term are not flagged (TG7h); overlap glue jainuts still is');
create temp table corpus(txt text);
insert into corpus values ('Halal only please'),('halalpeanut'),('حلالفول سوداني'),('kosher'),('Zabiha'),('Jain meal'),('حلال فقط'),('Pescatarian'),('Kiwi'),
 ('halal, nut allergy'),('severe peanut allergy'),('gluten free'),('diabetic'),('حساسية'),('Window seat'),('Rana'),('coconut');
insert into r select 'MG09', bool_and(app.message_params_health_hit(jsonb_build_object('guest_first_name', c.txt), '20000000-0000-0000-0000-00000000000a', null)
                                  = app.request_is_health('10000000-0000-0000-0000-000000000001', c.txt)),
  'parity: message hit check = request_is_health on a mixed corpus (one matcher)' from corpus c;
select case when ok then id || ' PASS ' || label else id || ' FAIL ' || label end from r order by id;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp','{"guest_first_name":"halalpeanut"}','blocked','legal_signoff_pending');
  raise notice 'MG14 FAIL glued "halalpeanut" reached the outbox';
exception when sqlstate '22023' then raise notice 'MG14 PASS outbox guard refuses glued "halalpeanut" (MS40/MS79f)'; end $$;
do $$ begin
  insert into message_outbox (restaurant_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp','{"guest_first_name":"Jainil"}','blocked','legal_signoff_pending');
  raise notice 'MG17 PASS a guest named Jainil can be messaged (MS79j)';
exception when sqlstate '22023' then raise notice 'MG17 FAIL guest name Jainil refused'; end $$;
