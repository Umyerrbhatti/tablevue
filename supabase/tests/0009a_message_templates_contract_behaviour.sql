-- UNREVIEWED DRAFT. Behaviour tests for 20261207090000_message_templates_contract.sql (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
                                                ('10000000-0000-0000-0000-000000000002','Lima Group','lima');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Fish Market','fish-market'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','Lima Riyadh','lima-ruh');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a4','Host Lima');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','host');
insert into guests (id,org_id,full_name,phone_e164,email) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Sara Al-Harbi','+966500000001','sara@example.test'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Peanut Allergy','+966500000002',null);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '1 day','confirmed',null),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',2,now()+interval '1 day','confirmed',null),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000b',null,2,now()+interval '1 day','confirmed',null);
insert into consents (guest_id,purpose,granted,source) values
 ('50000000-0000-0000-0000-000000000001','service',true,'in_person'),
 ('50000000-0000-0000-0000-000000000001','feedback_request',true,'in_person');

-- Q01 exact keys/params/active per Maya's contract, both channels
select case when v = 'booking_confirmed:guest_first_name,party_size,time,restaurant_name:t:2|feedback_request:guest_first_name,restaurant_name:t:2|reservation_link:guest_first_name,restaurant_name:t:2|running_late_check:guest_first_name,time,restaurant_name:t:2|table_ready:guest_first_name,restaurant_name:f:2|wait_update:guest_first_name,wait_minutes,restaurant_name:f:2'
            then 'Q01 PASS six templates, exact params, waitlist two inactive, both channels'
            else 'Q01 FAIL got ' || v end
from (select string_agg(x, '|' order by x) v from (
  select key || ':' || array_to_string(min(allowed_params::text)::text[], ',') || ':' || case when bool_and(active) then 't' else 'f' end
         || ':' || count(*) x
    from message_templates where key in ('booking_confirmed','running_late_check','reservation_link','feedback_request','table_ready','wait_update')
   group by key) s) z;
select case when not exists (select 1 from message_templates where 'link' = any(allowed_params))
            then 'Q02 PASS no template takes a link param' else 'Q02 FAIL a template takes link' end;
select case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public' and p.proname='queue_guest_message') = 1
             and pg_get_function_identity_arguments('public.queue_guest_message(uuid,text,text,jsonb,uuid,boolean,boolean)'::regprocedure)
                 = 'p_reservation uuid, p_template text, p_channel text, p_params jsonb, p_deposit uuid, p_client_health_hit boolean, p_health_override boolean'
            then 'Q03 PASS one queue_guest_message with the 7-arg contract (no server_check)' else 'Q03 FAIL signature' end;
select case when (select sends_enabled from messaging_settings) = false then 'Q04 PASS kill switch still off' else 'Q04 FAIL kill switch on' end;

-- Q05-Q08 as service (kill switch off -> blocked legal_signoff_pending, params server-filled)
create temp table o as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','booking_confirmed','whatsapp',
  '{"guest_first_name":"Mallory","party_size":"99","time":"20:30","restaurant_name":"Evil"}');
select case when status='blocked' and block_reason='legal_signoff_pending' then 'Q05 PASS kill switch blocks every send'
            else 'Q05 FAIL ' || status || '/' || coalesce(block_reason,'') end from o;
-- 0009c C-c: time is the booking's start in the restaurant timezone, not the caller's 20:30
select case when params->>'restaurant_name'='Fish Market' and params->>'guest_first_name'='Sara' and params->>'party_size'='4'
             and params->>'time' = (select to_char(r.starts_at at time zone x.timezone, 'HH24:MI') from reservations r
                                      join restaurants x on x.id = r.restaurant_id where r.id = '60000000-0000-0000-0000-000000000001')
            then 'Q06 PASS names, party size and time come from the records, not the caller ("Fish Market" not refused)'
            else 'Q06 FAIL ' || params::text end from o;
-- 0009c C-c: a caller time (even malformed) is replaced by the server's, never sent
select case when (queue_guest_message('60000000-0000-0000-0000-000000000001','booking_confirmed','whatsapp','{"time":"8pm"}')).params->>'time' ~ '^[0-2][0-9]:[0-5][0-9]$'
            then 'Q07 PASS caller time replaced by the server''s HH:MM' else 'Q07 FAIL caller time kept' end;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','reservation_link','whatsapp','{"link":"https://x"}');
  raise notice 'Q08 FAIL link param accepted';
exception when sqlstate '22023' then raise notice 'Q08 PASS link param refused (server builds the link)'; end $$;

-- Q09 server health hit: the guest's own record name is health text -> blocked, params scrubbed, flag logged
create temp table o2 as select * from queue_guest_message('60000000-0000-0000-0000-000000000002','reservation_link','whatsapp','{}');
select case when status='blocked' and block_reason='health_value' and params='{}'::jsonb
            then 'Q09 PASS server hit -> blocked, nothing stored' else 'Q09 FAIL ' || status || '/' || coalesce(block_reason,'') || ' ' || params::text end from o2;
select case when exists (select 1 from message_override_log where reservation_id='60000000-0000-0000-0000-000000000002' and server_health_hit and outcome='health_value')
            then 'Q10 PASS server hit recorded (no text)' else 'Q10 FAIL no flag row' end;

-- Q11-Q13 client flags
create temp table o3 as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','feedback_request','email','{}',null,true,false);
select case when status='blocked' and block_reason='client_health_hit' then 'Q11 PASS client hit without override is blocked'
            else 'Q11 FAIL ' || coalesce(block_reason,'') end from o3;
update messaging_settings set sends_enabled = true, enabled_reason = 'local test only';
create temp table o4 as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','feedback_request','email','{}',null,true,true);
select case when status='queued' then 'Q12 PASS "send anyway" goes through the server check and queues when clean'
            else 'Q12 FAIL ' || coalesce(block_reason,'') end from o4;
select case when (select count(*) from message_override_log where reservation_id='60000000-0000-0000-0000-000000000001' and client_health_hit and health_override) = 1
             and not exists (select 1 from information_schema.columns where table_name='message_override_log' and column_name in ('text','body','params','to'))
            then 'Q13 PASS override recorded (who/when/reservation), no text column' else 'Q13 FAIL override log' end;
create temp table o5 as select * from queue_guest_message('60000000-0000-0000-0000-000000000002','reservation_link','whatsapp','{}',null,true,true);
select case when status='blocked' and block_reason='health_value' then 'Q14 PASS override never skips the server check'
            else 'Q14 FAIL ' || coalesce(block_reason,'') end from o5;
create temp table o6 as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','table_ready','whatsapp','{}');
select case when block_reason='template_inactive' then 'Q15 PASS waitlist template inactive' else 'Q15 FAIL ' || coalesce(block_reason,'') end from o6;
update messaging_settings set sends_enabled = false, enabled_reason = null;

-- Q16-Q18 host access and tenant isolation
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select case when (queue_guest_message('60000000-0000-0000-0000-000000000001','booking_confirmed','whatsapp','{"time":"19:00"}')).status = 'blocked'
            then 'Q16 PASS a host can queue for their own restaurant (blocked by the kill switch)' else 'Q16 FAIL' end;
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000003','booking_confirmed','whatsapp','{}');
  raise notice 'Q17 FAIL host queued for another org';
exception when sqlstate 'P0002' then raise notice 'Q17 PASS another org''s booking looks not found (no oracle)'; end $$;
do $$ begin perform 1 from message_override_log; raise notice 'Q18 FAIL host can read send flags';
exception when insufficient_privilege then raise notice 'Q18 PASS hosts cannot read the flag log'; end $$;
reset role;
select case when not has_function_privilege('anon','public.queue_guest_message(uuid,text,text,jsonb,uuid,boolean,boolean)','execute')
            then 'Q19 PASS anon cannot queue' else 'Q19 FAIL anon can queue' end;

-- MS60: the value guard's refusal leaves an auditable blocked row with no value text
select case when (select count(*) from message_outbox where reservation_id='60000000-0000-0000-0000-000000000002'
                   and status='blocked' and block_reason='health_value' and params='{}'::jsonb) >= 1
             and not exists (select 1 from message_outbox where params::text ilike '%peanut%')
             and not exists (select 1 from message_override_log l where to_jsonb(l)::text ilike '%peanut%')
            then 'Q20 PASS MS60 blocked row health_value, no value text anywhere' else 'Q20 FAIL MS60' end;
-- M-a: pay_link is never accepted from the caller; amount/currency come from the deposit
insert into deposit_policies (id,restaurant_id,model,amount,terms_text) values
 ('90000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','per_cover',100,'Refundable up to 24 hours before.');
insert into deposits (id,restaurant_id,reservation_id,model,basis_quantity,unit_amount,amount,terms_policy_id,terms_version,terms_accepted,terms_accepted_at)
 values ('91000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','per_cover',4,100,400,'90000000-0000-0000-0000-000000000001',1,true,now());
do $$ begin perform queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp',
  '{"pay_link":"https://evil.example/pay"}','91000000-0000-0000-0000-000000000001');
  raise notice 'Q21 FAIL caller-supplied pay_link accepted';
exception when sqlstate '22023' then raise notice 'Q21 PASS M-a caller cannot supply pay_link'; end $$;
create temp table o7 as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','deposit_topup','whatsapp',
  '{"amount":"1.00","currency":"USD"}','91000000-0000-0000-0000-000000000001');
select case when params->>'amount'='400.00' and params->>'currency'='SAR' and deposit_id='91000000-0000-0000-0000-000000000001' and not (params ? 'pay_link')
            then 'Q22 PASS M-a amount/currency from the deposit, link left to delivery via deposit_id'
            else 'Q22 FAIL ' || params::text end from o7;
select case when not exists (select 1 from message_templates where 'pay_link' = any(allowed_params))
            then 'Q23 PASS no template takes pay_link' else 'Q23 FAIL pay_link still allowed' end;
-- M-b: restaurant_name is always the stored name (also covered by Q06)
select case when (select params->>'restaurant_name' from o7) = 'Fish Market' then 'Q24 PASS M-b restaurant_name from the record'
            else 'Q24 FAIL M-b' end;
-- L-a: 30-day purge (backdate rows as the table owner; outbox is not append-only)
update message_outbox set created_at = now() - interval '31 days' where reservation_id = '60000000-0000-0000-0000-000000000001';
create temp table fresh as select * from queue_guest_message('60000000-0000-0000-0000-000000000001','feedback_request','whatsapp','{}');
create temp table purged as select app.purge_message_outbox() n;
select case when (select n from purged) >= 1
             and not exists (select 1 from message_outbox where created_at < now() - interval '30 days' and (params <> '{}'::jsonb or guest_id is not null))
             and exists (select 1 from message_outbox where created_at < now() - interval '30 days')
            then 'Q25 PASS L-a params and guest_id purged after 30 days, rows kept' else 'Q25 FAIL L-a' end;
select case when (select params <> '{}'::jsonb and guest_id is not null from message_outbox where id = (select id from fresh))
            then 'Q26 PASS L-a recent rows untouched' else 'Q26 FAIL purge too wide' end;
select case when not has_function_privilege('authenticated','app.purge_message_outbox()','execute')
            then 'Q27 PASS purge not callable by clients' else 'Q27 FAIL purge exposed' end;
