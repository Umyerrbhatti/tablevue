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

## Lead decisions (7 Dec), now the acceptance criteria

- **Owners:** Maya builds the iPad UI for floor, search and check-in. Idris builds the server RPCs and data model. Karim owns the check-in call.
- **RPCs:** `create_staff_reservation`, `search_guests`, `combine_tables`, and the move RPC. **Naming conflict:** the lead's messages give both `move_seated_party` and `move_reservation_tables`. The UI stub is called `move_table`. One name is needed.
- **AV1:** no overbooking by default. A manager may override with a reason, and the override is recorded.
- **AV2:** late walk-ins may be back-dated up to 2 hours. Anything earlier is refused.
- **MV2/MV3:** moves go only through the RPC. Raw DML on `reservation_tables` and `table_sessions` is revoked for staff.
- **SR1:** all but the last 4 digits are masked. Only managers and owners see the full number, and every reveal is audited.
- **Floor select** shows only the table label, status, guest first name, party size, time seated, and the allergy marker count.
- **Request field (Tariq):** a flagged request shows only a stub outside the allergy panel and the kitchen slip. An unflagged request never appears in tooltips, search, activity, audit, messages or exports. A flagged request is purged after 30 days.

## Results, 7 Dec (UTF8 cluster)

### Server gate (`mvp_gate_behaviour.sql`)

| Branch | run_all | MVP gate | Red |
|---|---|---|---|
| main 8cdf8f5 | 371/0 | 4/6 | AV1 AV2 AV3 MV2 MV3 SR1 |
| idris-availability-0007s 61b02d5 | 394/0 | 4/6 | same |
| idris-h1-0007p 1db2520 | 381/0 | 4/6 | same |
| idris-notes-slip-0007r a1f5001 | 373/0 | 4/6 | same |
| idris-waitlist-0007q 1bfd6e8 | 391/0 | 4/6 | same |

`get_availability` (0007s) is correct on the read side: an over-cap slot isn't offered, there are no past slots, and no undersized tables. But staff INSERT is still unchecked, so AV1–AV3 stay red until `create_staff_reservation` exists and raw INSERT is closed.

### UI gate: feat/mvp-floor-search-checkin @ 785a794 (maya/ only)

Maya's suites all reproduce at 0 fail: test-mvp 29, PDPL 38, server-flow 44, embed 17, dismiss 6, print 8, servers-tab 0, parity 9/9. My rq-ipad 0/16 and rq-gate 0/9; the stepper holds.

`rq-mvp.js`: **12 PASS / 5 FAIL**

| ID | Rule | Result |
|---|---|---|
| P5a | Floor select shows the first name only | **FAIL**: full name "Leakcheck Surname" in the table popup |
| P5c | Floor select shows the allergy marker count only | **FAIL**: popup shows the request text "✎ Severe sesame allergy, window seat" |
| P2c | Phone search matches trailing digits only | **FAIL**: leading/middle digits ("55987", "9876") and the full number all match, so masked digits can be enumerated |
| P1b | Host never sees a full phone | **FAIL**: details drawer shows `+966 55 987 6543` (`<dd class=mono>`) |
| P6 | Flagged request shows only a stub outside the allergy panel | **FAIL**: details drawer shows the full allergy request text |
| P3, P4 | Move onto a table booked within the stay / an occupied table is refused | PASS (`table_conflict`, `table_occupied`) |
| P2a, P2b | Search by last 4 digits works; 2 digits match nothing | PASS |
| P1a, P8a, P8b | Dashboard search and check-in screen are masked; 2-digit check-in lookup is empty | PASS |
| P5b | Floor select shows no phone | PASS |
| P7a–c | Unflagged request not in search, tooltips or activity log | PASS |

## Results, 8 Dec (UTF8)

### Move rules: workspace/idris-move-0007t @ 5fe4778 (`move_reservation_tables`, 0007t)

run_all 419/0. MVP gate **20 PASS / 3 FAIL**. Still red: AV1 (cover cap), AV2 (past booking) and SR1 (masked phone); none is in this branch's scope.

| ID | Rule | 5fe4778 |
|---|---|---|
| MR1 | Occupied table → `table_occupied` | PASS |
| MR2 | Blocked table → `table_blocked` | PASS |
| MR3 | Two tables not joined → `tables_not_joined` | PASS |
| MR4 | Too few seats → `not_enough_seats` | PASS |
| MR5 | Table booked within the stay → `table_conflict` | PASS |
| MR6 | Party not seated → `not_seated` | PASS |
| MR7 | Unknown reason code → `invalid_reason_code` | PASS |
| MR8a–c | Refusals change nothing; a valid move to joined tables opens new sessions, closes the old one, marks it dirty and writes 3 events | PASS |
| MR9a–b | Replay with the same key returns `replay` with no extra events; same key with different tables → `idempotency_conflict` | PASS |
| MR10 | Another restaurant's table → refused | PASS |
| AV3, MV2, MV3 | Raw DML on `reservation_tables` / `table_sessions` revoked for staff | now PASS |

Mutation check: re-granting raw DML to staff turns AV3, MV2 and MV3 red again.

Low findings for Idris:
- The idempotency key (8–100 characters) is checked only by the table constraint at the end of the RPC, so a short key gives a raw constraint error instead of a clear refusal. The work rolls back, so the move stays atomic.
- `v_old = p_table_ids` compares arrays in order. Moving to the same tables listed in a different order is not caught as "already at these tables".

On main 8cdf8f5, as expected: 5/18 (every MR case is red: move RPC missing).

### Messaging: karim/mvp-messaging-checkin-create (`supabase/tests/qa/messaging_pdpl_behaviour.sql`)

| Head | run_all | Messaging suite |
|---|---|---|
| c8122eb | 536/0 | **53/0** |
| 46e27a5 (branch moved on) | 536/0 | **53/0** |
| d891238 (old draft, control) | 460/0 | 46/7 (MS60, MS71–76) |

### Search, details and purge: workspace/idris-details-0007v @ 1a92eef (contains 0007s/t/u)

run_all 466/0. MVP gate **33 PASS / 3 FAIL**. Red: AV1 and AV2 (`create_staff_reservation` is built but not pushed, waiting on Umair) and SR1.

| ID | Rule | 1a92eef |
|---|---|---|
| SR3 | `search_reservations` finds by the last 4 digits; every returned phone is masked | PASS |
| SR4 | Leading/middle digits don't match (no enumeration) | PASS |
| SR5 | A 2-digit phone query matches nothing | PASS |
| SR6 | Request text is not searchable | PASS |
| SR7a–c | Host reveal refused (`not_found`, no number); manager reveal returns the full number; every reveal and refusal audited without the number | PASS |
| DT1–DT3 | Details: no full phone for a host; flagged request text never returned; unflagged request shown | PASS |
| PG1–PG3 | Purge: flagged request >30 days after the booking → stub; <30 days → kept; unflagged → kept | PASS |
| **SR1** | Host never receives a full phone from the server | **FAIL**: hosts can still `select phone_e164 from guests` directly (RLS SELECT on the column). The RPCs are masked; the table is not. Closing it needs a column-level revoke (or a masked view) for staff below manager, then a check of every reader of `guests.phone_e164`. |

On main, PG2 and PG3 pass without any purge, so they guard against over-purging only; PG1 is the real check.

Retracted from 8 Dec: the "order-sensitive tables" Low against `move_reservation_tables`. `p_table_ids` is sorted and de-duplicated first, as Idris said.

## Results, 8 Dec (later)

### UI: feat/mvp-floor-search-checkin @ d6a4731 (supersedes 916c97f)

Maya's suites: test-mvp 39, PDPL 52, server-flow 44, embed 17, dismiss 6, print 8, servers-tab 0, booking 23, parity 9/9, all 0 fail. qa/ui: rq-mvp **19/19** (P5a, P5c, P1b, P6, P2c fixed), rq-ipad 16/16, rq-gate 9/9, rq-booking 11/11. Stepper: no skipped server flow.

- New P1c/P1d (role gate, lead option B): a host has no Show and no full number; a manager's Show reveals once, logged without the number. P1c fails on 916c97f, where a host could press Show, so the check catches it.
- **Low, release artifact:** `ipad-host.body.html` has not been updated since 340a93c. It lacks the 5c0402b check-in contract, the 916c97f search/move fixes and the d6a4731 role gate. `ipad-host-full.html` and the live patch (`ipad-host-vs-live-1795674870.body.patch`) do carry them. The README and PUSH notes still quote the body file and its sha as the build. Regenerate the body or remove it, so that no reviewer or deploy picks up the stale file.
- **Medium, contract mismatch:** `MOVE_REASONS={move:'host_move', combine:'combine_tables', undo:'host_undo_move'}`. Idris's `move_reservation_tables` accepts only guest_request, table_issue, combine_party, staff_error and service_flow; anything else → `invalid_reason_code` (MR7). Every live move, combine and undo would be refused once the flag is on. Align the codes, or have Idris extend the list.

### Messaging: karim/mvp-messaging-checkin-create @ 0073161 (C-a..C-e)

run_all 550/0. Messaging suite **54/0** with the new MS78 (queued time = booking start in the restaurant time zone, caller's value ignored; 21:19 Riyadh vs a caller-supplied "20:00"). MS78 is red on 46e27a5 (it stored "20:00"), so the case catches the regression.

### UI: feat/mvp-floor-search-checkin @ 431ab26 (gap 1, colour never the only signal)

Maya's suites: test-mvp 40, PDPL 52, server-flow 44, embed 17, dismiss 6, print 8, servers-tab 0, booking 23, parity 9/9, all 0 fail. qa/ui: rq-mvp 19/19, rq-ipad 16/16, rq-gate 9/9, rq-booking 11/11; the stepper holds.

- **New `rq-colour.js`: 8/8 PASS.** Every table shows a glyph and a status word; every aria-label names the status; the legend keys all six glyphs; each status has exactly one glyph, so they stay distinguishable in greyscale. d6a4731 fails 4 of the 8 cases, so the probe tells the two heads apart.
- **Move-reason mapping: NOT on this head.** `MOVE_REASONS` still sends `host_move` / `combine_tables` / `host_undo_move`, which are outside the server list (MR7 → `invalid_reason_code`). Still open.
- **Stale `ipad-host.body.html`: still present** (sha 82939f572e73, unchanged). Still open.
- Pre-existing, not new: rq-fp F2 and rq-freetext F2 (old-design checks); both fail identically on d6a4731.

## Results, 9–10 Dec (UTF8; run_all also run with the server clock +8h, see T-1)

### Idris stack (each commit builds on the one before)

| Commit | Branch | run_all | MVP gate | Red |
|---|---|---|---|---|
| ffceb27 | idris-staff-create-0007w (0007w + 0007x) | 493/0 | 46/4 | AV1 AV2 CS14 (raw INSERT still open) · SR1 |
| 2149350 | idris-sr1-guest-contact-0007y | 505/0 | 47/3 | AV1 AV2 CS14 |
| 28ab4bd | idris-raw-insert-0007z | 506/0 | 50/0 | – |
| 701b530 | idris-reveal-reason-0007aa | 508/0 | 52/6 | DP1-3, DA1-3 (not yet built) |
| **7d7624d** | idris-p2-request-columns-0007ab (tip) | **519/0** | **58/0** | – |

New cases:
- **CS1–CS14** (`create_staff_reservation`): host within cap → created; over cap → `over_cover_cap`. A manager needs a valid reason: missing → refused; invalid → `invalid_reason_code`; valid → created and recorded (kind/reason/manager/covers 8/10). 1 h back-dated → created; 3 h → `backdate_limit`, which an override does not lift. A short key → `invalid_idempotency_key` with nothing created (0007x). Replay with the same key, or same key with a different payload → `idempotency_conflict`. Too few seats → refused, nothing created. Raw host INSERT is closed (0007z).
- **DP1–DP5** (P-2): a host can't read or filter on `guest_request` / `guest_request_original`; other columns stay readable; column UPDATE is kept.
- **DA1–DA3** (D-a/D-b): an allergy-like staff note is flagged in details with no text; `get_allergy_terms` returns the patterns to a host and refuses another org's restaurant.
- SR1 passes from 0007y: a host's direct read of `guests.phone_e164` → permission denied. SR2 uses `phone_last4`.
- Harness changes (to keep the gate valid, not to make it pass): fixtures that used a raw host INSERT (MR, CB1) now insert as the owner, because 0007z closes raw INSERT by design.

**T-1 (Medium, test reliability, Idris): run_all is time-of-day dependent.** `tests/0007b_partial_arrivals_behaviour.sql` (line ~24) creates a booking at `now() + 3 hours` and seats it today. Between about 01:00 and 04:00 Asia/Riyadh (22:00–01:00 UTC) that start falls on the next business day (cutoff 04:00), so `seat_reservation` correctly raises "booking is not for today" and run_all aborts at the 0007b suite (exit 3, about 72 PASS). With the server clock moved +8 h, every commit passes. The product behaviour is right; the fixture is not. A nightly CI would fail. Fix: pin fixture times inside the current business day, or freeze the clock.

### Messaging: karim/mvp-messaging-checkin-create @ c71f17f (0009d)

run_all **567/0**. 0009d U01–U17 pass, including U12 fixed-corpus parity and U05 coconut. Messaging suite **54/0**.

- The UTF8 guard works: on a SQL_ASCII server, run_all stops at once with "the test server encoding is SQL_ASCII; it must be UTF8" and a fix hint.
- **Low:** the guard checks `show server_encoding` on the `postgres` maintenance database, not on the databases it creates. On a cluster whose template1 is UTF8 but whose `postgres` database is not, it refuses a setup that would have worked. Check `template1` or the created test database instead.

### UI: feat/mvp-floor-search-checkin @ 4594365

Maya's suites: test-mvp 41, PDPL 55, server-flow 44, embed 17, dismiss 6, print 8, booking 23, parity 9/9, all 0 fail. qa/ui: rq-mvp 19/19, rq-ipad 16/16, rq-gate 9/9, rq-colour 8/8, rq-booking 11/11; the stepper holds.

- **Move reasons fixed:** `MOVE_REASONS={move:'service_flow', combine:'combine_party', undo:'staff_error'}`, all within the server list.
- **Body file fixed:** `ipad-host.body.html` is regenerated (= `tail -n +2` of the full page, verified byte for byte; sha 1e41d1ef6e61). It carries the role gate and the move codes, and the README cites the new sha.

### UI: feat/mvp-floor-search-checkin @ 9342787 (Layla prototype gaps 2–5)

Maya's suites: test-mvp 45, PDPL 55, server-flow 44, embed 17, dismiss 6, print 8, servers-tab 0, booking 23, parity 9/9, all 0 fail. qa/ui: rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, rq-booking 11, all 0 fail; the stepper holds. The body file still equals the full page minus its first line, and the move codes are still on the server list.

New `rq-gaps.js`: **13 PASS / 1 FAIL**

| Gap | Checks | Result |
|---|---|---|
| 2 Complete and free (two taps) | One tap only arms; reopening the popup disarms; an arm never completes another table | PASS |
| 3 Dashboard chips | Every chip has a text label; the active chip has aria-pressed="true" | PASS |
| 4 Deposit and tags on rows | No request text (flagged or unflagged); ordinary tags shown; no full phone | PASS |
| 4 | **G4c: no health text through custom tags** | **FAIL** (Medium): staff-created tags "Peanut allergy" and "Gluten-free" show on result rows. Only the tag literally named "Allergy" is hidden (`resChips`). Tags are free text (`tagAdder`), so health text reaches every surface that shows tags. Tariq to rule: either refuse allergy-like tag names (server check against `get_allergy_terms`, plus the client) or hide matching tags outside the allergy panel. |
| 5 Live seat hint | While short it names tables, seats, party and shortfall; at exactly enough there is no "add N more" and confirm is available; the hint is `role=status`, `aria-live=polite` | PASS |

### UI: feat/mvp-floor-search-checkin @ 95525cf (G4c: health-like tags)

Maya's suites: test-mvp 46, PDPL 55, server-flow 44, embed 17, dismiss 6, print 8, servers-tab 0, booking 23, portal PDPL 25, core 110, v4 54, check-in limit 9, v3 regression, parity 9/9, all 0 fail. qa/ui: rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, rq-gaps **14/14** (G4c now passes), rq-booking 11, all 0 fail; the stepper holds. The body file is still the full page minus line 1.

New `rq-tags.js`. It is red-first: 12 of 16 fail on 9342787.

| Check | iPad | Portal |
|---|---|---|
| K1–K7: the adder refuses "Peanut allergy", "Gluten-free", "nut free", "Shellfish", an Arabic tag, a homoglyph ("Pеanut", Cyrillic е) and "Lactose intolerant" | PASS | PASS |
| K8–K9: control "Window seat" accepted; system "Allergy" unchanged | PASS | PASS |
| K10: the refusal is announced (role=alert / aria-live) | PASS | **FAIL (Low, a11y)**: the portal `tagAdder` error div has no `role="alert"` (the iPad has one) |
| E1: an existing health tag never appears in the DOM, including attributes, on any view or in the drawer | PASS (7 views + drawer) | PASS (6 screens) |
| E2: it is replaced by "! Health tag · see allergy panel" | PASS | PASS |
| E3: search for its text does not match | PASS | PASS |
| E4: the tag filter never offers it | PASS | PASS |

**Server half of the ruling: missing (Medium, Idris).** The ruling says to refuse at creation on the server, mirrored in the client. Today nothing on the server refuses. `public.tags` accepts any name a host inserts (policy `tags_insert`, trigger `tags_protect`). The code comment in Maya's `tagAdder` cites `check_health_text`, but no such function exists on any branch. New gate cases TG1–TG4 on Idris's tip 7d7624d:

- TG1 "Peanut allergy": **FAIL**
- TG2 "Gluten-free": **FAIL**
- TG3 the Arabic tag "حساسية مكسرات": **FAIL**
- TG4 control: PASS

Gate total **59/3**. The fix direction: in `tags_protect` (or a CHECK that calls the matcher), refuse names matching `allergy_terms` / `get_allergy_terms`, with the same normalisation as the client (NFKC, Arabic folding, homoglyphs). Existing rows need a one-off audit query: flag them, don't delete them.

### N3 supersedes Q12 (lead confirmed, 10 Dec): QR link ends at the business-day cutoff

`tests/qa/0007_partial_arrivals_behaviour.sql`:

- **PD01** is flipped. A late scan after the cutoff now expects `not_found`.
- **PD01a**: the refused scan records nothing.
- **PD01b**: the desk's `record_arrival` still records the late guests.
- **PD01c–e**: when the party grows, re-issue gives a new token, the old token is refused and the new one checks in.
- The r07 fixture is now 03:00 Riyadh just before the current business day's cutoff. It was `now()-20h`, which fell in the same business day between 00:00 and 04:00. A 30h version was rejected because the old link had already expired by then, so the test would have passed for the wrong reason.

On 7d7624d (old Q12 code), red-first as intended:

- PD01 and PD01a: FAIL (the scan marks the guests arrived).
- PD01b: FAIL as a knock-on (`over_party`, because the scan already filled the party).
- PD01c–e: PASS (link replacement already exists; these are regression guards).
- Every other case: PASS (186).

Expected all green on Idris's feat/qr-token-expiry once it's pushed.

### UI: feat/mvp-floor-search-checkin @ f7e0255

- **rq-tags:** iPad 16/16, portal **16/16**. K10 now passes: the portal refusal has `role="alert"`.
- **Code comments** now say "server check pending (Idris)".
- **Still green:** rq-gaps 14, rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, test-mvp 46, PDPL 55, server-flow 44, portal PDPL 25, v4 54, parity 9/9. The body file still equals the full page minus line 1.
- **Client G4c: PASS.**
- **Lead ruling, 10 Dec:** the server check is required for MVP. TG1–TG3 must pass on Idris's next head (`tags_protect`).

**TG6 / TG6b added** (tag renames):

- **TG6:** an elevated session (superuser, or service_role per Idris) renames "Window seat QA" to "Shellfish allergy". The rename must be refused.
- **TG6b:** a host rename changes 0 rows, because hosts have no UPDATE on tags under RLS.

On 7d7624d: TG1–TG3 and TG6 FAIL, red-first as intended; TG6b PASS. Gate **60/4**. Idris reports TG1–TG4 pass on his local 7787252 (not yet on origin).

**Halal ruling (lead, 10 Dec):** keep refusing "Halal only" as a tag, because religion is a PDPL special category. The refusal must point staff to the allergy & dietary panel.

- **TG5 (server):** a host inserting "Halal only" is refused, and the error text mentions both "allerg" and "dietary". New helper `qa.host_err` captures the full message, detail and hint.
- **K11 (rq-tags, client):** the adder refuses "Halal only", and its message mentions both.
- **Today:** TG5 FAILS on 7d7624d (gate 60/5). K11 FAILS on Maya's f7e0255 on both the iPad and the portal (16/17), because the client accepts "Halal only". The client and server matchers are not the same list: the server's union matcher refuses it, the client's `healthMatch` doesn't. Maya needs a shared term source, and the message wording must name the allergy & dietary panel.

**Release ruling (lead, 10 Dec):** option (b), as a safety net under (a). Idris seeds halal and religious-diet terms into `allergy_terms` on the chain. TG5 must pass in **both** configurations: the chain alone, and chain + drafts (`gate.sh <tree> drafts`). Both will be reported on Idris's next head on origin.

### UI: feat/mvp-floor-search-checkin @ 1c4a71b (K11 halal)

- **rq-tags:** iPad **17/17**, portal **17/17**.
- **Still green:** rq-gaps 14, rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, test-mvp 46, PDPL 55, server-flow 44, embed 17, dismiss 6, print 8, booking 23, rq-booking 11, portal PDPL 25, v4 54, core 110, parity 9/9. The stepper holds and the body file is intact.
- **Client G4c: PASS.**

Open items:

- **Matcher source.** The client still uses local lists (`TAG_SPECIAL_WORDS` for halal/kosher, plus a hand-synced copy of the server terms), with `ALLERGY_TERMS_LIVE=false` waiting on `get_allergy_terms`. The lead confirmed (B3) that the client must call `check_health_text(restaurant, text)` instead, so this is still hand-synced and can drift until that switch.
- **Halal seeding risk (Idris).** The lead's ruling seeds halal into `allergy_terms` on the chain. If request flagging also uses `allergy_terms` and the union matcher, a request such as "All our food is halal?" or "halal only please" would be flagged as health. A flagged request blocks seating (F-2). Maya kept halal out of the request matcher for exactly that reason (rq-ipad M). The server needs the same split: refuse halal in tags, but don't flag it in requests. A test (TG7) will be written for this once the seed lands.

### UI: feat/mvp-floor-search-checkin @ f3e231c (B3: tag adder on check_health_text)

- **rq-tags:** iPad **21/21**, portal **21/21**.
  - New K11b/K11c: kosher and حلال are refused.
  - New K12: fail-closed. If the server check errors, the tag is refused and staff see "Could not check this tag…".
  - New K12 is also mandatory now: without a HealthAPI the check fails (1c4a71b would fail it).
  - New K13: when the server answers "health", that verdict wins.
- **All other suites green;** the stepper holds; parity 9/9.
- **Note:** the local mirror (`TAG_SPECIAL_WORDS`, `tagIsHealth`) is still present as the stub while `HEALTH_RPC_LIVE=false`. The live switch is pending Idris's push.

**Server:** TG5b "Kosher only" and TG5c "حلال فقط" were added. Both must pass on the chain alone and on chain + drafts.

**Open with the lead:** whether halal requests are flagged. Messages conflicted (06:38 vs 06:40). The 06:40 message (tag scope only; TG7 "not flagged") is taken as final until confirmed. Also open: whether "flag never blocks seating" is a general change to F-2.

### UI: feat/mvp-floor-search-checkin @ b6018c5 (revert of 684527b; tag scope only)

**Lead ruling, final (06:40, confirmed 06:41):** halal, kosher and zabiha are tag scope only. They never flag requests or messages. F-2 is unchanged: real allergy text in a request still forces a seating choice.

- **rq-tags:** iPad **25/25**, portal **25/25**. New checks:
  - K11d: "Zabiha only" refused.
  - K14: the adder calls `check_health_text` with `p_context='tag'`.
  - K15 (client TG7): "Halal only please", "Kosher meal if possible", "zabiha meat only" and "حلال فقط من فضلك" are NOT health-flagged.
  - K16 (F-2 control): "severe peanut allergy" is still flagged.
- **Still green:** rq-gaps 14, rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, test-mvp 47, PDPL 55, server-flow 44, embed 17, dismiss 6, print 8, booking 23, rq-booking 11, portal PDPL 25, v4 54, core 110, parity 9/9. The stepper holds and the body file is intact.

**Server, as reported by Idris (local 32f4eb8, not on origin):**

- `allergy_terms.scope='tag'`, and 197/0 on gate a6bcac9 in both configurations.
- Tag-scope words are stripped before Karim's built-in matcher.
- **Open:** Karim's message guard still refuses "halal" in message params, which contradicts "tag scope only". It is with the lead.
- Server TG7 will be added and verified once the branch is on origin.

**Server TG7 added** (`app.request_is_health`):

- **TG7:** "halal only please" is not flagged.
- **TG7b:** حلال, kosher and zabiha requests are not flagged.
- **TG7c (F-2 control):** "halal, nut allergy" is still flagged.

**Results on 7d7624d.** Both the chain alone and chain + drafts give **63/7**:

- TG7, TG7b and TG7c PASS. They are regression guards against the tag-scope seed leaking into requests.
- TG1–TG3, TG5, TG5b, TG5c and TG6 FAIL, as expected, because there is no server tag check on origin yet.

### Messaging: MS79 (tag scope only, lead 10 Dec)

New cases in `messaging_pdpl_behaviour.sql`:

- **MS79a–d:** "Halal only please", "حلال", "Kosher" and "Zabiha" each send intact in a message param.
- **MS79e (control):** "halal, nut allergy" is still kept out.

On Karim's c71f17f (chain + drafts): **58/1**.

- **MS79a FAILS.** The message is `blocked:<dropped>`, because Karim's guard still refuses Latin "halal". This contradicts the ruling.
- MS79b–e PASS.
- The fix (Karim): call `app.request_is_health` from the message guard, or drop "halal" from its regex.

### UI: feat/mvp-floor-search-checkin @ 4a8a128 (15 Dec; request warning via check_health_text 'request')

All green: rq-tags 25/25 on the iPad and the portal, rq-gaps 14, rq-mvp 19, rq-ipad 16, rq-gate 9, rq-colour 8, test-mvp 47, PDPL 56, server-flow 44, embed 17, dismiss 6, print 8, booking 23, rq-booking 11, portal PDPL 25, v4 54, core 110, parity 9/9. The stepper holds and the body file is intact.

The request warning is advisory. If the 'request' call fails, it falls back to `ALLERGY_RE` (fail-open, accepted). Tags stay fail-closed (K12).

**Residual (Low):** when the server answers `false` for a request, the client warning trusts the server. F-2 therefore depends on the server matcher. It is covered server-side by TG7c, which keeps the "halal, nut allergy" control flagged.

**Origin status, 15 Dec:** Idris's feat/qr-token-expiry, fix/l1-health-note-delete-audit and the G4c server check are **still not on origin** (local since 10 Dec). Karim has no new head since c71f17f, and MS79a is still red. Server G4c stays at 63/7 on 7d7624d.

### Messaging: Karim karim/halal-tag-scope @ 0ed880c (15 Dec), interim fix

- **Messaging suite: 61/0** (chain + drafts).
  - MS79a–d PASS: "Halal only please", "حلال", "Kosher" and "Zabiha" send intact.
  - New MS79g: "Jain meal" sends intact.
  - Controls still kept out: MS79e "halal, nut allergy" and new MS79f "halalpeanut".
- **run_all: 575/0**, including U18–U24.
- **Pre-merge:** Tariq's privacy re-check is still pending. Once 32f4eb8 lands, Karim switches to `app.request_is_health`, and the branch is re-gated then.

### Clock safety: tests/qa/0007_partial_arrivals_behaviour.sql (my file)

Karim reported PA12 (daily_covers) failing late at night. I verified it with faketime against 7d7624d:

- The old file fails PA12 at **01:30 UTC (04:30 Riyadh)**. Its "today" fixtures were `now()±1–3h` and crossed the 04:00 cutoff; the file header even warned "avoid 04:00–06:00 Riyadh".
- At **23:00 UTC**, run_all aborts earlier on **T-1** (`booking is not for today`, Idris's `tests/0007b` line 24), which masks everything after it. That is T-1, not PA12.

**Fix:** a new `qa.td(offset)` clamps the "today" fixtures into the current business day. 15 rows were converted.

**Verified at 21:30, 22:30, 23:30, 00:30, 01:00, 01:30, 02:30, 03:30 and 11:30 UTC:** identical 190/10 every time. The 10 failures are the expected PD01 trio and the TG tag checks on 7d7624d, because that commit has no N3 and no server tag check. PA12 passes at every hour.

T-1 (Idris's fixture) is still open.

## Idris's stack on origin (15 Dec, 22:20 UTC)

Every branch was run at three cluster clocks: **01:22 Riyadh** (real clock, inside the old failure window), **04:30 Riyadh** and **14:30 Riyadh** (both via faketime). The current qa/ files were overlaid on every branch except T-1, which was run as pushed (main's own copy).

| Branch | 01:22 | 04:30 | 14:30 |
|---|---|---|---|
| T-1 `workspace/idris-t1-test-clock` 1d3b92f (main + fix), run_all | 371/0 | 370/1 (PA12) | 371/0 |
| QR N3 `…qr-token-expiry-0007af` 1e4f17b, run_all | 769/0 | 769/0 | 769/0 |
| L-1 `…l1-health-note-audit-0007ag` 0fd26d8, run_all | 775/0 | 775/0 | 775/0 |
| G4c `…g4c-health-tags` 32f4eb8, run_all | 821/0 | 821/0 | 821/0 |
| G4c, MVP gate on the chain alone | 70/0 | 70/0 | 70/0 |
| G4c, MVP gate on chain + drafts | 70/0 | 70/0 | 70/0 |

- **T-1: verified fixed.** Unmodified main 8cdf8f5 at 02:00 Riyadh aborts with exit 3, "booking is not for today". With 1d3b92f it passes.
  - The approach runs the four affected suites in an `Etc/GMT±n` zone where it is about midday.
  - Trade-off (Low): those suites no longer exercise Asia/Riyadh itself. The qa/ suites still do.
- **The 04:30 PA12 failure on the T-1 tree** comes from main's copy of `tests/qa/0007_partial_arrivals_behaviour.sql`, which still has the old `now()±h` fixtures. It is fixed on qa/mvp-gate fd0ac8b (`qa.td`). With the current file overlaid, every branch is green at every clock time.
- **QR N3 is verified at all three clock times:** PD01 refused, PD01a nothing recorded, PD01b desk path works, PD01c–e link replaced. G4c is verified too: TG1–TG7, TG5b/c, TG6/6b, and MS79 inside run_all, on both configurations.
- **NEW (Medium, harness): `run_all.sh` exits 0 even when cases FAIL.**
  - Above, the T-1 tree printed `PA12 FAIL` and still exited 0.
  - The only non-zero exits come from psql errors (exit 3) and the UTF8 guard (exit 2).
  - Any CI or merge gate that trusts the exit code would pass a red build.
  - The fix: tee the output and finish with `grep -q ' FAIL ' && exit 1`.

## 15 Dec, 23:30 UTC: new branches, a new runner and two corrections

### Corrections to my earlier entries

1. **PA12 was not fully clock-safe at fd0ac8b.** My 9-point check missed **22:45–23:00 UTC**. In that window, `qa.td('-2 hours')` lands at 23:45–24:00 Riyadh, outside the fixture's "All day" service period (00:00–23:45). The booking got no `service_period_id` and dropped out of `daily_covers`.
   - Fixed by setting `last_seating` to 23:59.
   - **Verified by a 24-hour sweep every 15 minutes (96 runs): 200/0 every time.**
2. **MS79 was never inside run_all.** `run_all.sh` runs only `qa/0007_partial_arrivals_behaviour.sql`. It does not run `mvp_gate_behaviour.sql` or `messaging_pdpl_behaviour.sql`. My earlier line "MS79 inside run_all" for 32f4eb8 was wrong; the messaging results below come from the new runner.

### New: `supabase/tests/qa/run_qa.sh [drafts]`

- Runs all three qa/ suites, each in a fresh UTF8 database with the chain (and drafts) applied twice.
- **Exits non-zero on any FAIL, ERROR or setup failure.**
- Verified both ways: exit 1 on 7d7624d (190/10) and exit 0 on green trees.

### Results, real clock 23:20 UTC (02:20 Riyadh)

| Tree | run_qa chain | run_qa + drafts |
|---|---|---|
| Idris G4c 32f4eb8 | 200/0 | 256/7: MS79a–d red (Karim's message fix is not in this tree; expected) |
| Karim 5b19996 (guard → `request_is_health`) | **201/1** (TG7d) | **261/4**: TG7d, TG7e, MS79f, MS40 |
| Karim 584751a (create_reservation wrapper) | **201/1** | **261/4**: same failures as 5b19996 |
| Idris waitlist 259bd2e, run_all as pushed | 405/1 | (PA12 comes from its stale qa file copy) |
| Idris slips 2417839, run_all as pushed | 383/1 | (same) |

### NEW: glued tag-scope words escape the health matcher (Medium, PDPL; Idris and Karim)

- After 0009g, the message guard uses `app.request_is_health`.
- `request_is_health` lets "halalpeanut", "kosherpeanut", "halalnuts" and "halal_peanut" through on the chain alone. On chain + drafts it also lets through the Arabic glued "حلالفول سوداني".
- **MS79f:** "halalpeanut" now **LEAKS** into a queued message, and **MS40** (no queued row carries health text) breaks.
- Karim's 0ed880c kept this out (U23, "no glue-word bypass"), so this is a **regression** in the merge unit.
- `app.tag_name_is_health` refuses all of these, and the chain and drafts configurations disagree (Arabic glued, `halal_peanut`).
- New tests:
  - **TG7d** (glued English/underscore forms flagged): fails on the chain alone and on chain + drafts.
  - **TG7e** (Arabic glued form flagged): passes on the chain alone, fails on chain + drafts.
- **Fix direction:** make `request_is_health` strip tag-scope words the same way `tag_scope_hit` and 0ed880c do (whole word only), then match the health terms on the de-glued remainder as well.

### Low (product, Idris)

`refresh_daily_covers` ignores reservations with `service_period_id IS NULL`. A booking outside every service period, for example a service_role import, which per 0009h inserts directly, silently vanishes from the covers report. Either assign the nearest period or count those bookings in a "no period" row.

### Idris G4c @ 514f910 (run_all exit-code fix + 307e1df global-only tag-scope), 15 Dec 23:05 UTC

| Run | Result |
|---|---|
| run_all as pushed, real clock (02:05 Riyadh) | 829/0, exit 0 |
| run_all as pushed, faketime 01:52 Riyadh | **828/2, exit 1**: PA12 (0078d55 fixture gap) and the summary line. **The exit-code fix is verified: it exits 1 on a real FAIL.** |
| run_all with qa/ c4f5c11, 01:52 Riyadh and real clock | 829/0, exit 0 at both |
| run_qa chain alone | **201/1, exit 1**: TG7d (glue regression) |
| run_qa chain + drafts | **257/9, exit 1**: TG7d, TG7e (glue regression); MS79a–d, g, h (Karim's guard fix is not in this tree; expected) |

- Idris's diagnosis of PA12 matches mine (service period ends at 23:45). The fix is already on qa/mvp-gate (c4f5c11, 24-hour sweep). **514f910 needs qa/ from c4f5c11**, not 0078d55.
- **Still blocking:** the glue regression in `app.request_is_health` (TG7d, TG7e).

### Karim karim/tag-strip-whole-word @ 7cd7003 (0009g.1: whole-word tag stripping), 15 Dec 23:20 UTC

- **run_qa chain + drafts: 265/0, exit 0.** TG7e, MS79f and MS40 are fixed (the glue leak is closed); MS79a–i pass.
- **run_qa chain alone: 201/1, exit 1.** TG7d fails because the chain-only `request_is_health` (Idris's 0007aj, `\m`-anchored, no de-glue) misses "halalpeanut" and the other glued forms. This is not Karim's code.
- **run_all: 843/0, exit 0.**
- **False-positive probe on drafts.** None of these are flagged: "halal-only please", "Halal!", "halal/kosher", "halal meat only", وحلال, "الحلال فقط", "halals", "Halal food please", "zabihah". "halalfood" **is** flagged (glued, fails closed; accepted trade-off, Low).
- **Verdict:** PASS with drafts. The chain-only glue gap is **conditional**: it blocks only if the release ships without Karim's drafts (Umair's decision). Owner: Idris (de-glue in 0007aj), or accept the narrower chain-only rule.

### Karim karim/create-reservation-wrapper @ a3a6bfb (0009h wrapper + 7cd7003), 15 Dec 23:30 UTC

- **run_all: 851/0, exit 0.**
- **run_qa with drafts: 272/0, exit 0.** This includes the new **CR1–CR7**: independent checks of the 0009h contract, which run only where `create_reservation` has `p_override_reason` and are skipped on older trees.

| Check | Rule | Result |
|---|---|---|
| CR1 | W2: `p_status` 'booked' → 22023 | PASS |
| CR2 | W1: back-dated by 3 h → `backdate_limit` | PASS |
| CR3 | W5: "halal only please" creates the booking, not request_flagged | PASS |
| CR4 | W3: same key and inputs → `replay` with the same id | PASS |
| CR5 | W3: same key, different guest → **TV409** `idempotency_conflict` | PASS |
| CR6 | W5: "Severe peanut allergy" is request_flagged | PASS |
| CR7 | W1: a host booking party 40 → `over_cover_cap` (manager override needed) | PASS |

- **run_qa on the chain alone: 201/1.** TG7d, Idris's chain-only glue gap; his local fix 0007al is not pushed yet.
- **Not yet covered (gap):** the manager override path (reason code), and W6 service_role imports, which have no cap and are tied to the daily_covers null-period question. Add these when a manager fixture exists.
- **Verdict:** PASS with drafts. Tariq's privacy re-check is still pending, and the merge is Umair's call.

**CR8–CR11 added** (using the manager fixture a6 from the 0007 fixtures; cases suggested by Karim):

- **CR8:** manager + `vip_guest` books over the cap; `override=over_cover_cap` and the `reservation_overrides` row exists.
- **CR9:** manager over the cap without a reason → 22023.
- **CR10:** service_role passing `p_table_ids` → 22023, "staff-only".
- **CR11:** service_role import past the cap → confirmed (W6).

On a3a6bfb: **run_qa with drafts 276/0.**

**PD01, PD01a and PD01b now SKIP** on trees without N3 (`to_regprocedure('app.business_day_end(uuid,timestamptz)')`), so one qa/ file fits every branch. Verified:

- 7d7624d: the trio skipped; the remaining failures are the expected TG cases.
- Waitlist 259bd2e with the new file: run_all **408/0**, exit 0.

**TG7f / TG7g added** (over-strip; Idris's 8d1a290, still local):

- **TG7f:** overlapping glue fails closed. "jainuts", "halalfood" and "nuthalalnut" must be flagged.
- **TG7g:** no false positives. "Zabiha meat", "zabihah lamb" and "Jains welcome" must not be flagged.

Results:

- Idris's 514f910 (chain alone): TG7f FAIL on all three, red-first as intended.
- Karim's a3a6bfb (with drafts): 277/1. TG7f fails on **"nuthalalnut" only** (Low: the tag word is glued mid-token, so `\mhalal` never matches). TG7g PASS.

### 16 Dec: Karim 2780ca0 / dd060b5, and a false-positive regression

(The first attempt on 15 Dec 23:40 UTC ran with the PG cluster down, so every step failed to connect. Re-run on 16 Dec 05:52 UTC.)

| Tree | run_qa chain | run_qa + drafts | run_all |
|---|---|---|---|
| Karim 2780ca0 (tag-scope glued) | 202/2 (TG7d, TG7f: Idris's chain-only gap) | 267/0 before TG7h and MS79j were added | 844/0 |
| Karim dd060b5 (wrapper merge) | 202/2 (same) | **278/4** with TG7h and MS79j | 852/0 |

**NEW (Medium): names and ordinary words that merely contain a tag-scope term are treated as health text.**

| Text | 514f910 chain | 7cd7003 drafts | 2780ca0 drafts |
|---|---|---|---|
| "Jainil Patel" | no | **flagged** | **flagged** |
| "Michael Halaly" | no | **flagged** | **flagged** |
| "Mr Kosherov" | no | **flagged** | **flagged** |
| "انحلال", "إحلال الطاولة" | no | **flagged** | **flagged** |
| "Shalalah", "Rajainder" | no | no | **flagged** |
| "Benjamin", "coconut" | no | no | no |

- **Impact:**
  - A guest whose first name is **Jainil, Halaly or Kosherov never receives a message**: MS79ja–jc give `blocked:<dropped>`.
  - Requests that mention such names are request_flagged, so the text is hidden and purged at 30 days.
- **When it started:** 7cd7003, where prefix glue fails closed through the built-in `\mhalal` / `\mjain` / `\mkosher` patterns. 2780ca0 widens it from prefixes to any substring.
- **New tests:** TG7h (no flag on these names or words) and MS79ja–jc (these first names send intact).
- **Fix direction:** fail closed on a glued token **only if, after removing the tag term, the remainder still matches a health term**. For example, "nuthalalnut" becomes "nut nut", which is health, so it is flagged; "Jainil" becomes "il" and "Halaly" becomes "y", which are not health, so they are not flagged. This keeps TG7f and fixes TG7h.
- Idris's local 8d1a290 also makes "glued tag terms fail closed", so it needs the same check.

### Idris's three branches on origin (16 Dec, 06:05 UTC), qa/ at bb64383

| Branch | run_all | run_qa chain | run_qa + drafts | Verdict |
|---|---|---|---|---|
| waitlist 0fa3c42 | **408/0, exit 0** | 138/65 | 138/65 | **PASS on scope.** The MVP gate is N/A: the 1bfd6e8 base predates MR, CS, SR, DT, DP, DA and TG. Re-gate after rebasing onto the integration stack. |
| slips 4f21aa3 | **386/0, exit 0** | 138/65 | 138/65 | **PASS on scope** (same reason; a1f5001 base) |
| G4c 74ffdb8 | **1042/3, exit 1** (run_all now calls run_qa) | **204/1**: TG7h | **259/13**: TG7d, e, f, h; MS79a–d, g, h, ja–jc | **BLOCKED** |

G4c 74ffdb8, the two blocking issues:

1. **Chain alone.** 0007al adopted the substring glue rule, so the chain now has the same false positives as Karim's drafts. Probe results: "Jainil Patel", "Michael Halaly", "Mr Kosherov", "Shalalah", "Rajainder", انحلال and إحلال are all flagged (TG7h).
2. **With drafts, migration order wins.** The DRAFT list runs after the chain, so the older drafts' `request_is_health` (0009f, c71f17f-era) overwrites 0007al. Idris's glue fix is lost (TG7d, e and f fail), and the old message guard still blocks halal and the names (MS79).
   - The single-owner intent ("one matcher in 0007al") does not hold on chain + drafts.
   - Needed: **one** final definition. The drafts must not redefine `request_is_health`, or 0007al must run after them, and that has to be agreed with Karim's 7cd7003/2780ca0 line.

### Karim karim/tag-strip-whole-word @ 79ecf24 (precise glue rule), 16 Dec 06:15 UTC

**TG7f / TG7g corrected (my error).**

- TG7f had "halalfood" as must-flag. That contradicts the rule I recommended ("flag a glued token only if the remainder is health"): "food", like the "y" in "Halaly", is not health.
- TG7f is now: jainuts, nuthalalnut, halalmilk and jaineggs must be flagged.
- "halalfood" has moved to TG7g (must not be flagged).

**Results**

- **run_qa with drafts: 271/0, exit 0.**
- **run_all: 846/0, exit 0.**
- **run_qa on the chain alone: 203/2** (TG7d, TG7f). Karim's tree carries Idris's older 32f4eb8 chain rule.

**Probe on drafts:**

- Flagged: halalmilk, jaineggs, jainuts, nuthalalnut, halalpeanut, حلالفول سوداني and peanut.
- Not flagged: Jainil Patel, Michael Halaly, Mr Kosherov, Shalalah, Rajainder, انحلال, إحلال الطاولة, halalfood, "Halal food please" and coconut.

**Verdict:** the drafts matcher is **correct**. The remaining work is to make the chain rule (Idris's 0007al) identical, or to give it a single owner, so that both configurations behave the same and nothing overwrites anything.

### Karim karim/create-reservation-wrapper @ 08d83a7 (wrapper + 79ecf24), 16 Dec 06:20 UTC

- **run_qa with drafts: 282/0, exit 0.** This includes CR1–CR11, TG7h and MS79ja–jc.
- **run_all: 854/0, exit 0.**
- run_qa on the chain alone: 203/2 (TG7d, TG7f), from Idris's older chain rule in this base. His local 3382af7 (0007am precise rule, sorted last) is reported to fix it; it is pending Umair's push.
- **Verdict:** Karim's merge unit is **PASS on drafts**. The pre-merge conditions are Tariq's privacy re-check and the chain-rule alignment (Idris 3382af7). The merge is Umair's call.

**TG7i added** (word anchors):

- Must not flag: "chocolate milkshake", "Milky Way cake", "grilled milkfish", "eggplant moutabal".
- Must flag: "no milk please", "allergic to eggs".

Results on 08d83a7:

- With drafts: PASS (283/0).
- Chain alone: FAIL. The base's chain has no milk or eggs terms; Idris's local 0007an adds them anchored (`\mmilk\M`, `\meggs?\M`).

## 16 Dec 11:20 UTC: Idris G4c c3b0e7e, and a local stacked merge with Karim 08d83a7

| Tree | run_qa chain | run_qa + drafts | run_all |
|---|---|---|---|
| Idris c3b0e7e | **206/0** | 263/10 (MS79a–d, g, h, ja–jc: the old message guard; Karim's guard is not in this tree, expected) | 1046, exit 0 |
| **Local merge c3b0e7e + 08d83a7** (DRAFT list conflict resolved by version order; not pushed) | **206/0** | **283/0** | **exit 3, aborts** in Karim's `tests/0009g`. At 14:20 and at 01:52 Riyadh: 833 PASS before the abort. |

**Integration conflict (blocks the merge of the two units):**

- Idris's 0007ak (Tariq T-1 MUST FIX) adds `allergy_terms_tag_scope_global`: tag-scope terms must be global.
- Karim's `tests/0009g_message_guard_request_is_health_behaviour.sql` inserts an **org-level** `scope='tag'` row as a fixture, so on the merged tree it raises a check_violation and run_all aborts.
- **Karim must change that fixture** to a global row, or assert the refusal.

My MS79i hit the same thing and now follows the rule: where the constraint exists, an org tag-scope row must be **refused**; on older trees, it must never block a message. It passes on both trees.

**Stacked verdict:** every qa/ case is green on both configurations at both clock times. The only blocker is Karim's 0009g fixture.

## MERGE UNIT karim/merge-unit @ cd9e9a0, 16 Dec 11:25 UTC: **PASS**

This is Karim's 08d83a7 (messaging, guard and create_reservation wrapper) plus Idris's c3b0e7e (0007ak–0007an). Umair's decision: Karim's drafts ship with the chain.

| Run | 14:22 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **206/0**, exit 0 | **206/0**, exit 0 |
| run_qa with drafts (the release configuration) | **283/0**, exit 0 | **283/0**, exit 0 |
| run_all, called from the repo root | **1079 PASS**, exit 0 (its "FAIL" count is only the "0 FAIL" summary line) | same |

- **Single matcher.** Karim's 20261211100000 is deleted. By version order, `app.request_is_health` is last defined in Idris's `20261216110000_request_matcher_precise_glue`, and the run_all DRAFT order matches production.
- **Probe:**
  - Not flagged: Jainil Patel, Michael Halaly, Mr Kosherov, Shalalah, Rajainder, انحلال, إحلال الطاولة, halalfood, "Halal food please", coconut.
  - Flagged: halalmilk, jaineggs, jainuts, nuthalalnut, halalpeanut, حلالفول سوداني, peanut.
- **Covered and green:** TG1–TG7i, MS79a–j (halal, names, the global-only rule), CR1–CR11 (create_reservation contract), and the PD01 trio (N3).

**Remaining before merge (not QA):**

1. Tariq's privacy re-check of the unit.
2. Umair's merge decision.

**Open, non-blocking:**

- Low: whether `daily_covers` should exclude bookings outside every service period (a design call for the lead).
- Waitlist and slips need re-gating after they are rebased onto this unit.

### Idris workspace/idris-covers-outside-service @ ffb9e26 (0007ao, Umair's per-restaurant rule), 16 Dec 11:40 UTC: **PASS**

- **run_qa on the chain alone: 213/0**, including the new **CV1–CV7** (skipped on trees without 0007ao; cd9e9a0 still gives 206/0).
- **run_qa with drafts: 263/9.** Only MS79 fails, because Karim's guard is not in this tree; it passes in the merge unit.
- **run_all from supabase/: 1066, "all cases passed", exit 0.**
- **Run from the repo root, run_all exits 127.** This is the relative-`$0` bug Karim fixed in cd9e9a0, so this branch needs that fix when it is stacked onto the merge unit.

CV checks, on a QA restaurant whose only period is "Dinner" 18:00–22:00:

| Check | Rule | Result |
|---|---|---|
| CV1 | `count` (default): a 12:00 booking → a no-period covers row (5) | PASS |
| CV2 | `exclude`: no no-period row | PASS |
| CV3 | `exclude`: the owner sees it in `get_covers_exceptions`; the columns contain no guest name or contact (confirmation_code, local_time, party_size, status, source, counted) | PASS |
| CV4 | a host cannot list exceptions (P0002) | PASS |
| CV5 | `block`: a service_role import outside every period → 22023 `outside_service_period` | PASS |
| CV6 | `block`: a 19:00 booking inside Dinner is accepted | PASS |
| CV7 | an unknown setting value is refused | PASS |

This closes my Low item on daily_covers. **Next:** stack ffb9e26 onto karim/merge-unit together with the run_all path fix, then re-gate.

## COMBINED MERGE CANDIDATE workspace/idris-waitlist-slips-merged @ b477559, 17 Dec 08:25 UTC: **PASS**

This is cd9e9a0 (Karim's merge unit: messaging, guard, wrapper and Idris's matcher) → f603f3f (waitlist and slips, renumbered and reconciled in 0007ap) → dd500a7 (covers rule 0007ao) → b477559 (qa/ 7747008).

(The 16 Dec 14:14 run tested nothing: my gate script was broken. Re-run today.)

| Run | 11:20 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **213/0**, exit 0 | **213/0**, exit 0 |
| run_qa with drafts (the release configuration) | **290/0**, exit 0 | **290/0**, exit 0 |
| run_all from the repo root | **1150 PASS**, exit 0 | **1150 PASS**, exit 0 |

**Covered and green:**

- AV, MV, MR, CS, SR, DT, PG, DP and DA (the MVP gate);
- TG1–TG7i (tags, halal, glue, names, anchors);
- CR1–CR11 (create_reservation);
- CV1–CV7 (covers outside service periods);
- MS01–MS79 (messaging);
- the 0007 partial-arrivals suite, including N3 and clock-safe fixtures;
- Idris's WP15–17 (waitlist seating through create_staff_reservation: cover cap and manager override).

**Remaining, outside QA:**

1. Tariq's privacy re-check of the combined unit.
2. Umair's merge decision.

**Not yet gated:** Maya's UI against this server build (her pages still run on the client stub, with `HEALTH_RPC_LIVE=false`), and the guest QR screen (waiting on Layla).

## Idris workspace/idris-dynamic-roles-0007aq @ e10adf5 (per-restaurant roles), 17 Dec 09:30 UTC: **BLOCKED (High, security)**

**Standard gate** (at 12:06 and 01:52 Riyadh): run_qa chain 213/0 and drafts 290/0; run_all from the repo root 1252, exit 0. The day-one equivalence holds for every existing qa/ case.

**NEW (High): privilege escalation through a role named "owner".** Reproduced on the chain plus the 0007 fixtures:

1. The owner a1 calls `create_role(0a, 'owner', 'Owner', '{}')`. **It is accepted:** the role key is not reserved.
2. The owner creates `deputy` with `{staff.assign, staff.view}` (no restricted keys) and assigns it to host a5.
3. **The deputy a5, who is not an owner, assigns `owner` to Host B a4. It is accepted.** `can_assign_role` passes because the role has no restricted keys and its empty permission set is a subset of the caller's.
4. a4 now has:
   - `get_my_permissions = {}`,
   - **`has_role(0a,'manager') = true`**,
   - `accessible_restaurant_ids('owner')` containing 0a,

   because `app.accessible_restaurant_ids` still ranks by `app.role_rank(a.role)`, and `role_rank('owner') = 3`.
5. **a4 deletes a reservation** through the `res_delete` policy (`accessible_restaurant_ids('owner')`). A plain host gets 0 rows.

`reviews_delete` uses the same policy, so reviews are exposed in the same way.

- **When it started:** introduced by 0007aq. On b477559 no role key other than host or manager can exist, so RX is skipped there and that tree stays 213/0.
- **New tests RX1–RX5**, red on e10adf5 (213/5):
  - RX1: the owner cannot create a role keyed "owner".
  - RX2: a staff.assign holder cannot hand it out.
  - RX3: Host B does not pass `has_role(manager)`.
  - RX4: a non-owner cannot delete a reservation.
  - RX5: no access row carries "owner".
- **Fix direction (Idris), every point needed:**
  - (a) Reserve the legacy rank names: `owner`, `manager` and `host` stay system-only, enforced by the guard as well as the RPC.
  - (b) Make `role_rank` / `accessible_restaurant_ids` stop ranking custom keys. Only system roles carry rank, or these checks are re-pointed to permissions.
  - (c) Re-point `res_delete` and `reviews_delete` to `is_org_owner` or a permission key.
  - (d) Audit every remaining `has_role(...)` / `accessible_restaurant_ids(...)` caller that uses a min-role other than host.

**RX6 / RX7 added** (direct writes that bypass the RPC):

- **RX6:** an owner direct-writes an access row with role "owner" → refused, or no manager rank.
- **RX7:** a staff.assign holder direct-writes a nonexistent role → refused.

On e10adf5:

- **RX6 PASS:** 23503, the `staff_restaurant_access_role_fk` to `restaurant_roles`, as Idris stated.
- **RX7 PASS:** 42501 `cannot_assign_role`.
- RX1–RX5 still FAIL, as expected until 9d848c0 (local, pending Umair's push) is on origin.

### Idris workspace/idris-dynamic-roles-0007aq @ 9d848c0 (escalation fix), 17 Dec 13:45 UTC: **PASS**

| Run | 16:37 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **220/0** | **220/0** |
| run_qa with drafts | **297/0** | **297/0** |
| run_all from the repo root | **1277 PASS, exit 0** | same |

**RX1–RX7 all PASS:**

- RX1: `reserved_role_key`.
- RX2: `cannot_assign_role`.
- RX3: `has_role(manager)` = false.
- RX4: 0 rows deleted.
- RX5: no "owner" access rows.
- RX6: 23503 from the FK.
- RX7: `cannot_assign_role`.

**The manual repro from e10adf5 was re-run on 9d848c0:**

- Step 1 (create role "owner") → 22023.
- Step 2 (the deputy assigns "owner") → 42501.
- Host B has no owner or manager rank.
- **No policy or function still checks `accessible_restaurant_ids` or `has_role` with manager/owner.**
- Host B deletes 0 reservations; the owner can still delete (behaviour preserved).

**Verdict:** the High escalation is fixed and the escalation finding is cleared.

**Still to come:** Idris's local Tariq-hygiene commit (RL55–RL58), pending Umair's push, and Tariq's own security sign-off. The merge is Umair's call.

### Roles branch head @ e3a64ec (9d848c0 + Tariq's hygiene: label check, RL55–RL58), 17 Dec 14:05 UTC: **PASS**, with one Low

| Run | 16:48 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **220/0** (RX1–RX7 PASS) | **220/0** |
| run_qa with drafts | **297/0** | **297/0** |
| run_all from the repo root | **1285 PASS, exit 0** | same |

**Low (cosmetic; non-blocking; Tariq's "misleading picker entry" item): the reserved-label check is exact-match only.** Probe of `app.role_label_is_reserved`:

| Label | Result |
|---|---|
| "Owner", "OWNER", " owner ", "Ｏｗｎｅｒ" (full-width), "Admin", "Administrator", "مدير" | refused |
| "Оwner" (Cyrillic О), "Own\u200Ber" (zero-width), "Owner.", "Owner!", "Owner (acting)", "Co-owner" | **allowed** |
| "General Manager", "Restaurant Manager", "Manager 2" | **allowed** |
| "مُدير" (with tashkeel), "مدیر" (Persian ی), "المدير العام", "مالك المطعم" | **allowed** |

- **Impact:** labels grant nothing (rights come only from permission keys, as RX1–RX7 confirm). The risk is only a misleading role name in the staff picker.
- **Suggestion:** reuse the client health matcher's normalisation:
  - strip invisible characters, punctuation and tashkeel;
  - fold Arabic letter variants and homoglyphs;
  - then match reserved words as **whole words** anywhere in the label, not only the exact label.
- This is Tariq's and Umair's call; not gated.

### Roles branch head @ 251ab05 (Tariq L-g/L-i, AR label normalisation), 17 Dec 14:20 UTC: **PASS**

Umair approved the push in Idris's session.

| Run | 17:08 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **220/0** (RX1–RX7 PASS) | **220/0** |
| run_qa with drafts | **297/0** | **297/0** |
| run_all from the repo root | **1293 PASS, exit 0** | same |

**Label probe re-run:**

| Label | Result |
|---|---|
| "Own\u200Ber", "Owner.", "Owner!", "مُدير", "مدیر" | **now refused** (fixed) |
| "Owner", "Ｏｗｎｅｒ", "Admin", "مدير" | still refused |
| Cyrillic "Оwner" | allowed (by design, per Idris) |
| Phrases: "Owner (acting)", "Co-owner", "General Manager", "Restaurant Manager", "Manager 2", "المدير العام", "مالك المطعم" | allowed (by design, per Idris) |

- Labels grant no rights (RX1–RX7), so whether to refuse homoglyphs and rank-word phrases is a product call for Umair. The remaining residual is **cosmetic only**.
- **Verdict:** the roles branch is QA PASS at 251ab05. The merge is Umair's call.

## main moved forward: 8cdf8f5 → 251ab05 (17 Dec ~14:20 UTC; Umair's typed approval, done by Idris)

- Verified on origin: `main = 251ab05`, a fast-forward from 8cdf8f5.
- **This is the same commit QA-gated PASS above:** run_qa 220/0 on the chain and 297/0 with drafts, run_all 1293, at both clock times.
- main now contains b477559 (the combined merge candidate), cd9e9a0 (Karim's merge unit) and c3b0e7e (Idris's matcher).
- **Not in main:** Maya's UI branch feat/mvp-floor-search-checkin (last gated 4a8a128, all green against the client stub).
- **Next QA step:** an end-to-end check of the iPad and portal against the server RPCs on main (`HEALTH_RPC_LIVE=true`, `check_health_text`, `create_reservation`), then the guest QR screen when Layla publishes it.
- **Open product call (Umair):** whether role labels that are homoglyphs or phrases ("General Manager", "Co-owner", "Оwner") should be refused. Cosmetic only.

### Decision (Umair, relayed by the lead on 18 Dec): role labels use exact matching only. CLOSED

- Reserved words are refused only as an exact label, after the normalisation already in 251ab05: NFKC, invisible characters, tashkeel and tatweel stripped, Persian ی/ک folded, surrounding punctuation trimmed.
- Phrases ("General Manager", "Co-owner", "Owner (acting)", "المدير العام", "مالك المطعم") and cross-script look-alikes (Cyrillic "Оwner") **stay allowed by design**.
- Labels grant no rights; RX1–RX7 are the rights gate.
- **Accepted:** the label residual is no longer an open item, and no QA test asserts it.

### Idris workspace/idris-staff-lifecycle-0007as @ 609c573 (on main 251ab05), 18 Dec 14:50 UTC: **PASS**, with one Low

| Run | 17:30 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone (before SL) | 220/0 | 220/0 |
| run_qa with drafts (before SL) | 297/0 | 297/0 |
| run_all from the repo root | **1349 PASS, exit 0** | same |
| run_qa on the chain alone with SL1–SL9 | **230/0** | (not repeated) |
| run_qa with drafts with SL1–SL9 | **307/0** | (not repeated) |

SL1–SL9 run only where `deactivate_staff` exists; on main 251ab05 they skip, giving 220/0.

| Check | Rule | Result |
|---|---|---|
| SL1 | a host cannot SELECT a colleague's `phone_e164` (42501) | PASS |
| SL2 | a host cannot `reveal_staff_contact` for a colleague (P0002) | PASS |
| SL3 | a non-owner staff.assign holder cannot deactivate a manager (42501) | PASS |
| SL4 | deactivation cuts access in the same session: 33 → 0 reservations; `has_role` false | PASS |
| SL5 | a host who sets `tv.owner_change` client-side still cannot make themselves owner | PASS (42501, blocked by the missing UPDATE privilege) |
| SL6a/b | two-step hand-over: a non-nominee cannot accept; the nominee accepts, becomes owner, and the nominator is demoted | PASS |
| SL7 | the last active owner cannot be deactivated, even by service_role (`last_owner`) | PASS |
| SL8 | an owner reveal returns the number; the audit row carries no phone or email | PASS |
| SL9 | an overdue staff notice blocks even the owner, but `accept_staff_notice` restores access, so there is no lockout (run inside a rolled-back block) | PASS |

**Low (hardening, Idris).** `app.staff_profiles_guard` allows an `org_role` change whenever `current_setting('tv.owner_change')='on'`, and any client can set that GUC. Today this is harmless, because clients have no UPDATE on `staff_profiles` and no SECURITY DEFINER RPC writes `org_role` from input. But a future grant or RPC would silently reopen owner self-promotion. Suggestion: additionally require `current_user` to be the definer (migration owner) or `app.is_service()` inside the guard.

Two harness errors in SL5 and SL9 were found and fixed during this gate (a syntax error in the SL5 query, and an exact-match on the "ok" return text in SL9); both are now asserted correctly. **Verdict:** QA PASS; the merge is Umair's call.

## main moved forward: 251ab05 → 609c573 (Umair's typed approval, done by Idris)

- Verified on origin: `main = 609c573`, a fast-forward from 251ab05.
- **This is the same commit QA-gated PASS above:** run_qa 230/0 on the chain and 307/0 with drafts, run_all 1349.
- New base for every future gate.
- **Low (owner_change guard): a fix is local** at Idris (SECURITY INVOKER guard; ST32b/ST32d). It is pending Umair's push, and will be gated when it is on origin.

### Idris workspace/idris-staff-lifecycle-0007as @ bb23457 (SECURITY INVOKER owner-change guard; on main 609c573), 19 Dec 10:10 UTC: **PASS**

| Run | 12:53 Riyadh (real) | 01:52 Riyadh (faketime) |
|---|---|---|
| run_qa on the chain alone | **231/0** | **231/0** |
| run_qa with drafts | **308/0** | **308/0** |
| run_all from the repo root | **1363 PASS, exit 0** | same |

**New SL5b (real guard test).**

- Inside a rolled-back block: `GRANT UPDATE` on `staff_profiles` to authenticated, plus a permissive UPDATE policy.
- Host a3 sets `tv.owner_change='on'` and updates their own `org_role` to `'owner'`.
- On **609c573 (the old guard): FAIL**. The host became **owner**, which proves the Low was a real latent self-promotion path.
- On **bb23457: PASS**. The guard refuses with 42501, while the control update of `display_name` is allowed.

The Low is closed.

**Process note.** bb23457 edits the 0007as migration file already on main instead of adding a new migration. Idris states that no database has applied 0007as yet, so this is acceptable now. **Any change after the first apply must be a new migration;** worth pinning in the release checklist.

## main moved forward: 609c573 → bb23457 (Umair's typed approval, done by Idris)

- Verified on origin: `main = bb23457`, a fast-forward.
- **This is the same commit QA-gated PASS above:** run_qa 231/0 on the chain and 308/0 with drafts, run_all 1363.
- New base for every future gate.
