#!/usr/bin/env bash
# Usage: PGURL=postgres://postgres@localhost:5432 ./run_all.sh   (isolated PG15/16 instance only)
set -euo pipefail
cd "$(dirname "$0")"
# Exit code (Rami, 15 Dec): a case printing FAIL makes run_all exit 1, not only psql errors. The
# script re-runs itself with its output captured, then scans the log.
if [ -z "${RUN_ALL_INNER:-}" ]; then
  LOG=$(mktemp "${TMPDIR:-/tmp}/run_all.XXXXXX.log")
  set +e
  RUN_ALL_INNER=1 bash "$0" "$@" 2>&1 | tee "$LOG"
  rc=${PIPESTATUS[0]}
  set -e
  if [ "$rc" -ne 0 ]; then echo "run_all: aborted (exit $rc); log $LOG"; exit "$rc"; fi
  n=$(grep -E '(^|[^A-Za-z_])FAIL([^A-Za-z_]|$)' "$LOG" | grep -vcE '(^|[^0-9])0 FAIL' || true)
  if [ "$n" -gt 0 ]; then echo "run_all: $n FAIL line(s); log $LOG"; exit 1; fi
  echo "run_all: all cases passed; log $LOG"
  exit 0
fi
MIG=(20261124120000_guest_crm_tags_feedback 20261125080000_fine_dining_p1 20261125085000_terms_and_guest_flags
     20261125090000_print_agents 20261126070000_fix_erasure_append_only
     20261126080000_harden_privileges
     20261126120000_guest_links_booking_requests
     20261127090000_guest_link_expire_on_arrival
     20261127100000_pos_push_on_seating
     20261127120000_booking_request_hardening
     20261127130000_partial_arrivals
     20261127140000_review_fixes
     20261127150000_approval_and_checkin_hardening
     20261127160000_audit_redaction
     20261127170000_party_change_completion_guards
     20261127180000_audit_redaction_coverage
     20261127190000_finalized_invoice_lock
     20261127200000_finalized_status_lock
     20261127210000_notes_slip_printing
     20261128090000_notes_slip_viewers
     20261128100000_health_data_retention
     20261128110000_guest_blacklist
     20261128120000_seat_and_undo_seat
     20261129090000_reservation_insert_guard
     20261130110000_notes_slip_records_retention 20261210130000_notes_slip_summary_and_gates)
for suite in 0002_guest_crm_behaviour 0003_0004_behaviour 0005_print_agents_behaviour 0005_1_erasure_behaviour 0005_2_privileges_behaviour 0006_guest_links_booking_behaviour  0006_2_pos_push_behaviour 0007a_booking_request_hardening_behaviour 0007b_partial_arrivals_behaviour 0007c_review_fixes_behaviour 0007d_approval_checkin_behaviour 0007e_audit_redaction_behaviour 0007f_party_change_guards_behaviour 0007g_audit_coverage_behaviour 0007h_invoice_lock_behaviour 0007j_notes_slip_behaviour 0007l_health_retention_behaviour 0007m_guest_blacklist_behaviour 0007n_seating_behaviour 0007r2_notes_slip_summary_behaviour; do
  db="tv_test_${suite%%_*}_$$"
  psql "$PGURL/postgres" -qc "drop database if exists $db" -c "create database $db"
  psql "$PGURL/$db" -q -v ON_ERROR_STOP=1 -f tests/local_supabase_stub.sql
  for run in 1 2; do for m in "${MIG[@]}"; do psql "$PGURL/$db" -q -v ON_ERROR_STOP=1 -f "migrations/$m.sql" >/dev/null; done; done
  echo "=== $suite (chain applied twice)"
  psql "$PGURL/$db" -q -f "tests/$suite.sql" 2>&1 | sed -E 's/^psql:[^ ]+ (NOTICE|ERROR): +/\1 /' | grep -vE '^$|^0000'
  psql "$PGURL/postgres" -qc "drop database $db"
done

# QA suites (Rami): run on their own fresh chains. PE05b updated for the D9 host-print decision (0007j).
apply_chain() {
  psql "$PGURL/postgres" -qc "drop database if exists $1" -c "create database $1"
  psql "$PGURL/$1" -q -v ON_ERROR_STOP=1 -f tests/local_supabase_stub.sql
  for run in 1 2; do for m in "${MIG[@]}"; do psql "$PGURL/$1" -q -v ON_ERROR_STOP=1 -f "migrations/$m.sql" >/dev/null; done; done
}
db="tv_test_qa_$$"; apply_chain "$db"
echo "=== qa/0007_partial_arrivals_behaviour (chain applied twice)"
psql "$PGURL/$db" -q -f tests/qa/0007_partial_arrivals_behaviour.sql 2>&1 | grep -E ' (PASS|FAIL) ' || true
psql "$PGURL/postgres" -qc "drop database $db"
db="tv_test_qc_$$"; apply_chain "$db"
echo "=== qa/0007_concurrency (two real connections)"
PGURL="$PGURL" DB="$db" ./tests/qa/0007_concurrency.sh 2>&1 | grep -E ' (PASS|FAIL) |SEED FAIL' || true
psql "$PGURL/postgres" -qc "drop database $db"
