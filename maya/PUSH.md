# Maya work — branch notes

Repo: Umyerrbhatti/tablevue · Branch: workspace/maya-host-scan-seat · NOT main, NOT the database branch.

This content is on branch `workspace/maya-host-scan-seat` (created from `origin/main`). To review locally:

```bash
git fetch origin workspace/maya-host-scan-seat
git switch workspace/maya-host-scan-seat
```

Contents
- maya/portal-v4/ — portal v4 build (index.html, tablevue-core.js 1.5.0, qrcode.js), tests, PRODUCTION-NOTES.md
- maya/host-patches/ — patched iPad/guest/booking pages + body patches against live artifacts, test scripts
- maya/host-scan-seat/ — iPad scan→arrive→seat build, now server-aligned (ipad-host.body.html, body sha256 3b0dadda84c3… at the feat/mvp-floor-search-checkin head; regenerated from ipad-host-full.html with `tail -n +2`), patches, test-server-flow.js (44 checks), test-mvp.js, test-pdpl-health.js, screenshots

Nothing here is deployed.

## Server alignment (host-scan-seat, 28 Nov)
HostAPI stubs mirror the server contracts one-to-one (same arguments, rules, result shapes); production swaps each body for one `supabase.rpc()` call.
- Statuses canonical only: pending, booked, confirmed, arrived, seated, completed, cancelled, no_show. Course progress is `r.stage` (appetizer…paid) on a seated booking, never a status.
- Arrivals by count: scan = `check_in_by_token(token)` lookup, then `check_in_by_token(token, count, key)`; desk / Add arrivals = `record_arrival(id, +n, key)`; undo = `record_arrival(id, −n, key, 'host_error')`; the stub only accepts the server's reason codes host_error / guest_left / duplicate_scan / other (anything else is refused like the 23514 check). Partial "2 of 6" → status arrived; back to 0 → confirmed (server trigger).
- Seating: `seat_reservation(id, table_ids[], key)`; one key per attempt, reused on retry (replay), cleared on change. Floor: green fits alone, amber dashed = free but too small (combinable), dimmed = blocked/occupied/conflict with reason. Capacity uses arrived_count if > 0, else party_size; seats_min only for single tables.
- Undo seat: `undo_seat(id, reason_code)` with wrong_table / wrong_party / guest_moved / staff_error; 60 s server window (UI bar 8 s); same staff or manager/owner; refused once a course is fired.
- Patches: server-align.body.patch (vs previous branch head), ipad-host-vs-live-1795674870.body.patch (vs live iPad base, verified to apply cleanly).
- Walk-ins (iPad, 29 Nov): "Seat now" and waitlist seating run createWalkIn → record_arrival(whole party) → seat_reservation, with the same undo_seat. A refused seat leaves the walk-in in Arrived with seat mode open; a waitlist entry is removed only once seated.
  **Server gap (Rami/Karim):** there is no create_walk_in RPC. The stub creates a confirmed booking with source walk_in (server test S17 models it this way); production needs either RLS insert on reservations for staff or a create_walk_in RPC.
- Portal check-in by count (core 1.5.0, 29 Nov): code lookup no longer marks anyone arrived; the host confirms a count (default all remaining), partial "2 of 6" supported, Undo sends host_error. The Today/drawer "Arrived" opens the same count; "Add arrivals" on partially arrived bookings; booked bookings no longer show Arrived (server refuses them). TVCore.recordArrival / arrivedCount / ARRIVAL_REASONS mirror record_arrival. Parity test vs the iPad: 9/9 (outcome, arrived_count, status).
- Not done here: wiring the real supabase client / auth.uid; device_id. Portal 'Seat' button still sets status directly (not in this scope).
