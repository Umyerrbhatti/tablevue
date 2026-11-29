# TableVue: technology stack and libraries

Status as of 29 Nov 2026. Taken from the work done so far across the team's branches.

## Languages

| Layer | Language | Where it lives |
|---|---|---|
| Database logic (tables, triggers, functions, row-level security, scheduled jobs) | PostgreSQL SQL and PL/pgSQL | `supabase/migrations/`, `supabase/tests/` |
| Database tests | SQL test scripts run by a bash runner | `supabase/run_all.sh` |
| Host app (iPad), guest page, booking page | Plain JavaScript in single HTML files (no framework) | Maya's builds, e.g. `maya/host-scan-seat/` |
| Portal (web management) | Plain JavaScript, shared core module `tablevue-core.js` (v1.5.0) | `maya/portal-v4/` |
| UI and flow tests | JavaScript (Node.js) with Playwright | `*.test.js`, `test-*.js` |
| Print bridge | JavaScript (ESC/POS printer commands) | `escpos.js`, `agent.js` |
| Dashboard | Plain JavaScript on the dashboard runtime | `dashboard/worklab/` |
| Build and run scripts | Bash | `run_all.sh`, `rehearse_backup_restore.sh` |

Nothing in the product uses a UI framework such as React or Vue. The host app is one self-contained HTML file.

## Platform

- **Database:** PostgreSQL 17 hosted on Supabase, in the Tokyo region (ap-northeast-1). Accepted by legal for now; can move later.
- **Test database:** PostgreSQL 16 running locally in a throwaway instance (not production).
- **Hosting:** the database is on Supabase. The app hosting is not yet set up.
- **Version control:** GitHub, repository `Umyerrbhatti/tablevue`.

## Libraries and tools in use

### Database and deployment
- **Supabase CLI 3.4.0**: applies migrations and links the project.
- **pg_dump / pg_restore** (PostgreSQL client tools): backup and restore rehearsal.
- **pg_cron** (not yet enabled): scheduled purge job.
- **Supabase Auth helpers** (`auth.uid()`, `auth.jwt()`): used in the local stub for tests.

### Testing
- **Playwright** (Chromium): browser flow tests for the host app, booking page and portal.
- **Node.js test scripts** (built-in test runner style, in files such as `test-seat-flow.js`).
- **axe-core**: accessibility audits.
- **jsQR and pngjs**: decode test QR codes in the portal confirmation suite (a dependency that is missing on the QA machine, so `test-conf` can't run there yet).
- **Bash**: `run_all.sh`, which applies the migration chain twice and runs every suite.

### Portal and front end
- **qrcode.js**: QR code generation in the portal.
- **tablevue-core.js** (1.5.0): our own shared module for check-in, arrivals and seating logic. Not a third-party library.

### Print
- **escpos.js**: builds receipt and notes-slip print commands. Printing goes through a bridge; production sends through the cloud print agent, and the direct LAN bridge is dev-only.

### Dashboard
- **d3** (v7): charts on the team dashboard (the Worklab dashboard is served by the dashboard runtime).

## Things not yet decided or set up
- **Messaging providers:** WhatsApp and email providers not chosen; their data processing agreements are open.
- **App hosting:** not chosen.
- **Payments:** no payment provider chosen yet (refund policy and owner open).

## Versions to confirm
- Node.js version for the test scripts: not recorded in the repo yet.
- Playwright and axe-core versions: pin before go-live.
