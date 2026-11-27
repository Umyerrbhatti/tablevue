#!/usr/bin/env bash
# TableVue · QA 0007 concurrency cases (ADR-0007) — two REAL connections per case.
# API: 0007b-0007d @d9901c6 (record_arrival delta; change_party_size without idempotency key).
# Usage: PGURL=postgres://postgres@localhost:5432 DB=<db with stub + full chain applied> ./0007_concurrency.sh
# Isolated PG15/16 only. Loads the fixture block of 0007_partial_arrivals_behaviour.sql, then races.
# Every case prints "<ID> PASS ..." or "<ID> FAIL ...".
set -uo pipefail
cd "$(dirname "$0")"
C="$PGURL/$DB"
q()  { psql "$C" -Atq -c "$1" 2>&1 | head -1; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000%s',false);\n" "$1"; }
ok() { if [ "$3" = "$4" ]; then echo "$1 PASS $2"; else echo "$1 FAIL $2: got $3, expected $4"; fi; }
REST=20000000-0000-0000-0000-00000000000a

# Fixtures: everything before the first test section of the SQL suite (helpers + data)
sed -n '1,/^-- A · Check-in counting/p' 0007_partial_arrivals_behaviour.sql | psql "$C" -q >/dev/null 2>&1

new_res() {  # $1 party size, $2 start offset; prints id
  q "insert into reservations (restaurant_id,guest_id,party_size,starts_at,status) values ('$REST','50000000-0000-0000-0000-000000000001',$1,now()+interval '$2','confirmed') returning id"
}
race() {  # $1 sql for A (held 2 s before commit), $2 sql for B (starts 0.5 s later); outputs to /tmp-free files in $W
  { as a3; printf "begin;\n%s\nselect pg_sleep(2);\ncommit;\n" "$1"; } | psql "$C" -Atq >"$W/a.out" 2>&1 &
  sleep 0.5
  { as a5; printf "begin;\n%s\ncommit;\n" "$2"; } | psql "$C" -Atq >"$W/b.out" 2>&1 &
  wait
}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

# A7: 4 remaining, both hosts confirm 4 at the same moment -> exactly one wins, other over_party, count 6
r=$(new_res 6 '30 minutes')
psql "$C" -Atq -v ON_ERROR_STOP=1 -c "$(as a3)" -c "select public.record_arrival('$r',2,'a7-seed-key')" >/dev/null 2>"$W/seed.err" || { echo "SEED FAIL: $(cat "$W/seed.err")"; }
race "select public.record_arrival('$r',4,'a7-hostA-key');" "select public.record_arrival('$r',4,'a7-hostB-key');"
ok A7  "two hosts confirm the last 4 concurrently: arrived_count" "$(q "select arrived_count from reservations where id='$r'")" "6"
ok A7b "loser gets over_party (not a silent clamp or 500)" "$(cat "$W/a.out" "$W/b.out" | grep -ciE 'over_party')" "1"
ok A7c "arrival log rows = 2 (seed + one winner)" "$(q "select count(*) from reservation_arrivals where reservation_id='$r'")" "2"

# A8: 2/6 arrived, both hosts add 2 concurrently -> both succeed, 6, no lost update
r=$(new_res 6 '35 minutes')
psql "$C" -Atq -v ON_ERROR_STOP=1 -c "$(as a3)" -c "select public.record_arrival('$r',2,'a8-seed-key')" >/dev/null 2>"$W/seed.err" || { echo "SEED FAIL: $(cat "$W/seed.err")"; }
race "select public.record_arrival('$r',2,'a8-hostA-key');" "select public.record_arrival('$r',2,'a8-hostB-key');"
ok A8  "two concurrent +2 on 2/6: arrived_count" "$(q "select arrived_count from reservations where id='$r'")" "6"
ok A8b "no errors on either connection" "$(cat "$W/a.out" "$W/b.out" | grep -ci 'error')" "0"
ok A8c "counter equals ledger sum" "$(q "select (arrived_count = (select sum(delta) from reservation_arrivals where reservation_id='$r'))::text from reservations where id='$r'")" "true"

# A6c: same idempotency key on two connections at once -> one ledger row, no 23505 leaking to the client
r=$(new_res 6 '40 minutes')
race "select public.record_arrival('$r',3,'a6c-same-key');" "select public.record_arrival('$r',3,'a6c-same-key');"
ok A6c "same key raced: one ledger row" "$(q "select count(*) from reservation_arrivals where reservation_id='$r'")" "1"
ok A6d "same key raced: arrived_count 3 (not 6)" "$(q "select arrived_count from reservations where id='$r'")" "3"
ok A6e "no raw unique-violation surfaced to the second client" "$(cat "$W/a.out" "$W/b.out" | grep -ci 'duplicate key')" "0"

# B9: phone sets 5 and desk sets 3 at the same moment (2 days out, no approval needed)
r=$(new_res 4 '2 days')
race "select public.change_party_size('$r',5,'phone','guests_added');" "select public.change_party_size('$r',3,'desk','guests_not_coming');"
final=$(q "select party_size from reservations where id='$r'")
last=$(q "select new_size from party_size_changes where reservation_id='$r' order by created_at desc limit 1")
ok B9  "concurrent size changes: both logged" "$(q "select count(*) from party_size_changes where reservation_id='$r'")" "2"
ok B9b "final party_size equals the last logged new_size (no lost update)" "$final" "$last"
ok B9c "second change's old_size equals first change's new_size (no stale read)" \
  "$(q "select (lead(old_size) over (order by created_at) = new_size)::text from party_size_changes where reservation_id='$r' order by created_at limit 1")" "true"
