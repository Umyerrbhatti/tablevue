# QA run: full SQL suite, 2026-11-27

- **By:** Rami (QA)
- **Branch tested:** `db/0005.2-0006-hardening-guest-links` @ `834391f`
- **Environment:** throwaway local PostgreSQL 16.15. It was created for this run and deleted afterwards. No shared, staging or production database was touched.
- **Runner:** `supabase/run_all.sh`. It exited 0.

## Result

Green, apart from one known item (PE05b) and one suite that the runner does not run (0006_1).

| Suite | Result |
|---|---|
| Migration chain, applied twice per database | No errors, so re-applying the migrations is safe |
| 15 core suites (0002 to 0007h) | No `ERROR` or `FAIL` lines |
| `tests/qa/0007_partial_arrivals_behaviour.sql` | 118 passed, 1 failed |
| `tests/qa/0007_concurrency.sh` | 12 passed, 0 failed, no SEED FAIL |
| `tests/0006_1_expire_on_arrival_behaviour.sql` (not in the runner, run on its own) | Fails, see below |

The core suites print the value they got next to the value they expect, not a pass/fail mark. This run checked them for errors and `FAIL` markers only. It did not compare every value to its expectation.

## Failures

### PE05b: known, waiting on decision D9

`[D9 "kitchen-only"]` A HOST can read a companion's health notes. Expected 0 rows, got 1. This is the open item already noted in `run_all.sh`.

### 0006_1_expire_on_arrival_behaviour: stale, and the runner skips it

This suite is not in the `run_all.sh` suite list. Run on its own against the full migration chain, it stops at `ERROR: Q07 FAIL`. Before that point it returns:

- Q01 first scan: `ready`, expected `arrived`
- Q02 link revoked on arrival: `ACTIVE`, expected `arrived`
- Q04 host re-scan: `ready`, expected `already_arrived`

It looks out of date since the 0007 check-in changes (0007b to 0007d). An owner needs to decide whether to update it to the current check-in behaviour and add it back to `run_all.sh`, or remove it.

## Logs

- `2026-11-27_run_all.log`: output of `run_all.sh`. The repeated per-migration `psql:migrations/...` NOTICE lines are stripped (about 4,300 lines, all "already exists, skipping" and similar). Nothing else is removed.
- `2026-11-27_0006_1_standalone.log`: output of the standalone 0006_1 run.
