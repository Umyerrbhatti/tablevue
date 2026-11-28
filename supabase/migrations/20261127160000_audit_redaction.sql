-- ============================================================================
-- TableVue · Migration 0007e · Audit log never stores free text or health data (Tariq M-6)
-- Target: Supabase, PostgreSQL 15+. Runs after 0007d. Idempotent.
--
-- The generic audit trigger (app.audit_row) copied column values into audit_log, which is
-- append-only. That put guest_request text (often allergies), staff note bodies, review comments
-- and guest allergen details into a table that cannot be erased (PDPL erasure / minimisation).
-- Now sensitive columns are recorded only as "present/changed + length", never their content.
-- Existing audit rows holding such content are redacted once, through the 0005.1 redaction path.
-- ============================================================================
begin;

create or replace function app.audit_sensitive_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['guest_request','guest_request_original','body','comment','notes','note',
               'allergen_code','severity','epipen_carried','evidence']
$$;

create or replace function app.audit_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  v_new jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
  v_changes jsonb := '{}';
  v_sens text[] := app.audit_sensitive_keys();
  k text;
begin
  if tg_op = 'UPDATE' then
    foreach k in array tg_argv loop
      if v_old -> k is distinct from v_new -> k then
        if k = any (v_sens) then
          v_changes := v_changes || jsonb_build_object(k, jsonb_build_object(
            'changed', true,
            'old_len', length(v_old ->> k), 'new_len', length(v_new ->> k)));
        else
          v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('old', v_old -> k, 'new', v_new -> k));
        end if;
      end if;
    end loop;
    if v_changes = '{}' then return null; end if;
  else
    v_changes := v_row;
    foreach k in array v_sens loop
      if v_changes ? k and v_changes -> k <> 'null'::jsonb then
        v_changes := jsonb_set(v_changes, array[k], jsonb_build_object('present', true, 'len', length(v_changes ->> k)));
      end if;
    end loop;
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values ((v_row ->> 'org_id')::uuid,
          (v_row ->> 'restaurant_id')::uuid,
          tg_table_name,
          coalesce(v_row ->> 'id',
                   concat_ws(':', v_row ->> 'reservation_id', v_row ->> 'guest_id', v_row ->> 'tag_id')),
          tg_op, v_changes, (select auth.uid()));
  return null;
end $$;

-- One-time clean-up of rows written before this migration (owner-only redaction path, 0005.1).
do $$ declare v_n int; begin
  perform set_config('app.audit_redaction', 'on', true);
  update public.audit_log a set changes = '{"redacted": true}'::jsonb
   where a.changes <> '{"redacted": true}'::jsonb
     and exists (select 1 from unnest(app.audit_sensitive_keys()) k
                  where a.changes ? k
                    and jsonb_typeof(a.changes -> k) <> 'null'
                    and not (jsonb_typeof(a.changes -> k) = 'object'
                             and ((a.changes -> k) ? 'present' or (a.changes -> k) ? 'changed')));
  get diagnostics v_n = row_count;
  perform set_config('app.audit_redaction', '', true);
  raise notice 'audit rows redacted: %', v_n;
end $$;

revoke all on function app.audit_sensitive_keys() from public, anon;

commit;
