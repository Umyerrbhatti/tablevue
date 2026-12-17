-- ============================================================================
-- TableVue · Migration 0010a · One retention entry point for the scheduled purge job (Edge Function)
-- Runs after the chain (drafts optional). Idempotent. READY FOR QA, NOT LIVE.
-- Why: production has no pg_cron, so the per-table cron.schedule blocks never ran and nothing enforces
-- PDPL retention. Umair (17 Dec): the purge runs as an Edge Function (Karim owns it) until he decides
-- on pg_cron. The function calls public.run_retention_purges() with the service role.
--   R1 Calls every app.purge_* that exists (message purges only exist with the drafts), each in its own
--      subtransaction: one failure is recorded and the others still run.
--   R2 p_dry_run: the purges run inside a subtransaction that is rolled back, so counts are real but
--      nothing is deleted.
--   R3 Every run is logged in app.retention_purge_runs (counts and error codes only, never row data or
--      error messages, which can quote values). Append-only; kept 400 days.
--   R4 service_role only. Clients (anon, authenticated) cannot call it.
--   R5 app.retention_purge_status() for monitoring: last ok run, hours since it, failing purges.
-- ============================================================================
begin;

create table if not exists app.retention_purge_runs (
  id        bigint generated always as identity primary key,
  run_at    timestamptz not null default now(),
  dry_run   boolean not null,
  ok        boolean not null,
  results   jsonb not null            -- {"purge_x": {"deleted": n} | {"error": "SQLSTATE"}}
);
revoke all on app.retention_purge_runs from public, anon, authenticated;

create or replace function app.retention_purge_runs_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' or (tg_op in ('DELETE','TRUNCATE') and coalesce(current_setting('app.retention_runs_purge', true), '') <> 'on') then
    raise exception 'retention_purge_runs is append-only' using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else null end;
end $$;
drop trigger if exists retention_purge_runs_guard on app.retention_purge_runs;
create trigger retention_purge_runs_guard before update or delete on app.retention_purge_runs
  for each row execute function app.retention_purge_runs_guard();
drop trigger if exists retention_purge_runs_truncate on app.retention_purge_runs;
create trigger retention_purge_runs_truncate before truncate on app.retention_purge_runs
  for each statement execute function app.retention_purge_runs_guard();

create or replace function public.run_retention_purges(p_dry_run boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_names constant text[] := array['purge_rate_limits','purge_booking_requests','purge_health_notes',
    'purge_checkin_attempts','purge_flagged_requests','purge_floor_request_keys',
    'purge_message_outbox','purge_message_override_log','purge_reservation_create_requests'];
  v_name text; v_n text; v_res jsonb := '{}'; v_ok boolean := true; v_state text;
begin
  if not app.is_service() then
    raise exception 'service role only' using errcode = '42501';
  end if;
  begin   -- R2: everything in here is rolled back for a dry run
    foreach v_name in array v_names loop
      if to_regprocedure('app.' || v_name || '()') is null then
        v_res := v_res || jsonb_build_object(v_name, jsonb_build_object('skipped', 'not installed'));
        continue;
      end if;
      begin   -- R1
        execute format('select app.%I()::text', v_name) into v_n;
        v_res := v_res || jsonb_build_object(v_name, jsonb_build_object('deleted', coalesce(v_n::int, 0)));
      exception when others then
        get stacked diagnostics v_state = returned_sqlstate;
        v_ok := false;
        v_res := v_res || jsonb_build_object(v_name, jsonb_build_object('error', v_state));
      end;
    end loop;
    if p_dry_run then raise exception 'tv_dry_run_rollback' using errcode = 'P0001'; end if;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'tv_dry_run_rollback' then raise; end if;
  end;
  -- 400-day log retention (R3)
  perform set_config('app.retention_runs_purge', 'on', true);
  delete from app.retention_purge_runs where run_at < now() - interval '400 days';
  perform set_config('app.retention_runs_purge', '', true);
  insert into app.retention_purge_runs (dry_run, ok, results) values (coalesce(p_dry_run, false), v_ok, v_res);
  return jsonb_build_object('ok', v_ok, 'dry_run', coalesce(p_dry_run, false), 'results', v_res);
end $$;
revoke all on function public.run_retention_purges(boolean) from public, anon, authenticated;
grant execute on function public.run_retention_purges(boolean) to service_role;

-- R5
create or replace function public.retention_purge_status()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'last_ok_run', (select max(run_at) from app.retention_purge_runs where ok and not dry_run),
    'hours_since_last_ok', round(extract(epoch from now() - (select max(run_at) from app.retention_purge_runs where ok and not dry_run)) / 3600.0, 1),
    'last_run_failed', coalesce((select not ok from app.retention_purge_runs where not dry_run order by run_at desc limit 1), false),
    'failing', coalesce((select jsonb_agg(k) from app.retention_purge_runs r, jsonb_each(r.results) e(k, v)
                          where r.id = (select max(id) from app.retention_purge_runs where not dry_run) and v ? 'error'), '[]'::jsonb))
$$;
revoke all on function public.retention_purge_status() from public, anon, authenticated;
grant execute on function public.retention_purge_status() to service_role;

commit;
