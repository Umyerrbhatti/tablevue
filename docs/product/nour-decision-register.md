# TableVue — Open Decision Register

## Refresh: 2026-12-09 23:55 UTC: decisions of 8–9 Dec

**Source:** the coordinator's message of 9 Dec 23:54 UTC, attributed to Umair. Recorded as **decided (reported via coordinator)**. Umair hasn't restated them in this session.

| # | Decision (8–9 Dec) | Maps to | Effect on the register |
|---|---|---|---|
| N1 | Phone reveal: managers and owners only, logged, with no number in the log. Hosts see masked digits | New (PDPL / privacy) | Closed |
| N2 | Staff can't insert reservations directly. Walk-ins go through `create_staff_reservation` | New (data integrity) | Closed |
| N3 | Guest QR expires once every party scan is used. Fallback is the end of the restaurant's business day, using the 04:00 cutoff. Added guests get a fresh code for the same booking | **D6** link lifetime | **Closes D6** for the check-in QR. *Open check:* does the guest page or feedback link still use the 0006 `guest_link_ttl_hours` setting (default 24 h)? Idris to confirm which expiry applies to which link |
| N4 | Notes slips: managers and floor managers can view past slip records. The stored slip keeps a **summary only**, not the full allergy text, until counsel decides. Counsel reviews the EN/AR consent wording before any slip goes live | **D10 / #29**, and **D2** | **Supersedes the 28 Nov report** ("all staff roles"). Resolves my PDPL concern. D2 stays gated on counsel |
| N5 | Staff notes stay outside the 30-day purge for the MVP | **D15 / D16** retention | Closed for the MVP. Revisit before scale-up; counsel should confirm |
| N6 | Flagged requests use one matcher: the built-in list plus the `allergy_terms` table, failing closed | New (guest safety) | Closed |
| N7 | Waitlist: hosts can reveal a walk-in's phone with reason `table_ready`, logged. Walk-in phones are cleared after 24 h | Exception to N1 | Closed. The N1 rule and the N7 exception must both be enforced and tested on the server (Tariq) |
| N8 | Merges to main happen only on Umair's direct instruction in the owning session | Process rule | Closed. It applies to this register branch too: I'll never merge `workspace/nour-register` to main myself |

**Still open after reconciliation (from my list):** I still don't have the coordinator's numbered list.
- **D1 / staging owner:** no Supabase or staging owner has been reported as named.
- **D2:** counsel and Arabic reviewer not named (N4 confirms counsel is required).
- **D18:** Arabic template review.
- **D4 / D9:** status of the live page publishes not reported.
- **D7:** floor layout migration.
- **Payments / POS owners:** raised by Idris on 27 Nov.
- **D17:** portal v4 publish.

## Refresh: 2026-11-28 10:35 UTC: decisions reported by the coordinator

**Source:** the coordinator's message at 10:34 UTC, attributed to Umair. Umair hasn't confirmed these directly in this session, so each is marked "reported".

| Item | Reported decision | Status | Note |
|---|---|---|---|
| "All items on the list" | Approved | Reported; **scope unclear** | Which list: the coordinator's numbered list or this register? Needs the item numbers |
| Past notes-slip records | Viewable by all staff roles | Reported | **Risk:** if notes slips include allergy or health notes, all-staff read access goes beyond my D10 recommendation (today's bookings, own restaurant) and needs a PDPL check. Tariq should confirm scope and retention |
| Welcome message (D5) | Goes to the guest | Reported | Karim: it needs its own template and consent purpose; sending is still gated by opt-in and the send guard |
| Consent wording EN/AR (D2) | v1 working copy, pending legal review | Reported | Matches the recommendation. Legal and Arabic reviewers (D18) still to be named; go-live stays gated on legal |
| Hold cap full | Pending requests are still accepted | Reported | New rule; Idris to reflect it in `create_booking_request` |
| Partial party seating | Requires a head count | Reported | New rule; Maya to add it in the host app |
| Booking wording, iPad counters, checkbox (D11–D13) | Approved "as above" | Reported | The exact choices aren't restated (two-row bar or hidden pills; 24 px or 44 px). Needs confirming |

**Push to `workspace/nour-register`:** NOT done. It was requested through the coordinator and is waiting on Umair's direct go-ahead in this session.

## Refresh: 2026-11-27 15:50 UTC (light run)

- **Out of sync:** the team is now on migrations 0007a–i and ADR-0007, and uses the coordinator's numbering (e.g. #29). I've asked the coordinator for its current decision list so I can merge it here.
- **Tariq is running again.** Work is being pushed to a GitHub branch (834391f = 0007i invoice lock; eb6bfd3). That largely settles D8. I haven't confirmed that Umair chose this.
- **Top items now (per Idris, 15:32):**
  1. Repo access for Karim, Tariq and Rami.
  2. ADR-0007 approval, which releases Layla's tasks.
  3. #29: companion allergy-note access, which decides PE05b.
  4. Owners for staging, payments, POS sending and legal.
- **Cost:** Umair asked for lighter models on routine work. This session can't switch its own model; Umair can use /model. Routine runs are now status-only.

## Refresh: 2026-11-27 05:20 UTC (08:20 Riyadh)

**Umair has decided nothing since 26 Nov 13:05 UTC.** I found no human message in the coordinator. All decisions below are still open.

**Re-prioritised top five**
1. **D8: where the work lives (raised in priority).** 0005.2 and 0006 (Idris), the consent migration, webhook and templates (Karim), and the page patches (Maya) exist only in session containers and scratchpads. Karim says his are in a temporary scratchpad. If a container is reclaimed, the work is lost. Rec: one review branch on `Umyerrbhatti/tablevue` for all of it today. Merge to main only after QA. This also unblocks Rami.
2. **D1: 0006 to staging + Supabase owner.** 0006 is now 163/163, including the new SECURITY DEFINER tests G47–G49. Karim's backup/rollback/restore rehearsal passed locally (rollback=ok, restore=ok). The remaining gap is the named owner.
3. **D2: consent wording (expanded).** Approve EN **and** AR text for each purpose: booking updates, feedback and allergy data. Approval sets `wording_version` v1. Legal review (PDPL) covers the allergy consent, retention and the opt-out text.
4. **D9: private TEST copies for Layla's audit.** Unchanged. It still blocks verification of every front-end fix.
5. **D18 (new): a native Arabic review of all WhatsApp/email template bodies before anything goes to Meta.** Rec: name a reviewer, ideally the same person as the D2 Arabic text. Raised by Karim, 27 Nov 05:09.

**Done since the last summary (evidence)**
- Karim: consent and opt-out migration with a kill switch (`messaging_enabled`, default false), a server-side send guard, an STOP webhook in EN and AR with HMAC check, and EN+AR template drafts. Tests: SQL 33/33, Node 36/36. Local rehearsal: rollback=ok, restore=ok. Nothing is applied, sent or submitted.
- Karim found and fixed a cross-restaurant consent bug: `grant_consent` checked `current_user` inside SECURITY DEFINER. Idris then audited his 51 definer functions and found them clean. **To confirm:** whether the print RPCs `claim_print_jobs` and `complete_print_job` are among the 51.
- Idris: 0006 163/163 (was 160).
- Maya: booking button contrast 3.92 → 5.35:1. Patches rebuilt against artifact bodies so they apply cleanly. Production requirements (lang/dir, RTL, server tokens) are logged in PRODUCTION-NOTES.md.
- `lang` on prototypes: **closed as an accepted limitation** (Idris, 26 Nov 13:05). Server-set `lang`/`dir` is a production requirement. No longer an open item.
- Rami: UI 58 (20 pass, 37 fail, 1 blocked), SQL 126 (124 pass, 2 fail, both fixed in unshared 0006). New failure: UX-04-book-invalid (no h1). **Not releasable.**

**Blocked**
- **Tariq has been down since 26 Nov 07:01 UTC (about 22 h).** Not yet restarted. D10 (allergy access), D17 (portal v4) and the security sign-off can't move.
- Karim is back but blocked on D2, D5, D18 and D1, plus a migration number from Idris (the team's call, not Umair's).
- Idris: D8, D1. Rami: D8, D9. Maya and Layla: D9, then D4.

**Next three actions**
1. **Coordinator:** restart Tariq (overdue by about 22 h).
2. **Umair:** D8 + D1 in one answer (branch + Supabase owner). This protects the work and unblocks QA and staging.
3. **Umair:** D2 + D18: approve EN/AR consent text as working copy and name the Arabic and PDPL reviewers.

All other decisions (D3–D7, D10–D17) are unchanged from the 26 Nov 13:05 version below.

---

Owner: Nour (Product Owner). Decision-maker: Umair.
Last updated: 2026-11-26 13:05 UTC (16:05 Riyadh). Previous: 06:50 UTC.
**Umair has decided nothing since the last summary.** His only message in the coordinator since 06:46 UTC was "continue" after a usage-limit reset (12:28 UTC). Every item below is still open.

## Summary (ordered by guest and revenue impact)

| # | Decision | Raised | By | Blocks | Impact | Recommendation | Change since 06:50 |
|---|---|---|---|---|---|---|---|
| D1 | Approve 0006 for staging + name the Supabase owner | 25 Nov | Idris | Karim's apply; server fixes for HI-01, HI-02, TH-01, TH-03 | **Critical** (lost web bookings; wrong-day check-in) | Name the owner; approve staging after a backup and a tested rollback | **0006 is now built and tested locally: 160/160 pass** |
| D8 | How to share 0005.2 + 0006: review branch on `Umyerrbhatti/tablevue` or the artifact bundle | 26 Nov | Idris | Rami's 0006 QA run; team review | **High**: QA is idle on 0006 | Review branch (not main) | **New** |
| D2 | Consent wording + Saudi legal review of the allergy text | 26 Nov | Karim | Consent schema, send guard, STOP webhook → every guest message | **Critical** | Approve the draft as working text; name a legal reviewer; legal sign-off gates go-live | Unchanged |
| D9 | Private TEST copies of the 3 patched pages for Layla's audit | 26 Nov | Maya / Layla | Verifying Maya's fixes, and therefore D4 | **High**: all of Maya's fixes are unverified until audited | Approve: private, titled "TEST – not live", deleted after the audit | **New** |
| D4 | Edit the live iPad, guest and booking artifacts | ≤26 Nov | Maya | Fixes for HI-03, HI-04, UX-01b, UX-08c and a11y | **High** | Staged, iPad first, **only after the D9 audit and Rami pass** | Maya's patch is complete; still unverified |
| D3 | Check-in rule | 26 Nov | Idris | — (0006 is built with the recommended rule) | High | Same business date (as built) | Built as recommended; needs confirmation |
| D6 | Guest link lifetime | 25 Nov | Idris / Maya | Alignment of server and client | Medium | Server setting default 24 h (as built); use one rule only | **Conflict: see note** |
| D5 | Welcome message recipients | 26 Nov | Karim | Template fix | Medium–High | Opted-in guests only | Unchanged |
| D10 | Host access to allergy notes: manager-only or hosts too | 26 Nov | Idris | RLS on allergy data | Medium–High (PDPL vs service) | Hosts can **see** a flag + the note for today's bookings; managers edit/export | **New** |
| D11 | Booking page "requests not available yet" wording | 26 Nov | Maya / Layla | D4 booking publish | Medium | Approve Maya's text | **New** |
| D7 | Floor-layout persistence | 26 Nov | Idris | 0007 scope | Medium | Separate 0007 | Unchanged |
| D12 | iPad top bar under 1440 px: hide 4 count pills or use a two-row bar | 26 Nov | Maya | iPad publish | Low–Medium | Two-row bar if hosts use the counts mid-service; otherwise hide | **New** |
| D13 | 24 px checkbox in Services: accept (meets WCAG AA) or require 44 px | 26 Nov | Maya | — | Low | Accept 24 px (back-office screen) | **New** |
| D14 | Demo mode: keep gated or remove | 26 Nov | Maya | — | Low | Remove from production builds (QA DM-guest and DM-book still fail) | **New** |
| D15 | Staff erasure: how long to keep staff identity on audit records | 26 Nov | Idris / Rami (X19) | Erasure spec | Low now, legal later | Pseudonymise on erasure; keep a role and a hashed ID | **New** |
| D16 | Restaurant purge after statutory retention | 26 Nov | Idris / Rami (X21) | Offboarding spec | Low now | Yes: a scheduled purge after retention, with export first | **New** |
| D17 | Publish portal v4 after Tariq's re-check | 26 Nov | Maya | Portal release | Low–Medium | Hold until Tariq is running again | **New**; Tariq is down |

Batch for one sitting: **D1 + D8 + D3 + D6 + D7** (database), **D2 + D5 + D10** (privacy and messaging), **D9 → D4 + D11–D14** (front end). D15–D17 can wait.

---

## Changed and new briefs

### D1 — 0006 to staging + Supabase owner (refreshed)
**Now confirmed:** migration `20261126120000_guest_links_booking_requests.sql` is built. The chain 0002→0006 (7 migrations) applies twice on fresh PG16; the six suites pass 160/160. Only local, with Supabase stubs; **not staging**. It also closes Rami's X09 (TRUNCATE by service_role). Idris showed that cascaded TRUNCATE from unguarded tables is blocked. QA has not yet run 0006 (it waits on D8).
**Options:** A) Name the owner; approve staging once Rami's run on 0006 passes and Karim has recorded the backup and tested the rollback **(recommended)**. B) Approve staging now, before QA. C) Hold.
**After A:** D8 lets Rami test. Karim prepares the backup and rollback. The owner signs, then Karim applies to staging, then Rami runs the suite on staging.
**Note:** Karim's session has failed (see Blocked), so this can't move until it is restarted.

### D8 — Sharing channel for 0005.2 + 0006 (new)
**Context:** the coordinator pushed 0002–0005.1 to `main` of `github.com/Umyerrbhatti/tablevue` (commit af01698, 12:28 UTC). 0005.2 and 0006 exist only in Idris's session.
| Option | Effort | Risk | Impact |
|---|---|---|---|
| **A. Push to a review branch, then a PR to main after QA** (recommended) | Low | Low: the team tests exactly what will be applied; full history | Unblocks Rami today |
| B. Update the private artifact bundle | Low | Medium: no diff or review trail; two sources of truth with the repo | Unblocks Rami |
| C. Push straight to main | Lowest | Medium: untested-by-QA migrations on main | — |
**After A:** Idris pushes the branch; Rami runs 160+ checks; a PR is merged to main only after QA passes.

### D9 — Private TEST copies of the patched pages (new)
**Context:** Maya's patch for all three pages is complete. Her base matches the live iPad page (body hash 41c36da2771ebe69, checked by Layla against the live artifact). Integrity hashes: guest fa3655df97c1af26, booking 99a52c924f10fbf7, iPad 11dd0b44390db550. Layla can't apply roughly 20 KB of diff by hand reliably.
| Option | Effort | Risk | Impact |
|---|---|---|---|
| **A. Approve 3 private TEST artifacts, deleted after the audit** (recommended) | Low | Low: live pages untouched; private by default | The audit runs today |
| B. Layla hand-copies the patches and checks the hashes | High | Medium: transcription errors | Slower |
| C. Skip the audit and rely on Maya's tests | None | High: no independent check before live | Not recommended |

### D6 — Guest link lifetime (refreshed: conflict)
**Conflict to resolve:** Idris's 0006 uses `guest_link_ttl_hours`, a per-restaurant setting from 1 to 168 h, default 24, and recomputes expiry when the booking time changes. Maya's client core uses **booked slot end + a 6 h grace**, with the link staying valid after arrival. These give different expiry times.
**Recommendation:** the server is the single source of truth. Use the 0006 setting (default 24 h after the slot ends). The client only displays what the server returns. Feedback uses a separate feedback-only link (as before). Ask Idris and Maya to align once Umair picks the value.

### D10 — Host access to allergy notes (new)
| Option | Guest impact | Risk |
|---|---|---|
| A. Manager-only | Hosts can't warn the kitchen at seating | Low PDPL, high safety risk |
| **B. Hosts see a flag + the note for their own restaurant's bookings today; managers edit and export** (recommended) | Allergy reaches the table | Medium, mitigated by scope, audit and consent |
| C. All staff, all bookings | Same as B | High PDPL exposure |
Tariq should review this before Umair answers. Tariq's session is currently down.

### D11–D14 — Front-end product choices (new; answer with D4)
- **D11:** Maya's booking-page text when no endpoint is configured: "Online requests aren't available yet… your details have not been sent", plus call and email buttons. **Rec: approve.** It is honest and avoids lost bookings.
- **D12:** iPad top bar under 1440 px. **Rec:** ask a host lead whether the cover counts are used during service. Default to a two-row bar if so.
- **D13:** 24 px checkbox in Services. **Rec: accept.** It is a back-office screen and meets WCAG AA.
- **D14:** demo mode. **Rec: remove from production** (QA still flags DM-guest and DM-book as reachable via `?demo=1`).

### D15, D16 — Retention specs (new, low urgency)
- **D15 (X19):** pseudonymise the staff actor on erasure and keep the role and a hashed ID so the audit stays meaningful.
- **D16 (X21):** add an offboarding path: export, then a scheduled purge after the statutory retention period. Both need the legal reviewer named in D2.

### Unchanged briefs (see 06:50 version for full tables)
- **D2 consent wording:** approve the draft as working text, legal review in parallel, Arabic version needed.
- **D3 check-in:** same business date. 0006 already implements it; Umair only needs to confirm.
- **D5 welcome:** opted-in guests only.
- **D7 floor layout:** separate 0007.

---

## Not decisions for Umair (tracked)
- **Tariq's session has failed** (last active 07:01 UTC) and **Karim's has failed** (09:02 UTC). Both need restarting by the coordinator or Umair. Until then there is no security re-check (D10, D17) and no apply prep (D1).
- `lang` attribute: the artifact publish wrapper may strip `<html lang>`. Maya sets it with a script at runtime. The audit tools may pass while the raw HTML still fails. Layla will report it as partly open (a platform limit).
- Maya's client-side check-in lockout (5 bad codes in 60 s → a 30 s lock) is a usability guard, **not** a security control. Server rate limiting (0006 `check_in_by_token`) is the control. QA must not sign off TH-02 on the client fix alone.
- `leftAt` → `completed_at`: Idris's call.
- Duplicate first-attempt sessions `session_01XJcDojxmJ8d6JX5KpeTY3w` and `session_01XJcDofwrrToEN1t3tQ8cvk` are still unarchived. Umair can archive them.
