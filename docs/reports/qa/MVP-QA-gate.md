# MVP QA gate (Rami, red-first)

**Status:** gate defined; baseline run on `main` @ 8cdf8f5. Isolated PG16 only. Nothing applied to staging or production.
**Suite:** `supabase/tests/qa/mvp_gate_behaviour.sql`. It runs after `tests/qa/0007_partial_arrivals_behaviour.sql` has loaded its fixtures.
**How each feature branch is gated:** run_all, the QA suite, this MVP suite and the UI suites on the branch head. A branch passes when it has 0 FAIL and no regression against `main`.

## Baseline on main @ 8cdf8f5: 4 PASS / 6 FAIL

`[DECISION]` marks a proposed acceptance criterion. Umair confirms or rejects each one; until then the case stays red.

| ID | Item | Criterion | main | Evidence |
|---|---|---|---|---|
| AV1 | Availability | `[DECISION]` Staff create respects `covers_cap_per_30`. Exceeding it is refused, or needs a recorded manager override | FAIL | 4 × 4-tops in one slot capped at 10: all 4 accepted (16 covers) |
| AV2 | Availability | `[DECISION]` Staff cannot create a booking in the past | FAIL | A booking 3 days in the past is accepted |
| AV3 | Availability | `[DECISION]` A party can't be assigned to tables with fewer total seats than the party | FAIL | Party of 6 on a 2-seat table is accepted |
| AV4 | Availability | One table can't hold two overlapping bookings | PASS | `reservation_tables_no_overlap` exclusion constraint |
| MV1 | Floor move | A seated party can't move onto a table busy in the same window | PASS | Exclusion constraint |
| MV2 | Floor move | `[DECISION]` A move goes through a server function (a raw `reservation_tables` UPDATE by a host is refused) | FAIL | A host's raw move to a free table is accepted, with no server-side rules or audit |
| MV3 | Floor move | `[DECISION]` A host can't clear a seated party's table session by raw UPDATE | FAIL | Accepted |
| CB1 | Combine | Combining tables below the party size is refused | PASS | `seat_reservation` → `not_enough_seats` |
| SR1 | Search | `[DECISION]` A host never receives a full guest phone number from the server (masked, e.g. last 4 digits) | FAIL | Host reads `+9665…` in full through RLS |
| SR2 | Search | A host can find a visible guest by the last 4 digits | PASS | Must stay green after masking |
| CI | Check-in | Covered by the 0007 QA suite (125 cases) and the concurrency suite (12) | PASS | main: 371/0 run_all |

## Open questions (needed before the feature branches land)

1. **Branches and owners** for each item: floor select/move/combine, search, check-in, availability.
2. **Contracts:** RPC names and signatures for move, combine, search and staff create, so the `qa.*` adapters can call them.
3. **AV1:** may staff overbook past the cover cap? If yes, who may (manager?), and is the override recorded?
4. **AV2:** back-dated entry for a walk-in recorded late: allowed, and how far back?
5. **MV2/MV3:** must moves go through a server function, with table sessions and the POS kept in sync? This needs an RPC plus revoking raw DML on `reservation_tables` and `table_sessions` for staff.
6. **SR1:** masking format (last 4 digits?), which roles may see the full number (manager? owner?), and whether reveal is audited. Server-side masking is the PDPL-minimal option; client-only masking does not count.
7. **Floor select:** what does selecting a table show (party, stage, allergies badge)? It's a UI-only item, gated by Maya's suites plus a selection test.
