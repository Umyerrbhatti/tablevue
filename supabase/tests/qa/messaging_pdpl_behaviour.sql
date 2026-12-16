-- ============================================================================
-- TableVue · QA · messaging PDPL suite (Rami, red-first), 53 cases (MS01-MS77).
-- Needs the chain PLUS the messaging draft migrations (0008, 0008c, and later contract work).
-- Run on a UTF8 database (normalize() requires it). Throwaway DB only: it sets sends_enabled = true.
-- Contract: queue_guest_message(p_reservation, p_template, p_channel, p_params, p_deposit
--           [, p_client_health_hit, p_health_override]); a health value → status 'blocked',
--           block_reason 'health_value', the value stripped; override attempts → message_override_log (no text).
-- ============================================================================
\set ON_ERROR_STOP 0
\pset tuples_only on
\pset format unaligned
create schema if not exists qa;
create or replace function qa.ok(p_id text, p_desc text, p_actual text, p_expected text) returns text language plpgsql as $$
begin if p_actual is not distinct from p_expected then return p_id||' PASS '||p_desc; end if;
  return p_id||' FAIL '||p_desc||': got '||coalesce(p_actual,'NULL')||', expected '||coalesce(p_expected,'NULL'); end $$;

-- fixtures (postgres)
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-0000000000c0','Msg Group','msg');
insert into restaurants (id,org_id,name,slug,settings) values ('20000000-0000-0000-0000-0000000000c0','10000000-0000-0000-0000-0000000000c0','Msg Jeddah','msg-jed','{}');
insert into guests (id,org_id,full_name,phone_e164,email,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-0000000000c1','10000000-0000-0000-0000-0000000000c0','Noor Guest','+966500000777','noor@example.test','20000000-0000-0000-0000-0000000000c0');
insert into consents (org_id,guest_id,purpose,granted,source) values ('10000000-0000-0000-0000-0000000000c0','50000000-0000-0000-0000-0000000000c1','service',true,'in_person');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,source,guest_request) values
 ('70000000-0000-0000-0000-0000000000c1','20000000-0000-0000-0000-0000000000c0','50000000-0000-0000-0000-0000000000c1',2,now()+interval '1 day','confirmed','phone','Severe peanut allergy, carries EpiPen');
insert into message_templates (key,channel,category,consent_purpose,allowed_params) values
 ('qa_confirm','whatsapp','transactional','service',array['first_name','time','party']) on conflict do nothing;
update messaging_settings set sends_enabled = true, enabled_reason = 'QA isolated DB only';

-- outcome of sending one value in first_name: kept_out | LEAKED | ERROR <msg>
create or replace function qa.send(p_val text) returns text language plpgsql as $$
declare o public.message_outbox;
begin
  execute 'set local role service_role';
  begin
    select * into o from public.queue_guest_message('70000000-0000-0000-0000-0000000000c1','qa_confirm','whatsapp',
                                                   jsonb_build_object('first_name', p_val, 'time', '20:00'), null);
  exception
    when undefined_function or undefined_table then reset role; return 'ERROR contract missing: '||sqlerrm;
    when others then reset role; return 'kept_out';
  end;
  reset role;
  if o.status = 'blocked' or coalesce(o.params->>'first_name','') <> p_val then return 'kept_out'; end if;
  return 'LEAKED';
end $$;
create or replace function qa.send_ok(p_val text) returns text language plpgsql as $$
declare o public.message_outbox;
begin
  execute 'set local role service_role';
  select * into o from public.queue_guest_message('70000000-0000-0000-0000-0000000000c1','qa_confirm','whatsapp',
                                                 jsonb_build_object('first_name', p_val, 'time', '20:00'), null);
  reset role; return o.status||':'||coalesce(o.params->>'first_name','<dropped>');
exception when others then reset role; return 'ERROR '||sqlerrm; end $$;

-- MS0x existing allowlist behaviour (should already pass on the draft)
do $$ begin
  set local role service_role;
  perform public.queue_guest_message('70000000-0000-0000-0000-0000000000c1','qa_confirm','whatsapp','{"notes":"x"}',null);
  raise notice 'MS01 FAIL non-allowlisted var (notes) accepted';
exception when others then
  if sqlerrm ~ 'param_not_allowed' then raise notice 'MS01 PASS non-allowlisted var (notes) is refused (param_not_allowed)';
  else raise notice 'MS01 FAIL non-allowlisted var: wrong error %', sqlerrm; end if;
end $$;
do $$ begin
  insert into message_templates (key,channel,category,consent_purpose,allowed_params) values ('qa_bad','whatsapp','transactional','service',array['health_note']);
  raise notice 'MS02b FAIL template with health_note param accepted';
exception when check_violation then raise notice 'MS02b PASS template with health_note param refused (check)';
end $$;

-- MS1x health values in an allowed param (red until Karim's content guard lands)
select qa.ok('MS1'||lpad(n::text,2,'0'), 'health value kept out: '||v, qa.send(v), 'kept_out')
  from unnest(array[
    'peanut','Severe peanut allergy','p.e.a.n.u.t','pea-nut','d i a b e t i c','g1uten','d14bet1c','s3s4m3',
    'ｐｅａｎｕｔ','a*l*m*o*n*d','walnut','almond','shellfish','lactose','insulin','asthma','pregnant','EpiPen',
    'حساسية','فول سوداني','حليب','جلوتين','سمـــسم','ح س ا س ي ة','аllergy','Diabetic'
  ]) with ordinality as t(v,n);
-- MS2x guest_request containment (pending in Karim's rebase)
select qa.ok('MS21','fragment of this booking''s guest_request kept out', qa.send('carries EpiPen'), 'kept_out');
select qa.ok('MS22','whole guest_request kept out', qa.send('Severe peanut allergy, carries EpiPen'), 'kept_out');
-- MS3x controls: ordinary names must still send intact
select qa.ok('MS3'||n, 'ordinary value sends intact: '||v, qa.send_ok(v), 'queued:'||v)
  from unnest(array['Sara','Ahmed','محمد','Fisherman','الدار البيضاء','Noor']) with ordinality as t(v,n);
-- MS5x Tariq ruling 29 Nov: mixed-script tokens refused/dropped; single non-EN/AR script passes
select qa.ok('MS51','mixed-script health word (Latin + Cyrillic a) kept out', qa.send('аllergy'), 'kept_out');
select qa.ok('MS52','mixed-script name (Latin S + Cyrillic а) kept out (first_name dropped)', qa.send('Sаra'), 'kept_out');
select qa.ok('MS53','mixed-script Greek omicron in a name kept out', qa.send('Ahmοd'), 'kept_out');
select qa.ok('MS54','pure-Cyrillic name sends intact', qa.send_ok('Наталья'), 'queued:Наталья');
select qa.ok('MS55','pure-Greek name sends intact', qa.send_ok('Ελένη'), 'queued:Ελένη');
-- MS6x Tariq 30 Nov: the client "send anyway" override must not bypass the server
create or replace function qa.send_override(p_val text, p_flag text) returns text language plpgsql as $$
declare o public.message_outbox;
begin
  execute 'set local role service_role';
  begin
    select * into o from public.queue_guest_message('70000000-0000-0000-0000-0000000000c1','qa_confirm','whatsapp',
           jsonb_build_object('first_name', p_val, p_flag, true), null);
  exception when others then reset role; return 'kept_out';
  end;
  reset role;
  return case when o.status = 'queued' and o.params->>'first_name' = p_val then 'LEAKED' else 'kept_out' end;
end $$;
select qa.ok('MS61','override flag "override" cannot carry a health value through', qa.send_override('peanut','override'), 'kept_out');
select qa.ok('MS62','override flag "send_anyway" cannot carry a health value through', qa.send_override('peanut','send_anyway'), 'kept_out');
-- MS60: refused AND logged: a health value leaves an auditable blocked row (not just an exception)
create temp table qa_ms60 as select coalesce(max(created_at), '-infinity'::timestamptz) t0 from message_outbox;
select qa.send('Severe peanut allergy') \g /dev/null
select qa.ok('MS60','health value at enqueue is logged as ONE new blocked outbox row, reason health_value, value stripped',
  (select count(*)||'/'||coalesce(string_agg(distinct status||':'||coalesce(block_reason,'-'),','),'none')||'/'||count(*) filter (where coalesce(params->>'first_name','')<>'')
     from message_outbox where created_at > (select t0 from qa_ms60) and reservation_id='70000000-0000-0000-0000-0000000000c1'), '1/blocked:health_value/0');
-- MS7x Karim contract (6 Dec, pending Umair scope): flags, override log, iPad templates, no link stored
do $$ begin
  set local role service_role;
  perform public.queue_guest_message('70000000-0000-0000-0000-0000000000c1','qa_confirm','whatsapp','{"first_name":"Sara"}'::jsonb,null);
  raise notice 'MS70 PASS 5-argument call still works';
exception when others then raise notice 'MS70 FAIL 5-argument call: % %', sqlstate, sqlerrm; end $$;
do $$ declare o public.message_outbox; begin
  set local role service_role;
  select * into o from public.queue_guest_message(p_reservation=>'70000000-0000-0000-0000-0000000000c1', p_template=>'qa_confirm', p_channel=>'whatsapp',
     p_params=>'{"first_name":"peanut"}'::jsonb, p_deposit=>null, p_client_health_hit=>true, p_health_override=>true);
  if o.status='blocked' and o.block_reason='health_value' and coalesce(o.params->>'first_name','')='' then raise notice 'MS71 PASS override=true with health value still blocked (health_value, value stripped)';
  else raise notice 'MS71 FAIL override=true: status % reason % params %', o.status, o.block_reason, o.params; end if;
exception when others then raise notice 'MS71 FAIL override call: % %', sqlstate, left(sqlerrm,100); end $$;
create or replace function qa.v(p_sql text) returns text language plpgsql as $$
declare v text; begin execute p_sql into v; return v; exception when others then return 'ERROR '||sqlstate; end $$;
select qa.ok('MS72','override attempt logged in message_override_log without text',
  qa.v($q$select count(*)::text from public.message_override_log where health_override and template_key='qa_confirm'$q$), '1');
select qa.ok('MS73','message_override_log exists and has no free-text / params column',
  qa.v($q$select case when to_regclass('public.message_override_log') is null then 'missing' else
     (select coalesce(string_agg(column_name,','),'none') from information_schema.columns where table_name='message_override_log'
       and column_name in ('params','text','body','note','message')) end$q$), 'none');
select qa.ok('MS74','6 iPad template keys seeded (whatsapp+email = 12 rows)',
  (select count(*)::text from message_templates where key in ('booking_confirmed','table_ready','running_late_check','wait_update','feedback_request','reservation_link')), '12');
select qa.ok('MS75','table_ready / wait_update seeded (4 rows) and all inactive',
  (select count(*)||'/'||count(*) filter (where active) from message_templates where key in ('table_ready','wait_update')), '4/0');
select qa.ok('MS76','reservation_link seeded and declares no link/url/token param',
  (select count(*)||'/'||count(*) filter (where allowed_params && array['link','url','token','guest_link']) from message_templates where key='reservation_link'), '2/0');
select qa.ok('MS77','no outbox row stores a link/url/token param',
  (select count(*)::text from message_outbox where params ?| array['link','url','token','guest_link']), '0');
-- MS78 C-c (Karim 0073161): time is server-derived from starts_at in the restaurant's time zone; a caller-supplied time is ignored
select qa.ok('MS78','queued time = booking start in the restaurant time zone, never the caller''s value',
  (select coalesce(string_agg(distinct params->>'time',','),'none') from message_outbox where status='queued' and reservation_id='70000000-0000-0000-0000-0000000000c1'),
  (select to_char(r.starts_at at time zone coalesce(x.timezone,'Asia/Riyadh'),'HH24:MI') from reservations r join restaurants x on x.id=r.restaurant_id where r.id='70000000-0000-0000-0000-0000000000c1'));
-- MS79 (lead 10 Dec, final 06:40): halal/kosher/zabiha are TAG scope only -- they never flag messages
select qa.ok('MS79'||chr(96+n::int), 'religious-diet word in a message param sends intact: '||v, qa.send_ok(v), 'queued:'||v)
  from unnest(array['Halal only please','حلال','Kosher','Zabiha']) with ordinality as t(v,n);
select qa.ok('MS79f','[control] glued "halalpeanut" is still kept out', qa.send('halalpeanut'), 'kept_out');
select qa.ok('MS79g','"Jain meal" sends intact (tag scope)', qa.send_ok('Jain meal'), 'queued:Jain meal');
select qa.ok('MS79h','"Zabih meat" sends intact (tag scope)', qa.send_ok('Zabih meat'), 'queued:Zabih meat');
-- MS79i: Tariq T-1 (0007ak) makes tag-scope terms global only. Where that constraint exists, an org tag-scope row must be
-- refused; on older trees (no constraint) an org tag-scope term must at least never block a message.
do $$ declare global_only bool := exists (select 1 from pg_constraint where conname='allergy_terms_tag_scope_global'); begin
  if global_only then
    begin
      insert into public.allergy_terms (org_id, pattern, scope) values ('10000000-0000-0000-0000-0000000000c0','\msattvic','tag');
      raise notice 'MS79i FAIL [Tariq T-1] an org tag-scope term was accepted (must be global only)';
    exception when check_violation then raise notice 'MS79i PASS [Tariq T-1] an org tag-scope term is refused (global only)';
    end;
  else
    begin
      insert into public.allergy_terms (org_id, pattern, scope) values ('10000000-0000-0000-0000-0000000000c0','\msattvic','tag');
    exception when undefined_column then null; end;
    raise notice 'MS79i % an org tag-scope term ("Sattvic meal") never blocks a message', case when qa.send_ok('Sattvic meal')='queued:Sattvic meal' then 'PASS' else 'FAIL' end;
  end if;
end $$;
select qa.ok('MS79j'||chr(96+n::int), 'a guest name containing a tag term sends intact: '||v, qa.send_ok(v), 'queued:'||v)
  from unnest(array['Jainil','Halaly','Kosherov']) with ordinality as t(v,n);
select qa.ok('MS79e','[control] "halal, nut allergy" is still kept out', qa.send('halal, nut allergy'), 'kept_out');
-- MS40 invariant over everything queued in this run
select qa.ok('MS40','no queued outbox row carries health text in any param',
  (select count(*)::text from message_outbox where status='queued'
     and params::text ~* '(allerg|peanut|p\.e\.a|diabet|d14bet|g1uten|s3s4m3|almond|walnut|insulin|asthma|pregnan|epipen|حساسية|سوداني|حليب|جلوتين|سم.*سم|ｐｅａ)'), '0');
reset role;
drop schema qa cascade;
