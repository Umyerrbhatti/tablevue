# TableVue production build — carry-over requirements

Items that the artifact prototypes cannot satisfy, or only satisfy at runtime. Each must be done in the
production build (our own hosting), not patched into the prototypes.

## Language and direction (Architect, 2026-11-26)
- Server HTML sets the root element: `<html lang="ar" dir="rtl">` or `<html lang="en" dir="ltr">`, chosen from
  the guest's language (guest and booking pages) or the restaurant's language (portal, host app).
- Prototypes: accepted limitation. They set `document.documentElement.lang='en'` from a script at the top of the
  body, because the publish skeleton owns `<html>`.
- Mixed-language fragments carry their own language: e.g. an Arabic guest name in an English page renders as
  `<bdi lang="ar" dir="rtl">…</bdi>`. Plan: one helper `nameNode(text)` that detects Arabic script
  (U+0600–U+06FF, U+0750–U+077F, U+08A0–U+08FF, U+FB50–U+FDFF, U+FE70–U+FEFF) and wraps it; use it for every
  user-entered name, note and request.
- RTL layout: logical CSS properties (margin-inline-start etc.) instead of left/right; mirror chevrons and
  step arrows; numbers and times stay LTR inside RTL text (`<bdi dir="ltr">`).
- Tests: each page in `ar` and `en`; axe `html-has-lang`, `html-lang-valid`, `valid-lang`; visual check of RTL
  at 320px and 1180px.

## Other production-only items (from the same review cycle)
- Link tokens issued by the server (128-bit), expiry enforced server-side with the same rule as
  `TVCore.tokenExpired` (slot end + `LINK_GRACE_MIN`; grace pending Umair).
- Check-in rate limiting and audit persisted server-side (Karim / Rami); client limiter is defence in depth.
- Booking requests POST to the server endpoint (Idris); thank-you only after 2xx; entry-code wording only
  when a delivery route exists (Umair).
- Consent / STOP gate checked server-side before any WhatsApp or email send (Idris design).
- Printing via the cloud print agent; no browser token, no LAN calls (Karim).
- Status values canonical (`pending, booked, confirmed, arrived, seated, completed, no_show, cancelled`);
  delete `normStatus` / `migrateStatus` once the host app is migrated.
