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
raise notice 'M01 FAIL: expected an error, none raised'; exception when check_violation then raise notice 'M01 PASS no SMS channel for templates';
  when others then raise notice 'M01 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin insert into message_templates (key,channel,category,consent_purpose) values ('promo_x','whatsapp','marketing','marketing_email');
raise notice 'M02 FAIL: expected an error, none raised'; exception when check_violation then raise notice 'M02 PASS marketing template must ask for its own channel consent';
  when others then raise notice 'M02 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin insert into message_templates (key,channel,category,consent_purpose,allowed_params) values ('note_x','email','transactional','service',array['allergen_code']);
raise notice 'M03 FAIL: expected an error, none raised'; exception when check_violation then raise notice 'M03 PASS a template cannot declare a health parameter (D9)';
  when others then raise notice 'M03 FAIL: unexpected error %', sqlstate; end $$;
select case when v = 'deposit_refund/email,deposit_refund/whatsapp,deposit_topup/email,deposit_topup/whatsapp' then 'M04 PASS seeded D7 templates: ' || v
            else 'M04 FAIL seeded D7 templates: expected deposit_refund/email,deposit_refund/whatsapp,deposit_topup/email,deposit_topup/whatsapp, got ' || coalesce(v,'null') end
  -- 0009a (lead decision 7 Dec) seeds the six MVP templates too; M04 checks the D7 deposit set only.
  from (select (select string_agg(key || '/' || channel, ',' order by key, channel) from message_templates
                 where key like 'deposit\_%')::text v) x;

set role authenticated;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp');
raise notice 'M05 FAIL: expected an error, none raised';
-- 0009a (Maya's contract): hosts may call queue_guest_message for their own restaurant; a caller with no role
-- there gets reservation_not_found (P0002), never a row and never an existence signal.
exception when insufficient_privilege or sqlstate 'P0002' then raise notice 'M05 PASS a caller without a role at the restaurant cannot queue';
  when others then raise notice 'M05 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin perform 1 from message_outbox; raise notice 'M06 FAIL: expected an error, none raised';
exception when insufficient_privilege then raise notice 'M06 PASS staff cannot read the outbox';
  when others then raise notice 'M06 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin perform handle_inbound_stop('whatsapp','+966500000001','STOP','x');
raise notice 'M07 FAIL: expected an error, none raised'; exception when insufficient_privilege then raise notice 'M07 PASS STOP handler is service_role only';
  when others then raise notice 'M07 FAIL: unexpected error %', sqlstate; end $$;
reset role;

set role service_role;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','sms');
raise notice 'M08 FAIL: expected an error, none raised'; exception when sqlstate '22023' then raise notice 'M08 PASS send guard rejects SMS';
  when others then raise notice 'M08 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"allergen_code":"peanut"}');
raise notice 'M09 FAIL: expected an error, none raised'; exception when sqlstate '22023' then raise notice 'M09 PASS health data cannot be passed as a parameter (D9)';
  when others then raise notice 'M09 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"guest_request":"x"}');
raise notice 'M10 FAIL: expected an error, none raised'; exception when sqlstate '22023' then raise notice 'M10 PASS undeclared free-text parameter rejected';
  when others then raise notice 'M10 FAIL: unexpected error %', sqlstate; end $$;

select case when v = 'legal_signoff_pending' then 'M36 PASS default: every send blocked until legal sign-off: ' || v
            else 'M36 FAIL default: every send blocked until legal sign-off: expected legal_signoff_pending, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000001')).block_reason)::text v) x;
do $$ begin update public.messaging_settings set sends_enabled = true; raise notice 'M37 FAIL: expected an error, none raised';
exception when insufficient_privilege then raise notice 'M37 PASS service_role cannot lift the send block';
  when others then raise notice 'M37 FAIL: unexpected error %', sqlstate; end $$;
-- The remaining checks test the guard's rules with the block lifted inside this throwaway database only.
reset role;
update messaging_settings set sends_enabled = true, enabled_reason = 'local test only';
set role service_role;
-- D7: deposit messages only after provider confirmation
select case when v = 'payment_not_confirmed' then 'M11 PASS topup before webhook confirms: ' || v
            else 'M11 FAIL topup before webhook confirms: expected payment_not_confirmed, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"amount":"400"}','91000000-0000-0000-0000-000000000001')).block_reason)::text v) x;
select case when v = 'deposit_mismatch' then 'M12 PASS topup without deposit id: ' || v
            else 'M12 FAIL topup without deposit id: expected deposit_mismatch, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp')).block_reason)::text v) x;
insert into deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000001','topup','prov-1');
select case when v = 'queued' then 'M13 PASS topup after webhook confirms: ' || v
            else 'M13 FAIL topup after webhook confirms: expected queued, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{"amount":"400"}','91000000-0000-0000-0000-000000000001')).status)::text v) x;
select case when v = 'payment_not_confirmed' then 'M14 PASS refund with only a topup confirmation: ' || v
            else 'M14 FAIL refund with only a topup confirmation: expected payment_not_confirmed, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_refund','email','{}','91000000-0000-0000-0000-000000000001')).block_reason)::text v) x;
do $$ begin insert into public.deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000001','topup','prov-1');
raise notice 'M16 FAIL: expected an error, none raised'; exception when unique_violation then raise notice 'M16 PASS a provider confirmation is recorded once';
  when others then raise notice 'M16 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin update public.deposit_provider_confirmations set kind='refund'; raise notice 'M17 FAIL: expected an error, none raised';
exception when others then raise notice 'M17 PASS provider confirmations are append-only'; end $$;

-- Consent and contact
reset role;
insert into deposits (id,restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,terms_policy_id,terms_version,terms_accepted,terms_accepted_at)
 values ('91000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000002','per_cover',2,100,200,'90000000-0000-0000-0000-000000000001',1,true,now());
insert into deposit_provider_confirmations (deposit_id,kind,provider_ref) values ('91000000-0000-0000-0000-000000000002','topup','prov-2');
set role service_role;
select case when v = 'deposit_mismatch' then 'M15 PASS deposit of another booking: ' || v
            else 'M15 FAIL deposit of another booking: expected deposit_mismatch, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason)::text v) x;
select case when v = 'no_consent' then 'M18 PASS guest with no service consent row: ' || v
            else 'M18 FAIL guest with no service consent row: expected no_consent, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason)::text v) x;
select case when v = 'no_contact_for_channel' then 'M19 PASS email to a guest without email: ' || v
            else 'M19 FAIL email to a guest without email: expected no_contact_for_channel, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','email','{}','91000000-0000-0000-0000-000000000002')).block_reason)::text v) x;
reset role;
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000002','service',true,'phone');
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000002','service',false,'phone');
set role service_role;
select case when v = 'no_consent' then 'M20 PASS latest consent row wins (withdrawn): ' || v
            else 'M20 FAIL latest consent row wins (withdrawn): expected no_consent, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000002','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000002')).block_reason)::text v) x;

-- D13: unlinked web request
reset role;
insert into message_templates (key,channel,category,consent_purpose) values ('test_promo','whatsapp','marketing','marketing_whatsapp'),
                                                                          ('test_ack','whatsapp','transactional','service');
set role service_role;
select case when v = 'request_not_linked' then 'M21 PASS marketing to an unlinked web request: ' || v
            else 'M21 FAIL marketing to an unlinked web request: expected request_not_linked, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000003','test_promo','whatsapp')).block_reason)::text v) x;
select case when v = 'queued' then 'M22 PASS transactional to an unlinked web request: ' || v
            else 'M22 FAIL transactional to an unlinked web request: expected queued, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000003','test_ack','whatsapp')).status)::text v) x;
select case when v = 'no_recipient' then 'M23 PASS booking with no guest and no request: ' || v
            else 'M23 FAIL booking with no guest and no request: expected no_recipient, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000004','test_ack','whatsapp')).block_reason)::text v) x;
select case when v = 'queued' then 'M24 PASS marketing with granted consent: ' || v
            else 'M24 FAIL marketing with granted consent: expected queued, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','test_promo','whatsapp')).status)::text v) x;

-- STOP
select case when v = '0' then 'M25 PASS non-STOP body changes nothing: ' || v
            else 'M25 FAIL non-STOP body changes nothing: expected 0, got ' || coalesce(v,'null') end
  from (select (handle_inbound_stop('whatsapp','+966500000001','stop please','wa-0'))::text v) x;
select case when v = '2' then 'M26 PASS STOP opts out profiles with that number: ' || v
            else 'M26 FAIL STOP opts out profiles with that number: expected 2, got ' || coalesce(v,'null') end
  from (select (handle_inbound_stop('whatsapp','+966500000001','  stop ','wa-1'))::text v) x;
select case when v = '0' then 'M27 PASS replay of the same provider message: ' || v
            else 'M27 FAIL replay of the same provider message: expected 0, got ' || coalesce(v,'null') end
  from (select (handle_inbound_stop('whatsapp','+966500000001','STOP','wa-1'))::text v) x;
select case when v = 'no_consent' then 'M28 PASS marketing after STOP: ' || v
            else 'M28 FAIL marketing after STOP: expected no_consent, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','test_promo','whatsapp')).block_reason)::text v) x;
select case when v = 'queued' then 'M29 PASS transactional after STOP still allowed: ' || v
            else 'M29 FAIL transactional after STOP still allowed: expected queued, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp','{}','91000000-0000-0000-0000-000000000001')).status)::text v) x;
reset role;
select case when v = 'feedback_request=false/whatsapp_inbound,marketing_whatsapp=false/whatsapp_inbound' then 'M30 PASS STOP rows: ' || v
            else 'M30 FAIL STOP rows: expected feedback_request=false/whatsapp_inbound,marketing_whatsapp=false/whatsapp_inbound, got ' || coalesce(v,'null') end
  from (select (select string_agg(purpose || '=' || granted || '/' || source, ',' order by purpose)
  from consents where guest_id='50000000-0000-0000-0000-000000000001' and source='whatsapp_inbound')::text v) x;
select case when v = 'false (no row)' then 'M31 PASS email marketing untouched by WhatsApp STOP: ' || v
            else 'M31 FAIL email marketing untouched by WhatsApp STOP: expected false (no row), got ' || coalesce(v,'null') end
  from (select (app.consent_granted('50000000-0000-0000-0000-000000000001','marketing_email') || ' (no row)')::text v) x;
set role service_role;
do $$ begin perform handle_inbound_stop('sms','+966500000001','STOP','sms-1');
raise notice 'M32 FAIL: expected an error, none raised'; exception when sqlstate '22023' then raise notice 'M32 PASS STOP over SMS rejected';
  when others then raise notice 'M32 FAIL: unexpected error %', sqlstate; end $$;
do $$ begin perform handle_inbound_stop('whatsapp','+966500000001','STOP',' ');
raise notice 'M33 FAIL: expected an error, none raised'; exception when sqlstate '22023' then raise notice 'M33 PASS STOP needs a provider message id';
  when others then raise notice 'M33 FAIL: unexpected error %', sqlstate; end $$;
reset role;
select case when v = 'true' then 'M34 PASS outbox stores no contact column: ' || v
            else 'M34 FAIL outbox stores no contact column: expected true, got ' || coalesce(v,'null') end
  from (select (not exists (select 1 from information_schema.columns
  where table_name='message_outbox' and column_name in ('phone','phone_e164','email','recipient')))::text v) x;
select case when v = 'true' then 'M35 PASS new functions are security definer with fixed search_path: ' || v
            else 'M35 FAIL new functions are security definer with fixed search_path: expected true, got ' || coalesce(v,'null') end
  from (select (select bool_and(p.prosecdef and p.proconfig @> array['search_path=""'])
  from pg_proc p where p.proname in ('queue_guest_message','handle_inbound_stop','consent_granted'))::text v) x;
reset role;
update messaging_settings set sends_enabled = false, enabled_reason = null;
set role service_role;
select case when v = 'legal_signoff_pending' then 'M38 PASS block restored, transactional to a web request blocked again: ' || v
            else 'M38 FAIL block restored, transactional to a web request blocked again: expected legal_signoff_pending, got ' || coalesce(v,'null') end
  from (select ((queue_guest_message('60000000-0000-0000-0000-000000000003','test_ack','whatsapp')).block_reason)::text v) x;
reset role;
