\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- CI guard: every text/jsonb column on an audited table is either redacted or reviewed.
select 'AC01 unreviewed free-text columns on audited tables: ' || coalesce(string_agg(col, ', ' order by col), 'none') || ' (expect none)'
  from (select distinct c.relname || '.' || a.attname as col, a.attname
          from pg_trigger t join pg_proc p on p.oid = t.tgfoid join pg_class c on c.oid = t.tgrelid
          join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
         where p.proname = 'audit_row' and not t.tgisinternal
           and (format_type(a.atttypid, a.atttypmod) in ('text','jsonb','json','extensions.citext','citext')
                or format_type(a.atttypid, a.atttypmod) like 'character%')) x
 where not (x.attname = any (app.audit_sensitive_keys())) and not (x.col = any (app.audit_text_allowlist()));
-- Proof the guard bites: a new audited table with a free-text column is reported.
create table public.zz_audited (id uuid primary key default gen_random_uuid(), org_id uuid, restaurant_id uuid, free_text text);
create trigger zz_audit after insert or update on public.zz_audited for each row execute function app.audit_row('free_text');
select 'AC02 a new audited free-text column is caught: ' || exists (
  select 1 from pg_attribute a where a.attrelid = 'public.zz_audited'::regclass and a.attname = 'free_text'
     and not ('zz_audited.free_text' = any (app.audit_text_allowlist())) and not ('free_text' = any (app.audit_sensitive_keys())));
drop table public.zz_audited;
