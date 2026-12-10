-- ============================================================================
-- TableVue · Migration 0007ai · Religious-diet terms seeded into allergy_terms (lead ruling 10 Dec)
-- Runs after 0007ah. Idempotent. READY FOR QA, NOT LIVE.
-- The PDPL refusal of religious-diet data in tags (religion is a special category) must not depend
-- on Karim's drafts deploying. These global terms make app.request_is_health flag them on the
-- chain alone; Karim's built-in rules still apply on top when the drafts are present (0009e).
-- Effects, by the same matcher: such tags are refused (0007ah), such guest requests are flagged
-- (text hidden from details, 30-day purge, 0007v) and the staff-note notice applies (0007ab).
-- Arabic terms are matched without \m: PostgreSQL word boundaries are locale-dependent for Arabic.
-- ============================================================================
begin;

insert into public.allergy_terms (org_id, pattern, language) values
  (null, '\mhalal',  'en'),
  (null, '\mkosher', 'en'),
  (null, '\mzabih',  'en'),   -- zabiha, zabihah
  (null, '\mjain',   'en'),   -- Jain diet
  (null, 'حلال',     'ar'),
  (null, 'كوشر',     'ar'),
  (null, 'ذبيحة',    'ar')
on conflict do nothing;

commit;
