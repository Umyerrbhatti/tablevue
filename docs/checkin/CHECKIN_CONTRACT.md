# Check-in call contract (server side) — for the iPad client wrapper

Owner of the server functions: Karim. Owner of the client wrapper: Maya (lead decision, 7 Dec).
Server source: `check_in_by_token` in `20261207100000_checkin_lockout_create_reservation.sql` (lockout) over
`app.check_in` in `20261127150000_approval_and_checkin_hardening.sql`. `record_arrival` is unchanged.
Status: UNREVIEWED DRAFT on `karim/mvp-messaging-checkin-create`; gated by Rami's counts and Tariq.

## 1. Calls

| Step | RPC | Arguments |
|---|---|---|
| Scan (lookup, changes nothing) | `check_in_by_token` | `p_restaurant_id`, `p_token` |
| Confirm arrivals | `check_in_by_token` | `p_restaurant_id`, `p_token`, `p_count`, `p_idempotency_key`, `p_device_id` (optional, ≤ 64 chars) |
| Desk (no QR) | `record_arrival` | unchanged |

- `p_count` = how many guests arrive **now** (1 or more), not the running total.
- `p_idempotency_key` = 8–100 chars, **new per confirm tap**, and **reused on every retry of that same tap**
  (network retry, double tap). Suggested: a UUID created when the host taps Confirm.
- Always send `p_device_id` on confirm (stable per iPad). It keys the device lockout.

## 2. Responses (all JSON objects with `result`)

### Payload shape (returned by lookup and by successful/partial confirms)
```json
{ "result": "<see below>", "reservation_id": "uuid", "guest_first": "Sara",
  "party_size": 4, "arrived_count": 2, "remaining": 2, "tables": ["T8","T9"] }
```
`guest_first` can be null (no guest record). Never show more than the first name at the host stand.

### Lookup (`p_count` omitted)
| `result` | Shape | Meaning / UI |
|---|---|---|
| `ready` | payload | Confirmed, nobody arrived yet. Ask "how many are here?" |
| `partial` | payload | Some arrived; `remaining` > 0. |
| `already_arrived` | payload | Everyone arrived, not seated yet. |
| `seated` | payload | Everyone arrived and seated. |
| `not_confirmed` | payload | Booking is pending/booked. Host must confirm the booking first. |
| `completed` | payload | Visit finished. |
| `wrong_day` | `{result, booking_date}` | Valid token for another business day. Show the date only. |
| `not_found` | `{result}` | Unknown, expired, revoked, cancelled, no-show or another restaurant. **Always the same reply** (the server logs the real reason). |
| `locked` | `{result, retry_after_s}` | Too many failed scans. See §3. |

### Confirm (`p_count` given)
| `result` | Shape | Meaning / UI |
|---|---|---|
| `arrived` | payload | Whole party now arrived. |
| `partial` | payload | Counted; `remaining` > 0. |
| `over_party` | payload | `p_count` < 1 or more than `remaining`. Nothing changed. |
| `not_confirmed` / `completed` | `{result}` | Nothing changed. |
| `idempotency_conflict` | `{result}` | Same key reused with a **different** count. Nothing changed. Create a new key only if the host really changed the count. |
| `wrong_day`, `not_found`, `locked` | as in lookup | Nothing changed. |

A retry with the **same key and same count** returns the current payload (no double counting).

## 3. Lockout (server)
- 5 `not_found` failures within 60 s at a restaurant, by the **same staff user** or the **same device**,
  lock check-in there for **30 s after the last failure**.
- While locked, both lookup and confirm return `{"result":"locked","retry_after_s":N}` (N = 1–30) and change nothing,
  even for a valid token. Show a countdown; do not auto-retry before N seconds.
- Other hosts on other devices are not affected. service_role is never locked.
- Keep the client-side `CHECKIN_LIMIT` as a UX hint only; the server is the control.

## 4. Errors (raised, not `result`)
| SQLSTATE | Message | When |
|---|---|---|
| `42501` | `no access to restaurant` | Caller has no host role at `p_restaurant_id`. |
| `22023` | `count and idempotency key are required` | Confirm without `p_count`, or key missing / not 8–100 chars. |
| `TV429` | `rate_limited` | More than 30 check-in calls per minute by this user (any result). |
