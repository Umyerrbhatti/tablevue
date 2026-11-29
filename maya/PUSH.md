# Maya work — branch notes

Repo: Umyerrbhatti/tablevue · Branch: workspace/maya-host-scan-seat · NOT main, NOT the database branch.

This content is on branch `workspace/maya-host-scan-seat` (created from `origin/main`). To review locally:

```bash
git fetch origin workspace/maya-host-scan-seat
git switch workspace/maya-host-scan-seat
```

Contents
- maya/portal-v4/ — portal v4 build (index.html, tablevue-core.js 1.4.0, qrcode.js), tests, PRODUCTION-NOTES.md
- maya/host-patches/ — patched iPad/guest/booking pages + body patches against live artifacts, test scripts
- maya/host-scan-seat/ — iPad scan→arrive→seat build, now server-aligned (ipad-host.body.html, body sha256 876eda5d737f…), patches, test-server-flow.js (29 checks; old test-seat-flow.js retired), screenshots

Nothing here is deployed.

## Server alignment (host-scan-seat, 28 Nov)
HostAPI stubs mirror the server contracts one-to-one (same arguments, rules, result shapes); production swaps each body for one `supabase.rpc()` call.
- Statuses canonical only: pending, booked, confirmed, arrived, seated, completed, cancelled, no_show. Course progress is `r.stage` (appetizer…paid) on a seated booking, never a status.
- Arrivals by count: scan = `check_in_by_token(token)` lookup, then `check_in_by_token(token, count, key)`; desk / Add arrivals = `record_arrival(id, +n, key)`; undo = `record_arrival(id, −n, key, 'host_error')`; the stub only accepts the server's reason codes host_error / guest_left / duplicate_scan / other (anything else is refused like the 23514 check). Partial "2 of 6" → status arrived; back to 0 → confirmed (server trigger).
- Seating: `seat_reservation(id, table_ids[], key)`; one key per attempt, reused on retry (replay), cleared on change. Floor: green fits alone, amber dashed = free but too small (combinable), dimmed = blocked/occupied/conflict with reason. Capacity uses arrived_count if > 0, else party_size; seats_min only for single tables.
- Undo seat: `undo_seat(id, reason_code)` with wrong_table / wrong_party / guest_moved / staff_error; 60 s server window (UI bar 8 s); same staff or manager/owner; refused once a course is fired.
- Patches: server-align.body.patch (vs previous branch head), ipad-host-vs-live-1795674870.body.patch (vs live iPad base, verified to apply cleanly).
- Not done here: wiring the real supabase client / auth.uid; device_id; walk-ins through the RPCs; portal check-in parity now differs for partial arrivals (portal still marks the whole party).
