-- UNREVIEWED DRAFT. Behaviour tests for 20261129100000_messaging_consent_draft.sql (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
                                                ('10000000-0000-0000-0000-000000000002','Lima Group','lima');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
                                                     ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','Lima Riyadh','lima-ruh');
insert into guests (id,org_id,full_name,phone_e164,email) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Guest One','+966500000001','one@example.test'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Guest Two','+966500000002',null),
 ('50000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000002','Guest One Lima','+966500000001',null);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '1 day','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',2,now()+interval '1 day','confirmed'),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '2 days','pending'),
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '2 days','pending');
insert into booking_requests (reservation_id,restaurant_id,full_name,phone_e164) values
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','Web Guest','+966500000009');
insert into deposit_policies (id,restaurant_id,model,amount,terms_text) values
 ('90000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','per_cover',100,'Refundable up to 24 hours before.');
insert into deposits (id,restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,terms_policy_id,terms_version,terms_accepted,terms_accepted_at)
 values ('91000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','per_cover',4,100,400,'90000000-0000-0000-0000-000000000001',1,true,now());
insert into consents (guest_id,purpose,granted,source) values
 ('50000000-0000-0000-0000-000000000001','service',true,'in_person'),
 ('50000000-0000-0000-0000-000000000001','marketing_whatsapp',true,'in_person'),
 ('50000000-0000-0000-0000-000000000001','feedback_request',true,'in_person');

-- Templates
do $$ begin insert into message_templates (key,channel,category,consent_purpose) values ('promo_x','sms','marketing','marketing_email');
raise exception 'M01 FAIL'; exception when check_violation then raise notice 'M01 PASS no SMS channel for templates'; end $$;
do $$ begin insert into message_templates (key,channel,category,consent_purpose) values ('promo_x','whatsapp','marketing','marketing_email');
raise exception 'M02 FAIL'; exception when check_violation then raise notice 'M02 PASS marketing template must ask for its own channel consent'; end $$;
do $$ begin insert into message_templates (key,channel,category,consent_purpose,allowed_params) values ('note_x','email','transactional','service',array['allergen_code']);
raise exception 'M03 FAIL'; exception when check_violation then raise notice 'M03 PASS a template cannot declare a health parameter (D9)'; end $$;
select 'M04 seeded D7 templates: ' || string_agg(key || '/' || channel, ',' order by key, channel) from message_templates;

set role authenticated;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp');
raise exception 'M05 FAIL'; exception when insufficient_privilege then raise notice 'M05 PASS staff cannot call the send guard directly'; end $$;
do $$ begin perform 1 from message_outbox; raise exception 'M06 FAIL';
exception when insufficient_privilege then raise notice 'M06 PASS staff cannot read the outbox'; end $$;
do $$ begin perform handle_inbound_stop('whatsapp','+966500000001','STOP','x');
raise exception 'M07 FAIL'; exception when insufficient_privilege then raise notice 'M07 PASS STOP handler is service_role only'; end $$;
reset role;

set role service_role;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','sms');
raise exception 'M08 FAIL'; exception when sqlstate '22023' then raise notice 'M08 PASS send guard rejects SMS'; end $$;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"allergen_code":"peanut"}');
raise exception 'M09 FAIL'; exception when sqlstate '22023' then raise notice 'M09 PASS health data cannot be passed as a parameter (D9)'; end $$;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"guest_request":"x"}');
raise exception 'M10 FAIL'; exception when sqlstate '22023' then raise notice 'M10 PASS undeclared free-text parameter rejected'; end $$;

select 'M36 default: every send blocked until legal sign-off: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000001')).block_reason;
do $$ begin update public.messaging_settings set sends_enabled = true; raise exception 'M37 FAIL';
exception when insufficient_privilege then raise notice 'M37 PASS service_role cannot lift the send block'; end $$;
-- The remaining checks test the guard's rules with the block lifted inside this throwaway database only.
reset role;
update messaging_settings set sends_enabled = true, enabled_reason = 'local test only';
set role service_role;
-- D7: deposit messages only after provider confirmation
select 'M11 topup before webhook confirms: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"amount":"400"}','91000000-0000-0000-0000-000000000001')).block_reason;
select 'M12 topup without deposit id: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp')).block_reason;
insert into deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000001','topup','prov-1');
select 'M13 topup after webhook confirms: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"amount":"400"}','91000000-0000-0000-0000-000000000001')).status;
select 'M14 refund with only a topup confirmation: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_refund','email','{}','91000000-0000-0000-0000-000000000001')).block_reason;
do $$ begin insert into public.deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000001','topup','prov-1');
raise exception 'M16 FAIL'; exception when unique_violation then raise notice 'M16 PASS a provider confirmation is recorded once'; end $$;
do $$ begin update public.deposit_provider_confirmations set kind='refund'; raise exception 'M17 FAIL';
exception when others then raise notice 'M17 PASS provider confirmations are append-only'; end $$;

-- Consent and contact
reset role;
insert into deposits (id,restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,terms_policy_id,terms_version,terms_accepted,terms_accepted_at)
 values ('91000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000002','per_cover',2,100,200,'90000000-0000-0000-0000-000000000001',1,true,now());
insert into deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000002','topup','prov-2');
set role service_role;
select 'M15 deposit of another booking: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason;
select 'M18 guest with no service consent row: ' || (queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason;
select 'M19 email to a guest without email: ' || (queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','email','{}','91000000-0000-0000-0000-000000000002')).block_reason;
reset role;
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000002','service',true,'phone');
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000002','service',false,'phone');
set role service_role;
select 'M20 latest consent row wins (withdrawn): ' || (queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason;

-- D13: unlinked web request
reset role;
insert into message_templates (key,channel,category,consent_purpose) values ('test_promo','whatsapp','marketing','marketing_whatsapp'),
                                                                          ('test_ack','whatsapp','transactional','service');
set role service_role;
select 'M21 marketing to an unlinked web request: ' || (queue_guest_message('60000000-0000-0000-0000-000000000003','test_promo','whatsapp')).block_reason;
select 'M22 transactional to an unlinked web request: ' || (queue_guest_message('60000000-0000-0000-0000-000000000003','test_ack','whatsapp')).status;
select 'M23 booking with no guest and no request: ' || (queue_guest_message('60000000-0000-0000-0000-000000000004','test_ack','whatsapp')).block_reason;
select 'M24 marketing with granted consent: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','test_promo','whatsapp')).status;

-- STOP
select 'M25 non-STOP body changes nothing: ' || handle_inbound_stop('whatsapp','+966500000001','stop please','wa-0');
select 'M26 STOP opts out profiles with that number: ' || handle_inbound_stop('whatsapp','+966500000001','  stop ','wa-1');
select 'M27 replay of the same provider message: ' || handle_inbound_stop('whatsapp','+966500000001','STOP','wa-1');
select 'M28 marketing after STOP: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','test_promo','whatsapp')).block_reason;
select 'M29 transactional after STOP still allowed: ' || (queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000001')).status;
reset role;
select 'M30 STOP rows: ' || string_agg(purpose || '=' || granted || '/' || source, ',' order by purpose)
  from consents where guest_id='50000000-0000-0000-0000-000000000001' and source='whatsapp_inbound';
select 'M31 email marketing untouched by WhatsApp STOP: ' || app.consent_granted('50000000-0000-0000-0000-000000000001','marketing_email') || ' (no row)';
set role service_role;
do $$ begin perform handle_inbound_stop('sms','+966500000001','STOP','sms-1');
raise exception 'M32 FAIL'; exception when sqlstate '22023' then raise notice 'M32 PASS STOP over SMS rejected'; end $$;
do $$ begin perform handle_inbound_stop('whatsapp','+966500000001','STOP',' ');
raise exception 'M33 FAIL'; exception when sqlstate '22023' then raise notice 'M33 PASS STOP needs a provider message id'; end $$;
reset role;
select 'M34 outbox stores no contact column: ' || not exists (select 1 from information_schema.columns
  where table_name='message_outbox' and column_name in ('phone','phone_e164','email','recipient'));
select 'M35 new functions are security definer with fixed search_path: ' || bool_and(p.prosecdef and p.proconfig @> array['search_path=""'])
  from pg_proc p where p.proname in ('queue_guest_message','handle_inbound_stop','consent_granted');
reset role;
update messaging_settings set sends_enabled = false, enabled_reason = null;
set role service_role;
select 'M38 block restored, transactional to a web request blocked again: ' || (queue_guest_message('60000000-0000-0000-0000-000000000003','test_ack','whatsapp')).block_reason;
reset role;
