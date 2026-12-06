# ADR-0007: Partial arrivals, party-size changes and booking-request hardening

- **Status:** Accepted by Umair, 27 Nov 2026
- **Scope:** migration 0007 and the matching UI, messaging and QA work
- **Reviewed by:** Tariq (security), Rami (QA), Karim (messaging and consent), Layla (UI, reply pending)

## Context
- A booking for 6 may arrive in groups. Today's rule (0006.1) expires the QR link at the first "arrived", which locks out the rest of the party.
- Guests are added by phone or at the desk, and every module has to stay consistent: pacing, deposits, POS, kitchen chits, covers reporting and guest flags.
- QA found two High issues in the online booking request flow:
  - R-01: slots can be exhausted by spam requests.
  - R-02: an anonymous request can attach health data to an existing guest's profile.

## Decisions
| # | Decision |
|---|---|
| D1 | `reservations.arrived_count` (0..party_size) is fed only by an append-only `reservation_arrivals` table. An undo is a compensating negative row, never a delete. The status contract is unchanged: `arrived` and `seated` may now cover a partial party. |
| D2 | The host always confirms the arrival count. The UI pre-fills the remaining number. There is no server-side "all remaining" default. A client idempotency key is required; a replay with a different count gets 409; a count over party_size is rejected. |
| D3 | The QR link stays valid while the party is partial, including through `seated`. It is revoked when the party is fully arrived, or on completed, cancelled or no_show. The hard cap stays at ends_at + TTL, and a revoked link is never revived. This replaces the 0006.1 rule. |
| D4 | Once arrived_count > 0, the guest page drops the names, the arrived count, the deposit and payment state, and the acceptance details. |
| D5 | Party-size changes go through `change_party_size` only, with a reason code, channel and actor, logged in an append-only `party_size_changes` table. A manager must approve any change within **2 h** of the slot or after the first arrival, any decrease while a deposit is held, and any pacing or seat override. Nobody approves their own change. The floor is arrived_count. |
| D6 | Guests cannot change party size themselves in the MVP. Changes come by phone, at the desk, or as a guest request that staff apply. |
| D7 | Deposit top-ups and refunds are re-quoted from the stored policy version. A refund needs manager approval. The guest is messaged only after the payment provider's webhook confirms the payment. The deposit messages are split into `deposit_topup` (with a pay link) and `deposit_refund`. |
| D8 | At completion, no_show_count = party_size − arrived_count. A partial no-show does **not** count against the guest's no-show flag; it is tracked separately. daily_covers gains actual and no-show covers. |
| D9 | Allergies of companions without a profile go into `reservation_health_notes`: a seat label, allergen code and severity, with no name. The data is kitchen-only, needs explicit consent, and is purged after **30 days** (pending legal review). |
| D9 (rev.) | **Confirmed by Umair, 28 Nov 2026:** hosts can read companion health notes within their own restaurant (not other restaurants), so they can print the notes slip for the floor manager (0007j/k). This replaces "kitchen-only". Retention follows the Saudi-law rule in 0007l: booking-level notes and slip content are purged after 30 days; structured allergy data is kept only on the guest profile under an explicit "remember for future visits" consent (24 months without a visit, withdrawal or erasure deletes it). Legal review gates go-live. |
| D9b | **LEGAL-BLOCKED (cannot go live until legal signs off).** Profile free-text allergy notes (`guest_allergens.notes`) are kept until the host deletes the guest (Umair, Option B, 28 Nov). This replaces the 30-day rule for profile notes only; desk notes and booking health notes keep 30 days. The 24-month profile clock counts a visit as a booking that reached arrived, seated or completed (Option A); cancelled and no-show do not count; with no visit it starts when the allergy was recorded. Open: what the "clock from first seating after confirmation" governs for profile notes. |
| D17 | **LEGAL-BLOCKED (cannot go live until legal signs off: automated decision under PDPL, guest wording, right to contest).** Guest blacklist (0007m, Umair 28 Nov): 3 strikes in a row block the guest group-wide. A strike is a no-show or a guest-initiated cancellation (`reservations.cancelled_by = 'guest'`); restaurant-side or unrecorded cancellations do not count. Any arrived, seated or completed booking resets the streak. Managers and owners can unblock, with a reason code; unblocks and refused attempts are audited; the streak restarts after an unblock. Online requests from a blocked guest get a neutral "please call" refusal and cannot be linked by a host; phone and walk-in bookings are allowed with a staff warning. All streaks start at zero on deploy. P-7: correcting a mistaken strike (status or who-cancelled) reverses it and lifts an automatic block that no longer has 3 strikes; a manual unblock decision is never overridden. |
| D18 | **READY FOR QA, NOT LIVE.** Scan-to-seat seating rules are server-enforced (0007n, Umair 28 Nov). `seat_reservation(res, tables, idem_key)` is the only client path to `seated`; a raw status update to `seated` (or `seated` → `arrived`) is refused, service_role exempt. Checks: host+ at the booking's restaurant, today's booking, tables active, unoccupied and in the same restaurant, sum(seats_max) ≥ the party being seated, seats_min checked only for a single table, no conflicting booking. Nothing counted = whole party (D15 unchanged). `undo_seat(res, reason_code)` works within 60 s (fixed) by the staff member who seated or a manager, before any course is fired; it appends `seat_voided`, clears the sessions, removes the tables seating added, returns to `arrived` and refreshes daily_covers. |
| D10 | Kitchen: courses fire for the guests who are seated (no automatic hold). The restaurant can hold manually. This can become a per-restaurant setting later. |
| D11 | The POS (0006.2) receives party_size as covers. Arrival increments don't send updates; a party-size change sends `update_table`. |
| D12 | R-01: a pending web request holds slot capacity for **20 min** and then stops counting. Open pending requests are capped per restaurant. The booking page adds per-IP limits and a CAPTCHA. |
| D13 | R-02: a web request keeps its own contact details and consent. It is linked to a guest profile only when a host confirms it. |
| D15 | If a host sets a booking to arrived or seated without counting anyone, the system records the **whole party** as arrived (method `status_default`). A partial party must be counted explicitly. Completing a booking with 0 arrivals is refused: use no_show. *(Built in 0007b; needs Umair's confirmation.)* |
| D16 | Manager approval mechanism: the manager generates a 6-digit, single-use code in their own signed-in session. It is valid for 5 minutes and bound to the booking. The host enters it. The approver is recorded from the code and can never be the same person as the host. *(Built in 0007b.)* |
| D14 | R-03 to R-07: request hash on idempotency (409 on mismatch, real status on replay), default privileges revoked for TRUNCATE plus a CI check, TRUNCATE guards on the token and request-key tables, and a purge for rpc_rate_limits. |
| D19 | **LEGAL-BLOCKED (consent wording is a placeholder until counsel signs off; Tariq reviews the printed-health-data design before go-live).** Notes-slip records (0007r, Umair 30 Nov): past records are viewable by managers and owners only (replaces 0007k's all-staff rule). The full allergy text on a slip record is kept until the guest is erased and is erased with the guest; this replaces the 30-day slip purge of 0007l for slip records only (booking-level notes keep 30 days). Slips for bookings without a guest stay until the booking is deleted. Open: how "floor manager" maps to roles. |

## Operational consequences
- The host does one extra tap per arrival (confirming the count). Staff need training before go-live.
- Managers must be reachable for approvals during service. Approval is by manager PIN on the host iPad.
- POS covers equal the booked party until completion. Actual covers reconcile in daily_covers.
- The door relies on connectivity, as it does today. An offline check-in mode is out of scope; the fallback is a printed list.
- Roll out to one property first and review after one week.

## Consequences for tests
- Q02 to Q05, Q08, Q12, G13/G14, G20 to G22, T02 and the B25/B26 daily_covers checks change. Rami's edge cases A1 to A12, B1 to B9, C1 to C5, D1 to D4 and E1 to E4 become the 0007 suite.
