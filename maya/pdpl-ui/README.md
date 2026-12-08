# PDPL UI changes: allergies by seat (review approved by Umair, 29 Nov)

Branch `workspace/maya-pdpl-ui` (from `workspace/maya-host-scan-seat` @ 886fec5). NOT main. Nothing is published.
Design approved by Tariq (29 Nov, from the description; his session can't read the repo). Rulings 1–4 applied below. **Keep unpublished until Idris's branch and Rami's tests are green.**

## What changed
| # | Requirement (Tariq) | Booking page | iPad host |
|---|---|---|---|
| 1 | Allergy field optional | Booking completes with none; the general Requests box no longer asks for allergies | Same on the host booking form |
| 1 | Per guest by seat label (S1/S2…), never names | "Allergies & dietary needs (optional)": one row per seat, S1 = you | Same; S1 = the caller |
| 1 | Relay notice | "You confirm these guests agreed to share this with the restaurant." Must be ticked when any entry is for another seat | Host reads the same wording to the caller and ticks it |
| 1 | Child per seat, guardian required | "Child" toggle (not on S1); guardian = S1 or an adult seat | Same |
| 2 | "Remember for future visits" | Unticked by default, separate from the booking. Shown only for the booker's own S1 entry, never for others or a child; source `web` | Host reads the wording aloud; records `source: 'phone'`, `recorded_by` = host, `read_aloud: true` (ruling 3). Portal: same |
| 3 | Relayed badge + host "Confirmed" | n/a | "Relayed by booker – confirm at table" in the drawer, arrival sheet and queue card. "Confirmed" appears once the party is at the table (arrived/seated) and records who/when; the log stores the seat only, never the text |
| 3 | Kitchen only | n/a | "Kitchen ticket": table, time, seats and notes, NO guest name; unconfirmed relayed entries print "RELAYED – UNCONFIRMED". Prints via `enqueue_notes_slip` (payload `{}`, server reads the notes). Check slip / receipt and its print payload carry no health text |
| 4 | Consent version + language | Each entry: `{purpose, source: self / booker_relay / guardian, wording_version, lang, at}`; remember → separate `health_data_allergy_profile` consent | Same |
| 5 | No health text in WhatsApp/email | n/a (the page sends no messages) | Templates carry no health text; a send whose text mentions allergies or matches a stored note is blocked |

Consent wording keys are placeholders pending counsel: `consent.health.{self,relay,remember}.PENDING_COUNSEL_v0`.

## Payload (booking page → server, for Idris)
```json
"health": {
  "entries": [{"seat":"S2","seat_label":"S2","is_minor":false,"child":false,"guardian_seat":null,"note":"Coeliac","relayed":true,
               "consent":{"purpose":"health_data_allergy","source":"booker_relay","wording_version":"consent.health.relay.PENDING_COUNSEL_v0","lang":"en","at":"…"}}],
  "remember": {"purpose":"health_data_allergy_profile","seat":"S1","source":"web","wording_version":"consent.health.remember.PENDING_COUNSEL_v0","lang":"en","at":"…"} | null
}
```
`note` is capped at 140 characters (server `reservation_health_notes.note`).

## Open points
- **Seat labels (ruling 1).** Stored label is `S1`/`S2`…; minor status only in `is_minor`. Needs Idris's CHECK change to `^(booker|S[1-9][0-9]?)$` — the current server CHECK still expects `Seat N`/`Child N`, so stores fail until his change lands. Open: whether the booker's own seat is stored as `booker` or `S1` (UI uses S1 today; one-line change in `seatLabelServer`).
- **Server refuses booker relay and children today.** `add_health_note` requires `consent_source = 'in_person'`; guardian consent is not there yet. Waits on Idris.
- **Free text only from the booker.** Structured allergen, severity and EpiPen stay host-entered at the table.
- Portal has no check printing, kitchen ticket or messaging, so rulings 2 and 5 don't apply there.

## Files and tests
- `booking-page.html` (full), `booking-page.body.html` (sha256 244d0146d297…), `booking-vs-live-1795609798.body.patch` (applies to the live base)
- `ipad-pdpl.body.patch` (vs the previous branch head); iPad full/body/live patch in `../host-scan-seat/` (on this branch the body file tracks the feat/mvp-floor-search-checkin head; see `../mvp/README.md` for its sha)
- `test-booking-health.js` 23/23 · `../host-scan-seat/test-pdpl-health.js` 51/51 · `../portal-v4/tests/test-pdpl-portal.js` 22/22 (portal panel, ruling 4)
- Regressions: portal core 110/0, test-v3-regression 0 fails (run with `PAGE=portal-v4.html`), test-v4 54/54, checkin-limit 9/9, parity 9/9, test-conf 10/97 fail = identical to baseline; booking test-guest-booking 12/12; iPad test-server-flow 35/35, embed 17/17, dismiss 6/6, print 8/8, servers-tab 0 fails, audits clean (the one 24px Services input was already there)

## Rami QA fixes (29 Nov)
- F-1: the portal again auto-tags Allergy from Requests text and shows the "Allergy keyword detected" hint, same as the iPad. The hint now also asks the host to enter the allergy by seat. test-v3-regression is back to 0 fails.
- F-2: Requests text with allergy keywords now prompts the host (form hint, plus a drawer notice when no seat entry exists) to add it by seat, so it reaches the kitchen ticket. Nothing is moved automatically; Tariq rules on whether to require it.
- F-3: new matcher behind `ALLERGY_RE.test`, on both the iPad and the portal:
  - Normalises first: NFKC, Cyrillic/Greek look-alikes, Arabic diacritics and alef forms.
  - Covers Arabic terms, tree-nut names, diabetic, pregnant, asthma and insulin, plus a letters-only pass for spaced-out words.
  - Short Arabic words (لبن, بيض, لوز…) match as whole words only, so لبنان and أبيض don't trip it.
  - "halal" is deliberately not matched (religious, not health). The server-side message gate is Karim's.

## Tariq rulings on Rami F-1 / F-2 (29 Nov)
- **F-1, all surfaces.** Allergy keywords in the Requests box show "This looks like an allergy, please add it in the allergy section." on the booking page, iPad and portal.
  - The booking is flagged: the booking page sends `request_flagged: true`, and the iPad and portal set the Allergy tag plus an open request flag.
  - The text is never dropped.
- **F-2, soft block at seating (iPad and portal).** A flagged booking must be resolved before seating, with "Move to the allergy panel" or "Not an allergy".
  - The choice and the actor are recorded in `r.reqResolution = {choice, by, at, sig}`.
  - Changing the request text re-opens the flag.
  - The log stores the choice only, never the text.
- **Kitchen ticket while the flag is open (iPad).** It prints the request under "UNSTRUCTURED – POSSIBLE ALLERGY – CHECK WITH GUEST", and a flagged booking can be sent as `notes_slip`.
  - Never on checks, receipts or messages.
  - Server note for Idris: `enqueue_notes_slip` must also read the flagged request text while the flag is unresolved.
- **Matcher tuned (Tariq, 30 Nov).** Whole-word matching; hyphenated compounds count as one word; a name after a title (Mr, Mrs, Dr…) is skipped.
  - "Almondo", "Peanuts-themed", "milkshake" and "Mr Fish" no longer match. Real allergy text still does: Arabic, nut names, gluten-free, look-alike letters, spaced-out words.
  - It's advisory only. The WhatsApp/email check is a dismissible prompt; "send anyway" is recorded (who, when, recipient; no text) and is never a hard block. The server-side guard is the control.

## Tariq on 9b65dd3 (30 Nov)
- Seating keeps the REQUIRED choice ("Move to the allergy panel" / "Not an allergy"). It's a safety control, not advisory.
- Names after a title are skipped (accepted).
- Messaging kill switch: `MESSAGING_ENABLED = false` until Karim's server-side health-value filter lands; nothing is sent.
  - Every send builds `msgRequest()` = `{template, channel, to, text, client_health_hit, health_override, server_check:'required'}` for `rpc('send_guest_message')`.
  - "Send anyway" only sets `health_override: true` so the server logs the attempt. It never skips the server check.

## Status stepper (Umair / Rami High, 30 Nov)
The stepper bug was already in 886fec5 on main. Now every status change goes through one router (`setStatus`), and the stepper enables only the next state.
- confirmed ← booked/pending: `confirmBooking`
- arrived ← confirmed: the arrival sheet → `record_arrival`, counted
- seated ← arrived: `startSeating` → allergy-flag choice → `seat_reservation`
- completed ← seated: `completeReservation` (needs arrived_count > 0)
- no_show ← booked/confirmed: `markNoShow` (needs arrived_count = 0)
- Going back only through the undo flows.

The local `seat()` shortcut is removed. test-server-flow presses every step from every status: 44/44.

## Message requests carry no free text (Tariq on e763a21, 30 Nov)
`msgRequest()` maps 1:1 to Karim's `queue_guest_message(p_reservation, p_template, p_channel, p_params, p_deposit)`, plus the flags `client_health_hit`, `health_override` and `server_check: 'required'`.
- No `text`, no `to`. The server renders the message from the template and resolves the recipient from the booking.
- The message box is a read-only preview.
- Template keys and params are proposals until Karim seeds them (his OPEN Q6):

  | Template | Params |
  |---|---|
  | `booking_confirmed` | guest_first_name, party_size, time, restaurant_name |
  | `table_ready` | guest_first_name |
  | `running_late_check` | guest_first_name |
  | `wait_update` | guest_first_name, wait_minutes |
  | `feedback_request` | guest_first_name |
  | `reservation_link` | restaurant_name, guest_first_name, time, link |

- The waitlist has no booking, so it can't be messaged: the server needs a reservation. That needs a ruling (a waitlist template, or create the booking first).
- A "free_text" template is not built. Karim's draft forbids `body`, `note` and `comment` params on any template by CHECK, so it needs a ruling from Tariq and Karim.
- The "send anyway" record stores the reservation id, not the guest's name.

## Tariq on d7bbf54 (30 Nov)
- No "free_text" template. Karim's CHECK stays; free-form host messaging is out of MVP scope. There is no UI path to it: the preview is read-only and only template keys are sent.
- Waitlist: no fake bookings. A minimal `waitlist_entry` (name, phone, party, created_at, service basis) is purged 24 h after it's seated or removed. Only `table_ready` and `wait_update` are allowed, keyed by `waitlist_entry_id`.
  - The UI waits for the backend and Karim's RPC.
  - Until then, the waitlist Message button is disabled and explains why.
- Aligned to Karim's draft head 37e87c7.

## Aligned to Karim's proposed contract (6 Dec, not built server-side yet)
`queue_guest_message(p_reservation, p_template, p_channel, p_params, p_deposit, p_client_health_hit, p_health_override)`. `server_check` is dropped.

| Template | Params | Note |
|---|---|---|
| `booking_confirmed` | guest_first_name, party_size, time, restaurant_name | |
| `running_late_check` | guest_first_name, time, restaurant_name | |
| `reservation_link` | guest_first_name, restaurant_name | No `link` param: the server builds the bearer link at delivery |
| `feedback_request` | guest_first_name, restaurant_name | |
| `table_ready` | guest_first_name, restaurant_name | Seeded inactive until the waitlist backend |
| `wait_update` | guest_first_name, wait_minutes, restaurant_name | Seeded inactive until the waitlist backend |

A test asserts these exact keys and params.

## Tariq's block on c96711f (7 Dec), fixed
**1. Masked phones (iPad and portal)**
- Shown as "•••• 1234" by default.
- The full number appears only after an explicit "Show" tap, logged in `S.phoneReveals` as {by, at, ctx, ref} with no number.
- Covered surfaces: reservation drawer/panel, guest header, guest list, message "To" line.
- Booking and guest editors: masked and read-only until "Show to edit", which is logged.
- Returning-guest autofill is masked.
- Message and link log lines say "to the guest's phone/email on file" and never carry the number or address.

**2. Request field (Tariq, final)**
- **Flagged:** outside the allergy panel and the kitchen slip, only "Request flagged: may mention an allergy. Open allergy panel."
- **Unflagged:** shown only on the booking details card. Never in list rows, table view, history, comment feeds, search, logs or messages.
- **Resolution:** move the details to per-seat entries, then either edit the request text (the matcher re-runs) or mark "Not health" (logged, no text). Moving entries alone no longer clears the flag.
- **Booking form:**
  - Hint "Allergies go in the allergy panel, per seat."
  - If the request is flagged, "Move to allergy panel" is offered before save. "Save with flag" keeps seating blocked.
- **Portal:** the move panel also lets the host edit the request text.

Old tests that encoded the superseded behaviour were updated to the ruling:
- portal v3-regression: request card text and auto-create
- test-conf: the link log line no longer carries the email
