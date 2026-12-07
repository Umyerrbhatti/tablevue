# MVP items 1–3: floor move/combine, dashboard + search, check-in

Branch `feat/mvp-floor-search-checkin`, off `workspace/maya-pdpl-ui` @ c96711f. Not main, not published.
Scope is from Layla's "Restaurant Operations App: Product Design Plan" (7 Dec) MVP rows, plus Umair's instruction to build what's missing without changing the existing flows.
Layla's detailed spec isn't published yet, so this is aligned with her plan and will be adjusted when the spec lands.

## 1. Floor plan: select, move, combine, drag
- Tapping a seated table offers **Move party** and **Add table** (combine).
- Move mode reuses the seat-mode visuals: green = fits, amber dashed = too small (combine), dimmed = occupied / blocked / needs cleaning / conflicting, with the reason.
- The confirm strip reads "Move <guest> from A to B?" or "Seat <guest> at A+B?".
- **Drag** a seated table onto another table to open the same confirm with that table chosen. The tap flow stays for keyboard and VoiceOver.
- **After a move:** the vacated table is marked for cleaning, and there's an 8 s undo (it moves the party back and clears the cleaning mark it set).
- **Server:** there's no move RPC on main. The stub mirrors a proposed `move_table(p_reservation, p_table_ids, p_idempotency_key)` with seat_reservation's rules in the same order: seated only, blocked/occupied refused, then not_enough_seats, then table_conflict, plus idempotent replay. **Needs Idris.**

## 2. Dashboard + search (new "Dashboard" screen)
- **Tiles:** covers today, next 60 min, arrived, seated covers, late, allergy-flagged, waitlist, no-shows. Tapping a tile filters the list. There's also a service filter.
- **Search:** name, phone last digits (≥3), booking code or the full scanned link, and table. Suggestions show the phone masked (•••• 1234), never in full.

## 3. Check-in (new "Check-in" screen)
- One box for name, phone or booking code, with Scan QR and Walk-in next to it.
- **What picking a booking does:**
  - Confirmed → the counted arrival sheet (`record_arrival`).
  - A code → `check_in_by_token`.
  - Partly arrived → Add arrivals.
  - Fully arrived → seat mode (the allergy-flag gate still applies).
  - Booked → "confirm first", with no status change.
- Enter picks the booking when there's exactly one match.

## Tests
- `host-scan-seat/test-mvp.js` 29/29, including touch targets ≥44px and no overflow at 768 px.
- Existing suites unchanged: test-server-flow 44/44, test-pdpl-health 38/38, embed 17/17, dismiss 6/6, print 8/8, servers-tab 0, parity 9/9, audits clean (the one 24px Services input was already there).
- Body sha256 3bc04f876fb6…; `ipad-mvp.body.patch` is against c96711f, and the live-base patch applies cleanly.
