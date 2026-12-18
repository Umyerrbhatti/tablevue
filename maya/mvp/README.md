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

## Check-in contract (Karim, docs/checkin/CHECKIN_CONTRACT.md @46e27a5)
- Lookup sends `p_restaurant_id, p_token`; confirm adds `p_count`, `p_idempotency_key` (new per tap, reused on retry) and `p_device_id` (persisted per iPad).
- `locked {retry_after_s}`: the code box and Look up are disabled with a live countdown taken from the server's retry time; find-by-name stays available.
- Host stand shows the first name only.

## Phone reveal (lead, P1b option B, 8 Dec)
- Only a manager or owner can reveal the full number (Show / Show to edit), and every reveal is logged. Hosts see the masked number with "Manager can show". Gated on `S.user.role`; the portal uses `PORTAL_ROLE` from auth.

## Floor status (Layla prototype, gap 1)
- Colour is never the only signal: each table shows a glyph + word (○ Available, ◐ Reserved, ▲ Arrived, ● Occupied, ◍ Cleaning, ✕ Out of service) on the tile, in the legend, and in the aria-label (with the first name when booked). On small tables with long names, the seated time moves to the popup.

## Server contracts (8 Dec)
- Move reasons come from the server list (Idris; lead ruling): a plain move sends `service_flow`, combine sends `combine_party`, undo sends `staff_error`. Anything else gets `invalid_reason_code`. `MOVE_RPC_LIVE=false` until the RPC is pushed.
- Phone reveal (Idris 0007aa @701b530): from a booking, `reveal_guest_phone(p_reservation_id)`; from a guest profile, `reveal_guest_contact(p_guest_id, p_reason)`, where the manager picks a reason (call_guest, confirm_booking, service_recovery, guest_request, data_request). `not_found` shows "Not available". `REVEAL_RPC_LIVE=false` until 0007aa is approved. In production the display reads `phone_last4` / `has_email` only.
- Portal uses the same reveal contract (PortalAPI.revealContact, REVEAL_RPC_LIVE=false). The guest header shows "Email on file" and never loads the address. The send-link dialog no longer pre-fills the email: blank sends to the address on file, and a typed address replaces it. In the prototype the guest-name key stands in for `guests.id`; production passes `guests.id`.

## Floor and dashboard (Layla prototype, gaps 2–5)
- Gap 2: a seated table's popup has "Complete and free table". It needs two taps (there is no undo for completion), uses the same server rule (refused with no arrivals), and marks the table for cleaning.
- Gap 3: chips under the dashboard tiles for Completed, Cancelled and Walk-ins, with counts; tapping again returns to All.
- Gap 4: result rows show "Deposit: <status>" and up to 3 tags (the Allergy tag is left out because the ! glyph covers it; never request text).
- Gap 5: Add table shows a live "<tables>: N seats for P · add M more" while short; confirm appears only once there are enough seats.

## Health text in tags (Rami G4c; lead ruling 10 Dec)
- A tag that matches the allergy check (e.g. "Peanut allergy", "Gluten-free") is refused when added, with "add it in the allergy panel, per seat". The client calls the server check before saving (stubbed until 7b21a93 lands). Nothing yet stops a tag written by another path until the server applies the same check on the tags write.
- Religious diet (halal, kosher, zabiha, حلال) is refused in tags, per the lead's 10 Dec PDPL ruling (special category).
- Tag scope only (lead, final ruling 10 Dec): a request that mentions halal, kosher or zabiha is NOT flagged and its text is not hidden. Allergy and health request flags still block seating until resolved.
- Both checks go through `check_health_text(p_restaurant_id, p_text, p_context)` (Idris 32f4eb8; boolean only; default 'request'; other contexts raise invalid_context). The tag adder sends 'tag', which the server also enforces on save (health_like_tag), so the client warning is UX only. The save-time request warning sends 'request'. It is advisory and never blocks seating, and if the call fails it falls back to the local mirror. The production call path is wired: with `HealthAPI.live` on and the app's supabase-js client injected as `window.TV_SUPABASE`, both checks call `rpc('check_health_text', {p_restaurant_id, p_text, p_context})`. The server's boolean is followed, and error codes are kept (P0002, 22023, TV429). With no client, tags are refused and the request warning falls back. Off in this prototype (no client here). It was checked against Idris 32f4eb8 (migration 0009f, marked READY FOR QA, NOT LIVE). The local lists stay until both paths run live in the app. The refusal reads "…use the allergy & dietary panel, per seat".
- New tags go through `check_health_text(p_restaurant_id, p_text)` (Idris B3; HealthAPI, `HEALTH_RPC_LIVE=false` until 7b21a93 is pushed). The stub answers with the local mirror. A failed check refuses the tag (fail closed). The refusal uses the server wording: "Health and dietary details belong in the per-seat allergy and dietary panel, not in tags."
- The client term lists are aligned with the server union matcher (app.tv_has_health_words). `applyAllergyTerms()` / `ALLERGY_TERMS_LIVE=false` will load get_allergy_terms() as the single source once Idris ships it.
- Any existing health-like tag shows only as "! Health tag · see allergy panel" (rows, lists, drawer, guest profile), and it is left out of search and of the returning-guest hint. Same on the iPad and the portal. The plain "Allergy" marker tag is unchanged.

## Staff creation form (owner, portal) — built to Idris's proposed staff-invite contract, not wired
- Settings → Team Access → "+ Add staff member": full name (1–80), email, optional Saudi mobile, role, and access mode.
- If a mobile is given, "why we keep this number" (shift contact / emergency call-out) is required (phone_purpose). Clearing the mobile clears it.
- Access mode: email invite (default) or hand over in person. Handover shows the one-time password once on its own screen, with Copy and Done, plus "must choose a new password at first sign-in" (display only; the server enforces it) and when it stops working (expires_at, 72h). An invite confirms the address and when the link stops working (invite_expires_at, 24h). It is never kept in app state or drafts, never logged, and Done wipes it from the page.
- Roles come from data (`PortalStaffAPI.listStaffRoles` → restaurant_roles; host and manager are seeded, owners may add custom ones), with loading, empty and failed states. System roles are labelled in the app by role_key (EN + AR). Custom roles use display_name and display_name_ar (nullable): Arabic is shown when present, otherwise English only.
- The entry point is shown by permission key, not role name: `get_my_permissions(p_restaurant_id)` → text[], gated on "roles.manage", which only org owners hold (Idris, 17 Dec). The server enforces owner-only regardless. "staff.assign" (owners and managers) is for changing roles of existing staff, not this form. If the permissions fail to load, it stays hidden (fail closed), and the form also refuses to open without the key.
- Live path (`STAFF_RPC_LIVE=false`): `TV_SUPABASE.functions.invoke('staff-invite', {body})` with {restaurant_id, full_name, email, phone_e164?, phone_purpose?, role, mode}. Server errors map to fields in EN/AR: duplicate_email → email, role_not_allowed → role, invalid_name → name, invalid_phone → mobile, phone_purpose_required → purpose; not_owner, rate_limited and unknown errors go to the summary. Off here: Save keeps a local draft and says nothing was sent.
- Arabic messages keep numbers left-to-right (`<bdi dir="ltr">`).
- `tests/test-staff-form.js` 32/32; screenshots in `tests/staff-form-errors.png` and `tests/staff-form-mobile.png`.

## Roles & permissions (owner, portal) — built to Idris's contract on main 251ab05, not wired
- Settings → "Roles & permissions", shown only with roles.manage (org owners). Built-in Manager and Host are read-only; custom roles can be edited, assigned and deleted.
- The catalogue is read at runtime from public.permission_keys (key, restricted, description): 21 keys, 16 tickable and 5 restricted (contact.reveal_full, health.read_slip_records, health.delete_allergy_data, audit.read_activity, roles.manage). Labels and groups are in the app by key, EN + AR (Bookings and covers, Floor, Guests, Billing, Settings and integrations, Staff, Restricted). A key with no app label shows its server description under "Other".
- Restricted rows are greyed out and can't be ticked, with "Only the Manager role holds this" (roles.manage: "Only the owner holds this"). They are never sent. staff.assign is tickable, with the hint that holders can't hand out Manager or roles with keys they lack.
- The role key is generated from the name and must match ^[a-z][a-z0-9_]{1,31}$ (shown as "Role ID"). Reserved names are refused by exact match only (Umair, Option 1): "General Manager" and "Co-owner" are allowed. Arabic custom-role names come with 0007as; until then custom roles show their English name.
- RPCs (drafts while `ROLES_RPC_LIVE=false`): create_role, set_role_permissions (full replace of the ticked set), rename_role, delete_role, assign_staff_role. Errors map to EN/AR on the right field or the summary: 23505, reserved_role_key/label, restricted_permission, unknown_permission, roles_owner_only, cannot_assign_role, system_role_immutable, role_in_use, not_found.
- Role in use: editing shows "N staff have this role; changes apply next time". Delete asks for a new role for each holder, then calls assign_staff_role for each, then delete_role.
- `tests/test-roles.js` 30/30; screenshots in `tests/roles-editor.png` and `tests/roles-editor-mobile.png`.

## Tests
- `host-scan-seat/test-mvp.js` 48/48 (adds contract checks: request shape, first name, key reuse on retry, new key on count change, device_id, lockout and unlock; phone search matches trailing 3–4 digits only). Rami's qa/ui/rq-mvp.js 19/19, rq-ipad 16/16, rq-gate 9/9.
- Existing suites: test-server-flow 44/44, test-pdpl-health 56/56, embed 17/17, dismiss 6/6, print 8/8, servers-tab 0, parity 9/9, portal pdpl 26/26, test-conf 97/97 (with GUEST=host-patches/guest-patched.html), test-v4 54/54, checkin-limit 9/9, core 110, v3-regression 0 fails; audits clean (the one 24px Services input was already there).
- `host-scan-seat/ipad-host.body.html` = `tail -n +2 ipad-host-full.html`, sha256 6dda0ba016d9…; `ipad-mvp.body.patch` is against c96711f, and the live-base patch applies cleanly.
