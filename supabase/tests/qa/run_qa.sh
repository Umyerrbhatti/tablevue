#!/bin/bash
# run_qa.sh — Rami's QA gate. Runs every qa/ suite in its own fresh database and EXITS NON-ZERO ON ANY FAIL
# (run_all.sh exits 0 when cases fail, and does not run mvp_gate or messaging_pdpl at all).
#
# usage (from supabase/):  PGURL=postgres://... ./tests/qa/run_qa.sh [drafts]
#   default : chain only (MIG from run_all.sh)
#   drafts  : chain + DRAFT migrations (Karim's messaging drafts)
# Isolated throwaway PG15/16 only. Never point PGURL at a shared or staging database.
set -u
cd "$(dirname "$0")/../.."
: "${PGURL:?set PGURL to an isolated throwaway cluster}"
eval "$(sed -n '/^MIG=(/,/)/p' run_all.sh)"
DRAFT=(); if [ "${1:-}" = drafts ]; then eval "$(sed -n '/^DRAFT=(/,/)/p' run_all.sh)"; fi
LOG=$(mktemp); trap 'rm -f "$LOG"' EXIT
enc=$(psql "$PGURL/postgres" -Atc "select pg_encoding_to_char(encoding) from pg_database where datname='template1'")
[ "$enc" = UTF8 ] || { echo "template1 encoding is $enc; it must be UTF8"; exit 2; }

fresh() {  # fresh <db>: stub + chain (+ drafts) applied twice (idempotency)
  psql "$PGURL/postgres" -qc "drop database if exists $1" -c "create database $1 encoding 'UTF8' template template1" >/dev/null 2>&1
  psql "$PGURL/$1" -q -v ON_ERROR_STOP=1 -f tests/local_supabase_stub.sql >/dev/null 2>&1 || { echo "SETUP FAIL stub ($1)"; return 1; }
  for run in 1 2; do for m in "${MIG[@]}" "${DRAFT[@]}"; do
    psql "$PGURL/$1" -q -v ON_ERROR_STOP=1 -f "migrations/$m.sql" >/dev/null 2>&1 || { echo "SETUP FAIL migration $m ($1)"; return 1; }
  done; done
}
suite() {  # suite <label> <db> <file...>: run files in order, last one reports
  local label=$1 db=$2; shift 2
  echo "=== $label${DRAFT[*]:+ (+drafts)}"
  fresh "$db" || return
  local n=$#; local i=0
  for f in "$@"; do i=$((i+1))
    if [ $i -lt $n ]; then psql "$PGURL/$db" -q -f "$f" >/dev/null 2>&1
    else psql "$PGURL/$db" -q -At -f "$f" 2>&1 | sed -E 's/^psql:[^ ]+ (NOTICE|ERROR): +/\1 /' | grep -E ' (PASS|FAIL) |^ERROR'; fi
  done
  psql "$PGURL/postgres" -qc "drop database $db" >/dev/null 2>&1
}
{
  suite "qa/0007_partial_arrivals_behaviour" qa_rq_0007 tests/qa/0007_partial_arrivals_behaviour.sql
  suite "qa/mvp_gate_behaviour (fixtures: 0007)" qa_rq_mvp tests/qa/0007_partial_arrivals_behaviour.sql tests/qa/mvp_gate_behaviour.sql
  if [ ${#DRAFT[@]} -gt 0 ]; then suite "qa/messaging_pdpl_behaviour" qa_rq_msg tests/qa/messaging_pdpl_behaviour.sql
  else echo "=== qa/messaging_pdpl_behaviour skipped (needs drafts: ./tests/qa/run_qa.sh drafts)"; fi
} | tee "$LOG"
p=$(grep -c ' PASS ' "$LOG"); f=$(grep -cE ' FAIL |^ERROR|SETUP FAIL' "$LOG")
echo "run_qa: $p PASS / $f FAIL"
[ "$p" -gt 0 ] && [ "$f" -eq 0 ]
