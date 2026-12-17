-- Behaviour tests for 20261217090000_retention_purge_runner.sql (0010a) (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into public.rpc_rate_limits (bucket, window_start, hits) values
 ('rp-old', now() - interval '5 days', 1), ('rp-new', now(), 1);
-- A deliberately broken purge proves one failure does not stop the others (R1). On the chain alone this
-- name is not installed yet; with the drafts it is, so the test replaces it only when absent.
do $o$ begin
  if to_regprocedure('app.purge_message_outbox()') is null then
    execute $f$create function app.purge_message_outbox() returns int language plpgsql as $b$
      begin raise exception 'boom %', 'secret-value' using errcode = '22012'; end $b$ $f$;
  end if;
end $o$;
create temp table out (name text primary key, v jsonb);
grant all on out to service_role;
set role service_role;
insert into out values ('dry', public.run_retention_purges(true));
reset role;
select 'RP01 ' || case when (select (v #>> '{results,purge_rate_limits,deleted}')::int from out where name='dry') >= 1
                        and exists (select 1 from rpc_rate_limits where bucket='rp-old')
                      then 'PASS dry run reports the real count and deletes nothing' else 'FAIL dry run' end;
set role service_role;
insert into out values ('run', public.run_retention_purges());
reset role;
select 'RP02 ' || case when not exists (select 1 from rpc_rate_limits where bucket='rp-old') and exists (select 1 from rpc_rate_limits where bucket='rp-new')
                      then 'PASS real run deletes only expired rows' else 'FAIL real run' end;
select 'RP03 ' || case when (select v #>> '{results,purge_message_outbox,error}' from out where name='run') is not null
                        and (select (v->>'ok')::boolean from out where name='run') = false
                        and (select v #>> '{results,purge_booking_requests,deleted}' from out where name='run') is not null
                      then 'PASS one failing purge is reported, the others still run' else 'FAIL isolation: ' || (select v::text from out where name='run') end;
select 'RP04 ' || case when (select v::text from out where name='run') not like '%secret-value%'
                        and not exists (select 1 from app.retention_purge_runs where results::text like '%secret-value%')
                      then 'PASS only SQLSTATEs are logged, never error text' else 'FAIL error text leaked' end;
select 'RP05 ' || case when (select count(*) from app.retention_purge_runs) = 2
                        and (select count(*) from app.retention_purge_runs where dry_run) = 1
                      then 'PASS every run (dry and real) is logged' else 'FAIL run log' end;
set role service_role;
insert into out values ('status', public.retention_purge_status());
reset role;
select 'RP06 ' || case when (select v->>'last_run_failed' from out where name='status') = 'true'
                        and (select v->'failing' from out where name='status') ? 'purge_message_outbox'
                      then 'PASS status shows the failing purge for alerting' else 'FAIL status: ' || (select v::text from out where name='status') end;
set role authenticated;
do $$ begin perform public.run_retention_purges(true); raise notice 'RP07 FAIL client ran the purge';
exception when insufficient_privilege then raise notice 'RP07 PASS clients cannot run the purge'; end $$;
reset role;
do $$ begin update app.retention_purge_runs set ok = true; raise notice 'RP08 FAIL run log edited';
exception when insufficient_privilege then raise notice 'RP08 PASS run log is append-only'; end $$;
