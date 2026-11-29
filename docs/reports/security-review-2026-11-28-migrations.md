# Security review: supabase/migrations (0005.2 to 0007h)

- Reviewer: Tariq (Security and Privacy)
- Branch reviewed: `db/0005.2-0006-hardening-guest-links` @ `834391f`
- Scope: RLS, grants, guest-link token design, manager approval codes, audit redaction
- Method: static reading of the SQL only. Nothing was executed or applied to a database. Each finding needs a regression test to confirm it.

## High

### H-1: Guest erasure fails for any guest with a health note (PDPL)

- `20261127130000_partial_arrivals.sql:582`: `reservation_health_notes.consent_id` is `NOT NULL` and references `consents(id)` with no `ON DELETE` clause, so the default `NO ACTION` applies.
- `consents` cascade-deletes from `guests` (`20261125080000_fine_dining_p1.sql:574`).
- `erase_guest` (`20261126070000_fix_erasure_append_only.sql`) deletes the guest. The cascade then tries to delete the consent, the foreign key from the health note blocks it (error 23503), and the whole erasure rolls back.
- This happens even for notes that were already purged, because purging never clears `consent_id`.
- Even if the delete went through, `erase_guest` never purges health notes on the guest's reservations.

**Fix:** in `erase_guest`, set `app.health_purge = 'on'` and purge notes where `reservation_id = any(v_res)`. Make `consent_id` nullable after a purge, either with `ON DELETE SET NULL` plus `CHECK (purged_at IS NOT NULL OR consent_id IS NOT NULL)`, or by clearing it in the purge.

**Test:** erase a guest who has a health note, both unpurged and purged.

## Low

### L-1: Health notes can be deleted without an audit record

`app.health_notes_protect` allows a `DELETE` when `pg_trigger_depth() > 1`. That means an owner deleting a reservation (allowed by the `res_delete` policy, owner only) cascades its health notes away. `app.health_notes_audit` covers only `INSERT` and `UPDATE`, so the delete leaves no audit row.

**Fix:** add `AFTER DELETE` to the audit trigger, or block reservation deletes while unpurged notes exist.

### L-2: Approval codes are easy to reverse

The stored hash is an unsalted `sha256(reservation_id:new_size:6-digit code)`. Anyone who can read `manager_approvals` (service_role, backups) can recover a live code in milliseconds. The 5-minute expiry and single use limit the impact.

**Fix:** use `app.hash_key` (HMAC with the pepper, already in place).

### L-3: The approval lockout can be used to block work

Any host can submit 5 wrong codes, which locks party-size changes on that reservation for 15 minutes and voids its live codes.

**Fix:** accept the risk, or count failures and void codes per staff member.

## Checked and holding up

- **Guest tokens:** 128 bits from `gen_random_bytes`, only the SHA-256 is stored. A tombstone trigger prevents reviving, extending or deleting a token. RLS is on with no policies and no grants, and `TRUNCATE` is guarded. Each lookup is bound to `restaurant_id`. Check-in requires the host role and is rate limited. The guest page requires `revoked_at IS NULL` and returns a minimal payload after a partial arrival.
- **Approval codes:** M-3 (a code is bound to the reservation and the new size) and M-4 (lockout, failures returned rather than raised) are still present in the latest `change_party_size` (0007f). The lockout race is closed by `SELECT ... FOR UPDATE` on the reservation. Self-approval is blocked, and the approver is re-checked as a current manager at redemption. The old `grant_manager_approval(uuid, text)` is dropped.
- **Grants:** `EXECUTE` is an allowlist. `TRUNCATE`, `REFERENCES` and `TRIGGER` are revoked, including in default privileges. `is_service()` checks the role. `app.secrets` and the pepper are locked down.
- **Audit:** sensitive keys are stored only as present/changed plus length. `reason` and `waived_reason` are covered (0007g). The text allowlist matches the R2 rule that settings hold no secrets. `health_notes_audit` stores no health content. The redaction setting only allows writing `{"redacted": true}`. The `LIKE` match in `erase_guest` covers composite row keys.

## Decision to record

The one-time clean-up in 0007e and 0007g replaced the whole `changes` object of each affected audit row, so the non-sensitive fields in those rows were lost too. This is acceptable, but it should be recorded as a deliberate decision.
