# PDPL UI changes: allergies by seat (review approved by Umair, 29 Nov)

Branch `workspace/maya-pdpl-ui` (from `workspace/maya-host-scan-seat` @ 886fec5). NOT main. Nothing is published.
**Tariq reviews this before any republish.** Rami tests it.

## What changed
| # | Requirement (Tariq) | Booking page | iPad host |
|---|---|---|---|
| 1 | Allergy field optional | Booking completes with none; the general Requests box no longer asks for allergies | Same on the host booking form |
| 1 | Per guest by seat label (S1/S2…), never names | "Allergies & dietary needs (optional)": one row per seat, S1 = you | Same; S1 = the caller |
| 1 | Relay notice | "You confirm these guests agreed to share this with the restaurant." Must be ticked when any entry is for another seat | Host reads the same wording to the caller and ticks it |
| 1 | Child per seat, guardian required | "Child" toggle (not on S1); guardian = S1 or an adult seat | Same |
| 2 | "Remember for future visits" | Unticked by default, separate from the booking. Shown only for the booker's own S1 entry, never for others or a child | Same ("Caller asked us to remember their own (S1) details") |
| 3 | Relayed badge + host "Confirmed" | n/a | "Relayed by booker – confirm at table" in the drawer, arrival sheet and queue card. "Confirmed" appears once the party is at the table (arrived/seated) and records who/when; the log stores the seat only, never the text |
| 3 | Kitchen only | n/a | "Kitchen ticket": table, time, seats and notes, NO guest name. Prints via `enqueue_notes_slip` (payload `{}`, server reads the notes). Check slip / receipt and its print payload carry no health text |
| 4 | Consent version + language | Each entry: `{purpose, source: self / booker_relay / guardian, wording_version, lang, at}`; remember → separate `health_data_allergy_profile` consent | Same |
| 5 | No health text in WhatsApp/email | n/a (the page sends no messages) | Templates carry no health text; a send whose text mentions allergies or matches a stored note is blocked |

Consent wording keys are placeholders pending counsel: `consent.health.{self,relay,remember}.PENDING_COUNSEL_v0`.

## Payload (booking page → server, for Idris)
```json
"health": {
  "entries": [{"seat":"S2","seat_label":"Seat 2","child":false,"guardian_seat":null,"note":"Coeliac","relayed":true,
               "consent":{"purpose":"health_data_allergy","source":"booker_relay","wording_version":"consent.health.relay.PENDING_COUNSEL_v0","lang":"en","at":"…"}}],
  "remember": {"purpose":"health_data_allergy_profile","seat":"S1","wording_version":"consent.health.remember.PENDING_COUNSEL_v0","lang":"en","at":"…"} | null
}
```
`note` is capped at 140 characters (server `reservation_health_notes.note`).

## Open points
- **Seat label format.** Screens show S1/S2 as Tariq asked; the payload sends the server's `Seat N` / `Child N` (CHECK `^(Guest|Seat|Child) [0-9]{1,2}$`). Idris: keep that mapping, or change the CHECK to `S\d+`.
- **Server refuses booker relay and children today.** `add_health_note` requires `consent_source = 'in_person'`, and `Child N` notes are refused until guardian consent exists (0007g L-4). Idris's backend work has to land before these entries can be stored.
- **Free text only from the booker.** Structured allergen, severity and EpiPen stay host-entered at the table (the existing profile picker).
- **Portal booking form is not done yet.** It still has a free-text "allergies" request field. I'll port the same panel after Tariq approves this design.

## Files and tests
- `booking-page.html` (full), `booking-page.body.html` (sha256 1c06c441e0ba…), `booking-vs-live-1795609798.body.patch` (applies to the live base)
- `ipad-pdpl.body.patch` (vs the previous branch head); iPad full/body/live patch in `../host-scan-seat/` (body sha256 d6abbe183021…)
- `test-booking-health.js` 20/20 · `../host-scan-seat/test-pdpl-health.js` 22/22
- Regressions: booking test-guest-booking 12/12; iPad test-server-flow 35/35, embed 17/17, dismiss 6/6, print 8/8, servers-tab 0 fails, audits clean (the one 24px Services input was already there)
