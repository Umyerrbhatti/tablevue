-- UNREVIEWED DRAFT. Behaviour tests for 20261206090000_message_param_health_guard.sql (local throwaway PG16 only).
-- Chain: stub + MIG + 20261129100000_messaging_consent_draft + 20261206090000_message_param_health_guard.
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Guest One','+966500000001');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '1 day','confirmed',null),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '1 day','confirmed','Window seat please, my son has a severe reaction to tree pollen');

-- Pure function checks
create temp table r(id text, ok boolean, label text);
insert into r values
 ('H01', app.tv_has_health_words('walnut'), 'walnut'),
 ('H02', app.tv_has_health_words('Almonds please'), 'almond'),
 ('H03', app.tv_has_health_words('hazelnut'), 'hazelnut'),
 ('H04', app.tv_has_health_words('no shrimp'), 'shrimp'),
 ('H05', app.tv_has_health_words('Diabetic'), 'diabetic'),
 ('H06', app.tv_has_health_words('pregnant'), 'pregnant'),
 ('H07', app.tv_has_health_words('asthma'), 'asthma'),
 ('H08', app.tv_has_health_words('epi pen'), 'epi pen'),
 ('H09', app.tv_has_health_words('p.e.a.n.u.t'), 'evasion dotted'),
 ('H10', app.tv_has_health_words('pea-nut'), 'evasion dashed'),
 ('H11', app.tv_has_health_words('d i a b e t i c'), 'evasion spaced'),
 ('H12', app.tv_has_health_words('g1uten'), 'evasion 1->l'),
 ('H13', app.tv_has_health_words('d14bet1c'), 'evasion 1->i 4->a'),
 ('H14', app.tv_has_health_words('s3s4m3'), 'evasion leetspeak'),
 ('H15', app.tv_has_health_words('ｐｅａｎｕｔ'), 'evasion fullwidth (NFKC)'),
 ('H16', app.tv_has_health_words('a*l*m*o*n*d'), 'evasion stars'),
 ('H17', app.tv_has_health_words('عين الجمل'), 'AR walnut phrase'),
 ('H18', app.tv_has_health_words('جوز'), 'AR walnut'),
 ('H19', app.tv_has_health_words('البندق'), 'AR hazelnut with al-'),
 ('H20', app.tv_has_health_words('روبيان'), 'AR shrimp'),
 ('H21', app.tv_has_health_words('سكري'), 'AR diabetic'),
 ('H22', app.tv_has_health_words('حامل'), 'AR pregnant'),
 ('H23', app.tv_has_health_words('ربو'), 'AR asthma'),
 ('H24', app.tv_has_health_words('المكسرات'), 'AR nuts with al-'),
 ('H25', app.tv_has_health_words('ح س ا س ي ة'), 'AR evasion spaced'),
 ('H26', app.tv_has_health_words('حســاسيــة'), 'AR evasion tatweel'),
 ('H27', app.tv_has_health_words('حَسَاسِيَّة'), 'AR tashkeel'),
 ('H28', app.tv_has_mixed_script('аllergy'), 'mixed script: Cyrillic a in allergy'),
 ('H29', app.tv_has_mixed_script('pеanut'), 'mixed script: Cyrillic e'),
 ('H30', app.tv_has_mixed_script('αlmond'), 'mixed script: Greek alpha'),
 ('N01', not app.tv_has_health_words('Sara'), 'no false positive: Sara'),
 ('N02', not app.tv_has_health_words('Ahmed'), 'no false positive: Ahmed'),
 ('N03', not app.tv_has_health_words('Fisherman'), 'no false positive: Fisherman'),
 ('N04', not app.tv_has_health_words('محمد'), 'no false positive: محمد'),
 ('N05', not app.tv_has_health_words('الدار البيضاء'), 'no false positive: البيضاء (whole-token)'),
 ('N06', not app.tv_has_health_words('Kilo Jeddah'), 'no false positive: Kilo Jeddah'),
 ('N07', not app.tv_has_health_words('400.00'), 'no false positive: amount'),
 ('N08', not app.tv_has_mixed_script('Москва'), 'single-script Cyrillic passes'),
 ('N09', not app.tv_has_mixed_script('Sara'), 'single-script Latin passes');
select case when ok then id || ' PASS ' || label else id || ' FAIL ' || label end from r order by id;

-- Trigger on message_outbox: every writer, service_role included
create function pg_temp.try(p_id text, p_label text, p_res uuid, p_params jsonb, p_expect_refused boolean) returns text
language plpgsql as $$
begin
  insert into message_outbox (restaurant_id, reservation_id, template_key, channel, params, status, block_reason)
  values ('20000000-0000-0000-0000-00000000000a', p_res, 'deposit_topup', 'whatsapp', p_params, 'blocked', 'legal_signoff_pending');
  return p_id || case when p_expect_refused then ' FAIL ' else ' PASS ' end || p_label;
exception when sqlstate '22023' then
  return p_id || case when p_expect_refused and sqlerrm in ('param_health_content','param_shape') and sqlerrm not ilike '%nut%'
                      then ' PASS ' else ' FAIL ' end || p_label || ' (' || sqlerrm || ')';
end $$;
select pg_temp.try('T01','clean deposit params accepted','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":"Kilo Jeddah","amount":"400.00","currency":"SAR","pay_link":"https://tablevue.app/pay/AbCdEfGhIjKlMnOp"}', false);
select pg_temp.try('T02','allergen in a value refused, reason only (no value echoed)','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":"peanut allergy"}', true);
select pg_temp.try('T03','evasive allergen refused','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":"p.e.a.n.u.t"}', true);
select pg_temp.try('T04','Arabic health word refused','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":"عنده حساسية"}', true);
select pg_temp.try('T05','mixed-script homoglyph refused','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":"Кilo"}', true);
select pg_temp.try('T06','value containing the whole guest_request refused','60000000-0000-0000-0000-000000000002',
  '{"pay_link":"Window seat please, my son has a severe reaction to tree pollen"}', true);
select pg_temp.try('T07','long value taken from guest_request refused','60000000-0000-0000-0000-000000000002',
  '{"pay_link":"severe reaction to tree pollen"}', true);
select pg_temp.try('T08','newline smuggling refused','60000000-0000-0000-0000-000000000001',
  E'{"restaurant_name":"Kilo\\nnote"}', true);
select pg_temp.try('T09','nested object refused','60000000-0000-0000-0000-000000000001',
  '{"restaurant_name":{"a":"b"}}', true);
select pg_temp.try('T10','short value equal to a guest_request word still allowed (SAR)','60000000-0000-0000-0000-000000000002',
  '{"currency":"SAR"}', false);
do $$ begin
  update message_outbox set params = '{"restaurant_name":"gluten"}'
   where reservation_id = '60000000-0000-0000-0000-000000000001';
  raise notice 'T11 FAIL update to health content was allowed';
exception when sqlstate '22023' then raise notice 'T11 PASS update of params re-checked';
end $$;
select case when has_function_privilege('authenticated','app.tv_has_health_words(text)','execute')
            then 'T12 FAIL authenticated can execute guard helpers' else 'T12 PASS guard helpers not executable by authenticated' end;
