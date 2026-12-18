#!/usr/bin/env bash
# Usage: PGURL=postgres://postgres@localhost:5432 ./run_all.sh   (isolated PG15/16 instance only)
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # absolute: the re-run below happens after the cd
cd "$(dirname "$0")"
# Exit code (Rami, 15 Dec): a case printing FAIL makes run_all exit 1, not only psql errors. The
# script re-runs itself with its output captured, then scans the log.
if [ -z "${RUN_ALL_INNER:-}" ]; then
  LOG=$(mktemp "${TMPDIR:-/tmp}/run_all.XXXXXX.log")
  set +e
  RUN_ALL_INNER=1 bash "$SELF" "$@" 2>&1 | tee "$LOG"
  rc=${PIPESTATUS[0]}
  set -e
  if [ "$rc" -ne 0 ]; then echo "run_all: aborted (exit $rc); log $LOG"; exit "$rc"; fi
  n=$(grep -E '(^|[^A-Za-z_])FAIL([^A-Za-z_]|$)' "$LOG" | grep -vcE '(^|[^0-9])0 FAIL' || true)
  if [ "$n" -gt 0 ]; then echo "run_all: $n FAIL line(s); log $LOG"; exit 1; fi
  echo "run_all: all cases passed; log $LOG"
  exit 0
fi
# The health matcher uses normalize(), which needs a UTF8 server (Supabase always is). Fail early and clearly.
enc=$(psql "$PGURL/postgres" -qAtc "show server_encoding")
if [ "$enc" != "UTF8" ]; then
  echo "run_all: the test server encoding is $enc; it must be UTF8." >&2
  echo "  e.g. initdb -E UTF8 --locale=C.UTF-8, or create databases with -T template0 -E UTF8 --lc-collate=C.UTF-8 --lc-ctype=C.UTF-8" >&2
  exit 2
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
     20261207090000_availability_engine
     20261207100000_floor_operations
     20261207110000_search_reservations 20261207120000_reservation_details 20261208090100_create_staff_reservation 20261208091000_move_key_validation 20261208100000_guest_contact_column_privileges 20261208110000_close_raw_reservation_insert 20261208120000_reveal_contact_reason 20261208130000_request_columns_staff_note_terms 20261208140000_guest_lang 20261209090000_request_hash_pepper 20261209110000_allergy_terms_guard 20261210100000_guest_token_expiry 20261210110000_health_note_delete_audit 20261210120000_health_like_tags 20261210140000_religious_diet_terms 20261210150000_allergy_terms_scope 20261216090000_tag_scope_global_only 20261216100000_request_matcher_deglue 20261216110000_request_matcher_precise_glue 20261216120000_seed_milk_egg_terms 20261216130000_covers_outside_service 20261216140000_waitlist_entries 20261216141000_waitlist_privacy 20261216142000_notes_slip_records_retention 20261216143000_notes_slip_summary_and_gates 20261216150000_reconcile_waitlist_slips
     20261217090000_restaurant_roles 20261217091000_repoint_permission_checks 20261217092000_staff_lifecycle)
for suite in 0002_guest_crm_behaviour 0003_0004_behaviour 0005_print_agents_behaviour 0005_1_erasure_behaviour 0005_2_privileges_behaviour 0006_guest_links_booking_behaviour  0006_2_pos_push_behaviour 0007a_booking_request_hardening_behaviour 0007b_partial_arrivals_behaviour 0007c_review_fixes_behaviour 0007d_approval_checkin_behaviour 0007e_audit_redaction_behaviour 0007f_party_change_guards_behaviour 0007g_audit_coverage_behaviour 0007h_invoice_lock_behaviour 0007j_notes_slip_behaviour 0007l_health_retention_behaviour 0007m_guest_blacklist_behaviour 0007n_seating_behaviour 0007s_availability_behaviour 0007t_floor_operations_behaviour 0007u_search_behaviour 0007v_details_behaviour 0007w_staff_create_behaviour 0007y_guest_contact_behaviour 0007ab_request_columns_behaviour 0007ac_guest_lang_behaviour 0007ad_request_hash_behaviour 0007ae_allergy_terms_guard_behaviour 0007af_guest_token_expiry_behaviour 0007ag_health_note_delete_audit_behaviour 0007ah_health_like_tags_behaviour 0007q_waitlist_behaviour 0007q2_waitlist_privacy_behaviour 0007r2_notes_slip_summary_behaviour 0007ao_covers_outside_service_behaviour 0007aq_restaurant_roles_behaviour 0007as_staff_lifecycle_behaviour; do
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

# UNREVIEWED DRAFT suites (messaging): run on the chain plus the draft migrations, each in a fresh database.
# 0007al/0007am are re-applied at the end: production applies by version, so they win over 0009f.
# 0007aq/0007ar likewise: they redefine create_staff_reservation after the 0009 create-reservation wrapper.
DRAFT=(20261129100000_messaging_consent_draft 20261206090000_message_param_health_guard
       20261207090000_message_templates_contract 20261207100000_checkin_lockout_create_reservation
       20261207110000_privacy_conditions_c8122eb 20261208090000_health_matcher_allergy_terms
       20261210090000_one_matcher 20261210160000_matcher_tag_scope
       20261211090000_message_guard_request_is_health 20261212090000_create_reservation_wrapper
       20261216091000_strip_global_only 20261216100000_request_matcher_deglue
       20261216110000_request_matcher_precise_glue 20261216120000_seed_milk_egg_terms
       20261216150000_reconcile_waitlist_slips 20261217090000_restaurant_roles
       20261217091000_repoint_permission_checks 20261217092000_staff_lifecycle)
# 0007b/0007d re-run here as regression: the drafts redefine check_in_by_token (lockout).
for suite in 0008_messaging_consent_draft_behaviour 0008c_message_param_health_guard_behaviour \
             0009a_message_templates_contract_behaviour 0009b_checkin_lockout_create_reservation_behaviour \
             0009c_privacy_conditions_behaviour 0009d_health_matcher_allergy_terms_behaviour 0009e_one_matcher_behaviour 0007ah_health_like_tags_behaviour 0009g_message_guard_request_is_health_behaviour 0007aq_restaurant_roles_behaviour \
             0007b_partial_arrivals_behaviour 0007d_approval_checkin_behaviour; do
  db="tv_test_draft_${suite%%_*}_$$"
  psql "$PGURL/postgres" -qc "drop database if exists $db" -c "create database $db"
  psql "$PGURL/$db" -q -v ON_ERROR_STOP=1 -f tests/local_supabase_stub.sql
  for run in 1 2; do for m in "${MIG[@]}" "${DRAFT[@]}"; do psql "$PGURL/$db" -q -v ON_ERROR_STOP=1 -f "migrations/$m.sql" >/dev/null; done; done
  echo "=== $suite (chain + drafts applied twice)"
  psql "$PGURL/$db" -q -f "tests/$suite.sql" 2>&1 | sed -E 's/^psql:[^ ]+ (NOTICE|ERROR): +/\1 /' | grep -vE '^$|^0000'
  psql "$PGURL/postgres" -qc "drop database $db"
done

# Rami's QA gate (tests/qa/run_qa.sh), chain only: the mvp_gate suite. Its FAIL lines are caught by
# the exit-code wrapper at the top of this script. The drafts mode (messaging_pdpl) expects Karim's
# message-guard fixes (karim/guard-request-is-health, tag-strip-whole-word), which are stacked on
# this branch, not in it: run `tests/qa/run_qa.sh drafts` on Karim's branches.
PGURL="$PGURL" bash tests/qa/run_qa.sh || true
