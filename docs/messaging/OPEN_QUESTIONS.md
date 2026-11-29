# UNREVIEWED DRAFT: Guest messaging and consent (migration 0008 draft)

Status: unreviewed draft, local only. Not for staging or production.
Files: `supabase/migrations/20261129100000_messaging_consent_draft.sql`, `supabase/tests/0008_messaging_consent_draft_behaviour.sql`.
Sources used: ADR-0007 D7, D9 and D13, plus the 0006 rule that channels are WhatsApp and email only. Runbook v3.1 and Tariq's rulings were not available.
Where a rule is open, the draft takes the most restrictive option and blocks the send.

## What the draft enforces (from the sources)
- Channels: WhatsApp and email only. SMS is rejected by the templates, the send guard and the STOP handler.
- D7: `deposit_topup` and `deposit_refund` are queued only after a matching payment-provider confirmation is recorded for that deposit.
- D9: templates cannot declare health or free-text parameters, and the send guard rejects any parameter the template does not declare.
- D13: a web request that no host has linked yet gets transactional messages only, sent to the request's own contact details.
- The send guard and the STOP handler are service_role only. The outbox stores no contact details.

## Open questions for Tariq (security) and legal
| # | Question | What the draft does now |
|---|---|---|
| Q1 | Do transactional (service) messages need a recorded consent row, or do they rest on another lawful basis (the booking contract)? Can STOP withdraw service messages? | Blocks a transactional message unless the latest `service` row is granted. STOP leaves `service` alone. |
| Q2 | Which opt-out keywords count (Arabic equivalents, UNSUBSCRIBE, others)? For email, is a body keyword enough, or is a List-Unsubscribe link required? | Accepts only the exact word STOP, in any letter case. |
| Q3 | D7 says the guest is messaged only after the provider's webhook confirms the payment, but `deposit_topup` carries a pay link, so it goes out before payment. Which confirmation should gate a top-up message? | Both templates need a provider confirmation of the matching kind (topup or refund). |
| Q4 | For a web request no host has linked yet: may transactional messages go to its contact details without a consent row? Should the booking page capture service and marketing consent? | Transactional allowed, marketing and feedback blocked. |
| Q5 | One phone or email can exist in several organisations. Does a STOP opt out every organisation, or only the one whose sender number received it? | Opts out every profile with that address, across organisations (test M26: 2 profiles). |
| Q6 | Template wording, languages (Arabic and English), and the WhatsApp provider's template approval and ids. | Only keys, channels and parameter allowlists are seeded. No wording. |
| Q7 | New consent sources `whatsapp_inbound` and `email_inbound`: is the provider message id acceptable as evidence, and how long is it kept? | Evidence is `STOP <provider message id>`. |
| Q8 | Do marketing messages need quiet hours or a frequency cap? | None. |
| Q9 | How long are outbox rows (template parameters) kept, and what happens to them on erasure? | On erasure `guest_id` becomes null. No retention job. |
| Q10 | Should STOP also withdraw feedback requests? | Yes, for both channels. |
| Q11 | Does consent expire, or need re-confirming after a set period? | No expiry. |
| Q12 | Inbound webhook: who verifies the provider signature, and which provider is used? | Left to the app layer. The database function trusts its service_role caller. |
| Q13 | What counts as a "visit" for the 24-month clock? | Only a booking whose status reached arrived, seated or completed. Cancelled bookings and no-shows don't count. With no visit at all, the clock starts when the allergy was recorded. | **Decision (Umair, 2026-11-28, relayed by the coordinator): Option A, as implemented.**
| Q14 | Allergy rows saved before 0007l have no "remember" consent. Should we delete them, ask guests to re-consent, or back-fill consent from existing evidence? | The first purge deletes them (0007l deploy note). **Decision (Umair, 2026-11-28, relayed by the coordinator): hold the purge. Do not enable or schedule it in production until consent has been collected.** |
| Q15 | When does the 30-day clock start for free-text notes on a profile allergy row? | From the row's created_at. **Decision (Umair, 2026-11-28, relayed by the coordinator): Option B. LEGAL-BLOCKED.** Free-text notes on a profile allergy row are kept until the host deletes the guest; the clock starts at the guest's first seating after the reservation is confirmed. This replaces the approved 30-day rule, so it can't go live until legal signs off. Not yet in code: the draft still clears notes after 30 days. Clarified (Umair, relayed): under Option B there is no 30-day timer for profile notes. The first-seating date is recorded as the retention start, and notes are removed only when the host deletes the guest. The code is unchanged until legal signs off. |
| Q16 | Who runs the purge, and how often (pg_cron, an edge function, daily)? | Not scheduled. `app.retain_allergy_profiles()` (0007l) is service_role only. Do not enable or schedule it until Umair decides (Q13, Q15 and Q16 still open). **Decision (Umair, 2026-11-28, relayed by the coordinator): runs automatically every night at 03:00 via pg_cron. LEGAL-BLOCKED.** It stays unscheduled in the code until Umair switches it on, and the Q14 hold also applies (no run until consent has been collected). Time zone (Umair, relayed): Asia/Riyadh (UTC+3, no daylight saving), covering the first restaurant, Kilo Jeddah. Schedule string: `0 0 * * *` (00:00 UTC = 03:00 Asia/Riyadh; pg_cron uses UTC unless the server sets `cron.timezone`, and Saudi Arabia has no DST, so this stays correct all year). Planned command, NOT run: `select cron.schedule('retain_allergy_profiles', '0 0 * * *', $$select app.retain_allergy_profiles()$$);`. Before enabling, run `show cron.timezone;` on the target database: if it returns Asia/Riyadh, use `0 3 * * *` instead. I couldn't check this, because Supabase access is gated. Still open: other properties in other time zones would need their own schedule or a per-restaurant clock. |
| Q17 | Data location: the TableVue Supabase project (`xlgozqxkzwrbzrtiqvnc`) is hosted in ap-northeast-1 (Tokyo) and stores Saudi guests' personal and allergy data. Is that acceptable under PDPL? | **Decision (Umair, 29 Nov 2026, relayed by the coordinator): legal has accepted the Tokyo location for now. It may be revisited, and the project can be moved to another region later.** This does not cover the retention rules (Q13–Q16) or the guest blacklist (0007m), which stay LEGAL-BLOCKED until a separate legal sign-off. |

## Found outside this scope
- `tests/0006_1_expire_on_arrival_behaviour.sql` Q07 fails on the current schema, with or without this draft. `run_all.sh` does not run that suite.

> **29 Nov 2026:** draft 0008b was retired. The review branch's 0007l (`20261128100000_health_data_retention.sql`) implements the same rules, including the `health_data_allergy_profile` consent, and supersedes it. Q13–Q16 now refer to 0007l. pg_cron isn't installed on the TableVue project, and `cron.timezone` is GMT.
