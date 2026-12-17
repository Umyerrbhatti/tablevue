# TableVue database

Supabase/PostgreSQL 15+ schema for TableVue: migrations and behaviour tests.

- `supabase/migrations/` applies in filename order: 0002 (guest CRM, tags, feedback), 0003 (fine dining), 0004 (deposit terms, guest flags), 0005 (print agents and queue), 0005.1 (append-only fix and PDPL erasure), 0005.2 (privilege hardening: no TRUNCATE for API roles, EXECUTE allowlist, role-based is_service), 0006 (guest links and QR check-in, public booking requests, TRUNCATE guards on financial and audit tables, per-table DML grants).
- `supabase/tests/` holds the behaviour suites and a local Supabase stub (auth schema, roles, auth.uid(), auth.jwt()).
- `supabase/run_all.sh` runs every suite on a throwaway instance. It applies the chain twice to check idempotency.

Run (isolated PostgreSQL 15 or 16 only, never a shared or live database):

    cd supabase && PGURL=postgres://postgres@localhost:5432 ./run_all.sh

Test data is fictional. Do not run against production.

Status reports live in `docs/reports/`. Nothing in this repo has been applied to staging or production yet.

## Deploy checklist (staging/production)
1. Apply the migrations in filename order, with one named owner. Never apply them from a laptop to production.
2. Enable `pg_cron` **before** applying 0007c/0007d. Their scheduling blocks run only once, so if pg_cron is enabled later, re-run those blocks or schedule the jobs by hand: `app.purge_checkin_attempts()` plus the three below. Otherwise schedule these daily:
   - `app.purge_rate_limits()`
   - `app.purge_booking_requests()` (PDPL: contact details of unconfirmed web requests after 30 days)
   - `app.purge_health_notes()` (PDPL: companion allergy notes 30 days after the visit)
   - Messaging drafts (0009a/0009c, once applied; 0009c schedules them itself when pg_cron is present):
     - `app.purge_message_outbox()` (message params and guest link cleared 30 days after queueing)
     - `app.purge_message_override_log()` ("send anyway" / health-hit log kept 12 months)
     - `app.purge_reservation_create_requests()` (create_reservation retry keys kept 7 days)
   - **No pg_cron (production today): use the `retention-purge` Edge Function instead** (0010a, Karim owns it).
     One call runs every purge above via `public.run_retention_purges()` (service role only), logs counts and
     SQLSTATEs only in `app.retention_purge_runs`, and returns non-2xx if any purge failed.
     - Secret: set `PURGE_JOB_SECRET` (32+ random chars) with `supabase secrets set`; never in code, config or env files.
     - Deploy (Umair's approval required): `supabase functions deploy retention-purge --no-verify-jwt`.
     - Schedule daily (03:30 Asia/Riyadh) from a scheduler that alerts on non-2xx: `POST .../functions/v1/retention-purge`
       with header `x-purge-secret`. First run with `?dry_run=true` and check the counts.
     - Monitor: `select public.retention_purge_status()` (as service role); alert if `hours_since_last_ok` > 26 or
       `last_run_failed`. If pg_cron is enabled later, schedule `select public.run_retention_purges()` instead and
       stop the function's schedule (not both).
3. Create the Vault secret `tv_rate_limit_pepper` (32+ random bytes). Without it, a locked in-database pepper is used.
4. The Edge Function must pass `p_client_key` (the client IP) to `create_booking_request`, and the host app must retry on SQLSTATE `40001`.
5. Run `supabase/run_all.sh` against the target only if it is a throwaway copy. The test server must use UTF8 encoding (the health matcher uses `normalize()`; Supabase is always UTF8); `run_all.sh` stops early otherwise. On staging, run the catalogue checks (P09–P12, H27) instead.

6. Backups and point-in-time recovery taken before 0007e may still hold free text that the audit log has since redacted. Let them age out within the agreed retention, and record this in the erasure runbook.
7. Data fixes on bookings with a finalized invoice: covers are frozen for every role (0007h). The only way to correct them is a reviewed migration that drops and re-creates `reservations_invoice_lock` in one transaction and writes an `audit_log` row explaining why. Otherwise, issue a credit note.
