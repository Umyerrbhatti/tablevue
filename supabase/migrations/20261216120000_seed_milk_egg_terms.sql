-- ============================================================================
-- TableVue · Migration 0007an · Seed milk and egg as global allergy terms (chain = drafts)
-- Runs after 0007am. Idempotent. READY FOR QA, NOT LIVE.
-- Karim's built-in list (drafts) already treats milk and eggs as health words; the chain's
-- allergy_terms did not, so "halalmilk"/"jaineggs" (Rami TG7f) and plain "milk"/"eggs" were flagged
-- only with the drafts. Seeding them makes both configurations agree. This widens what the chain
-- flags (fails closed), as already accepted for the union: "coconut milk" is flagged.
-- Arabic egg (بيض) is NOT seeded: without a word boundary it matches أبيض / بيضاء (white).
-- ============================================================================
begin;
-- An earlier local draft seeded an unanchored '\mmilk'; replace it if present.
delete from public.allergy_terms where org_id is null and pattern = '\mmilk';
insert into public.allergy_terms (org_id, pattern, language) values
  (null, '\mmilk\M',   'en'),   -- whole word, as Karim's built-in list: not milkshake / Milky Way / milkfish
  (null, '\meggs?\M',  'en'),
  (null, 'حليب',       'ar')
on conflict do nothing;
update public.reservations r set guest_request_flagged = not r.guest_request_flagged
 where r.guest_request is not null and r.guest_request_purged_at is null
   and r.guest_request_flagged is distinct from app.request_is_health(r.org_id, r.guest_request);
commit;
