# TableVue database

Supabase/PostgreSQL 15+ schema for TableVue: migrations and behaviour tests.

- `supabase/migrations/` applies in filename order: 0002 (guest CRM, tags, feedback), 0003 (fine dining), 0004 (deposit terms, guest flags), 0005 (print agents and queue), 0005.1 (append-only fix and PDPL erasure), 0005.2 (privilege hardening: no TRUNCATE for API roles, EXECUTE allowlist, role-based is_service), 0006 (guest links and QR check-in, public booking requests, TRUNCATE guards on financial and audit tables, per-table DML grants).
- `supabase/tests/` holds the behaviour suites and a local Supabase stub (auth schema, roles, auth.uid(), auth.jwt()).
- `supabase/run_all.sh` runs every suite on a throwaway instance. It applies the chain twice to check idempotency.

Run (isolated PostgreSQL 15 or 16 only, never a shared or live database):

    cd supabase && PGURL=postgres://postgres@localhost:5432 ./run_all.sh

Test data is fictional. Do not run against production.

Status reports live in `docs/reports/`. Nothing in this repo has been applied to staging or production yet.
