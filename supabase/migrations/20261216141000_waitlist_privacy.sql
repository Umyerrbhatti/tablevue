-- ============================================================================
-- TableVue · Migration 0007q2 · Waitlist privacy fixes (Tariq's conditional gate on 0007q)
-- RENUMBERED 16 Dec (was 20261209100000).
-- Runs after 0007q. Idempotent. READY FOR QA, NOT LIVE. 0007q (1bfd6e8) is unchanged.
--   W-a Clients no longer read waitlist_entries.phone_e164: SELECT becomes column-level for
--       authenticated (every column except phone_e164). They read phone_last4 (generated). The
--       full number is revealed only by reveal_waitlist_phone(entry, reason): hosts with reason
--       table_ready, managers with any reason (call_guest, table_ready, service_recovery), audited ACCESS / DENIED with the reason code, never the number.
--   W-b The 24 h job also clears the party name: after 24 h party_name becomes 'Walk-in' and
--       the phone is cleared (open or closed entries). party_name_purged_at records it.
--       Lead answer to the 0007q open question: yes, clear it.
--   W-c add_to_waitlist is rate limited like check-in: 30 per minute per staff user.
-- ============================================================================
begin;

-- W-a
alter table public.waitlist_entries add column if not exists phone_last4 text
  generated always as (right(phone_e164, 4)) stored;
revoke select on public.waitlist_entries from authenticated;
do $$
declare v_cols text;
begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into v_cols
    from pg_attribute where attrelid = 'public.waitlist_entries'::regclass and attnum > 0 and not attisdropped
     and attname not in ('phone_e164');
  execute format('grant select (%s) on public.waitlist_entries to authenticated', v_cols);
end $$;

create or replace function public.reveal_waitlist_phone(p_entry_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.waitlist_entries;
begin
  if p_reason is null or p_reason not in ('call_guest','table_ready','service_recovery') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into w from public.waitlist_entries where id = p_entry_id;
  -- Lead (9 Dec): hosts may reveal with reason table_ready (to call the party); other reasons are managers only.
  if w.id is null or not (app.has_role(w.restaurant_id, 'manager')
                          or (p_reason = 'table_ready' and app.has_role(w.restaurant_id, 'host'))) then
    insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
    values (w.org_id, w.restaurant_id, 'waitlist_phone_reveal', coalesce(p_entry_id::text, 'null'), 'DENIED',
            jsonb_build_object('reason', case when w.id is null then 'no_such_entry' else 'not_permitted' end,
                               'reason_code', p_reason), (select auth.uid()));
    return jsonb_build_object('result', 'not_found');
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (w.org_id, w.restaurant_id, 'waitlist_phone_reveal', w.id::text, 'ACCESS',
          jsonb_build_object('reason_code', p_reason, 'has_phone', w.phone_e164 is not null), (select auth.uid()));
  return jsonb_build_object('result', 'ok', 'phone', w.phone_e164);
end $$;

-- phone_last4 is contact data too: audited as present/len only (0007g AC01).
create or replace function app.audit_sensitive_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['guest_request','guest_request_original','body','comment','notes','note',
               'allergen_code','severity','epipen_carried','evidence','reason','waived_reason',
               'phone_e164','party_name','phone_last4']
$$;

-- W-b
alter table public.waitlist_entries add column if not exists party_name_purged_at timestamptz;
create or replace function app.purge_waitlist_phones() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  update public.waitlist_entries
     set phone_e164 = null,
         phone_purged_at = case when phone_e164 is not null then now() else phone_purged_at end,
         party_name = 'Walk-in', party_name_purged_at = now()
   where created_at < now() - interval '24 hours'
     and (phone_e164 is not null or party_name_purged_at is null);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- W-c
create or replace function public.add_to_waitlist(
  p_restaurant_id uuid, p_party_name text, p_party_size int, p_phone text default null, p_quoted_wait_min int default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_phone text; v_id uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  perform app.rate_limit('waitlist-add:' || coalesce((select auth.uid())::text, 'service'), 30, interval '1 minute');
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  v_phone := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), '');
  insert into public.waitlist_entries (org_id, restaurant_id, party_name, party_size, phone_e164, quoted_wait_min, created_by)
  values (v_org, p_restaurant_id, btrim(p_party_name), p_party_size, v_phone, p_quoted_wait_min, (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

revoke all on function public.reveal_waitlist_phone(uuid, text) from public, anon;
grant execute on function public.reveal_waitlist_phone(uuid, text) to authenticated;

commit;
