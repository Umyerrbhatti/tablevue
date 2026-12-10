# Rami's UI probes (Playwright, red-first)

Each script loads a host or booking page from disk, injects a `window.__T` test hook, and prints `PASS`/`FAIL` lines and a `FAILS: n / m` summary.

Run with `NODE_PATH=$(npm root -g) node qa/ui/<script>.js <page.html>`:

| Script | Page | Covers |
|---|---|---|
| rq-booking.js | maya/pdpl-ui/booking-page.html | Health panel edges: stale "remember", blank note, child guardian, removed guardian seat, XSS, 140-char limit, no names in payload |
| rq-ipad.js | maya/host-scan-seat/ipad-host-full.html | Message health filter: Arabic, evasions, mixed script, controls |
| rq-fp.js | same | Filter false positives (prints INFO) |
| rq-freetext.js | same | Free-text allergy: tag, check slip, kitchen ticket |
| rq-gate.js | same | F-2 seating choice cannot be bypassed (stepper, move/cancel, kitchen ticket) |
| rq-stepper.js | same | Status stepper never skips a server flow (prints STEP lines) |
| rq-colour.js | same | Colour never the only signal: glyph and word per table, aria-label, legend, one glyph per status |
| rq-gaps.js | same | Prototype gaps 2–5: two-tap complete, filter chips, result-row chips (no request or health text), live seat hint |
| rq-tags.js | ipad-host-full.html or portal-v4/tests/portal-v4.html (auto-detected) | G4c tag rule: health-like and religious (halal/kosher/حلال, K11–K11c) tags refused at creation via check_health_text (K12 fail-closed, K13 server verdict wins, K14 p_context=tag); K15 halal/kosher/zabiha/حلال requests NOT flagged (TG7 client), K16 F-2 control (EN, AR, homoglyph), refusal announced and points to the allergy & dietary panel, existing ones masked on every view, not searchable, not in the tag filter |
| rq-mvp.js | same | MVP gate: floor select fields, move conflicts, masked phone everywhere, search enumeration, request-field rule, check-in |

`rq-fp.js` and `rq-freetext.js` were written for earlier builds. Their F2/F5 checks assume the older design; see the gate doc.
