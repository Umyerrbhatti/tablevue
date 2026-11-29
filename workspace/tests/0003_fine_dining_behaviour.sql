-- Behaviour tests for 0003. Runs in one transaction and rolls back. Any failed check raises.
BEGIN;
CREATE OR REPLACE FUNCTION t_expect(ok boolean, label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF NOT ok THEN RAISE EXCEPTION 'FAILED: %', label; END IF; RAISE NOTICE 'ok: %', label; END $$;

CREATE OR REPLACE FUNCTION t_raises(sql text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE sql; RETURN false; EXCEPTION WHEN others THEN RETURN true; END $$;

DO $$
DECLARE org uuid; rest uuid; lunch uuid; dinner uuid; staff uuid; guest uuid; res1 uuid; res2 uuid; q numeric; n int;
BEGIN
  INSERT INTO organizations (name, slug, billing_email) VALUES ('Kilo Group','kilo-test','b@example.com') RETURNING id INTO org;
  INSERT INTO restaurants (org_id, name, slug) VALUES (org,'Kilo Jeddah','kilo-jeddah') RETURNING id INTO rest;
  INSERT INTO staff_profiles (user_id, org_id, full_name) VALUES (gen_random_uuid(), org, 'Manager Test') RETURNING id INTO staff;

  -- service periods: overlap rejected, then non-overlapping accepted
  INSERT INTO service_periods (restaurant_id,name,first_seating,last_seating) VALUES (rest,'Lunch','12:00','15:30') RETURNING id INTO lunch;
  INSERT INTO service_periods (restaurant_id,name,first_seating,last_seating) VALUES (rest,'Dinner','18:00','23:30') RETURNING id INTO dinner;
  PERFORM t_expect(t_raises(format($f$INSERT INTO service_periods (restaurant_id,name,first_seating,last_seating) VALUES (%L,'Overlap','13:00','19:00')$f$, rest)), 'overlapping service on same weekday is rejected');
  PERFORM t_expect(NOT t_raises(format($f$INSERT INTO service_periods (restaurant_id,name,first_seating,last_seating,weekdays) VALUES (%L,'Friday brunch','09:00','11:00','{5}')$f$, rest)), 'non-overlapping service on a single weekday is allowed');
  PERFORM t_expect(t_raises(format($f$INSERT INTO service_periods (restaurant_id,name,first_seating,last_seating) VALUES (%L,'Bad','20:00','19:00')$f$, rest)), 'first seating must be before last seating');

  -- deposit: restaurant default per_cover 100 SAR, min party 2; dinner overrides to per_table 250
  INSERT INTO deposit_policies (restaurant_id, model, amount, min_party) VALUES (rest,'per_cover',100,2);
  q := deposit_quote(rest, lunch, 4, 1);
  PERFORM t_expect(q = 400, 'per_cover: 4 covers x 100 = 400 (lunch uses default)');
  PERFORM t_expect(deposit_quote(rest, lunch, 1, 1) = 0, 'party below min_party pays no deposit');
  INSERT INTO deposit_policies (restaurant_id, service_period_id, model, amount, min_party) VALUES (rest, dinner, 'per_table', 250, 2);
  PERFORM t_expect(deposit_quote(rest, dinner, 6, 2) = 500, 'per_table override: 2 tables x 250 = 500 (dinner)');
  PERFORM t_expect(deposit_quote(rest, dinner, 6, 1) = 250, 'per_table: 1 table = 250');
  PERFORM t_expect(deposit_quote(rest, lunch, 4, 1) = 400, 'lunch still uses restaurant default after dinner override');
  UPDATE deposit_policies SET model='fixed_per_booking', amount=3000, service_period_id=NULL WHERE restaurant_id=rest AND service_period_id IS NULL;
  PERFORM t_expect(deposit_quote(rest, lunch, 8, 1) = 3000, 'fixed_per_booking (private event) ignores party size');
  PERFORM t_expect(t_raises(format($f$INSERT INTO deposit_policies (restaurant_id, model, amount) VALUES (%L,'percent',10)$f$, rest)), 'unknown deposit model is rejected');

  -- VAT / ZATCA identity
  PERFORM t_expect(NOT t_raises(format($f$UPDATE restaurants SET vat_number='300123456789003' WHERE id=%L$f$, rest)), 'valid 15-digit KSA VAT number accepted');
  PERFORM t_expect(t_raises(format($f$UPDATE restaurants SET vat_number='12345' WHERE id=%L$f$, rest)), 'short VAT number rejected');

  -- allergens
  SELECT count(*) INTO n FROM allergen_catalog WHERE group_code='eu14';
  PERFORM t_expect(n = 14, 'EU-14 catalogue complete (14 allergens)');
  SELECT count(*) INTO n FROM allergen_catalog WHERE group_code='local';
  PERFORM t_expect(n >= 8, 'Saudi/Gulf local allergen list present');
  PERFORM t_expect((SELECT count(*) FROM allergen_catalog WHERE name_ar IS NULL OR name_ar = '') = 0, 'every allergen has an Arabic name');
  INSERT INTO guests (org_id, first_name, phone) VALUES (org,'Leilani','+966550000001') RETURNING id INTO guest;
  INSERT INTO guest_allergens (guest_id, allergen_code, severity, epipen_carried) VALUES (guest,'peanuts','anaphylaxis',true);
  PERFORM t_expect(t_raises(format($f$INSERT INTO guest_allergens (guest_id, allergen_code, severity, epipen_carried) VALUES (%L,'milk','allergy',true)$f$, guest)), 'EpiPen only allowed with anaphylaxis');
  PERFORM t_expect(t_raises(format($f$INSERT INTO guest_allergens (guest_id, allergen_code, severity) VALUES (%L,'peanuts','allergy')$f$, guest)), 'one row per guest per allergen');
  PERFORM t_expect(t_raises(format($f$INSERT INTO guest_allergens (guest_id, allergen_code, severity) VALUES (%L,'unknown_code','allergy')$f$, guest)), 'allergen must come from the catalogue');

  -- reservations, sessions, covers roll-up
  INSERT INTO reservations (restaurant_id, reservation_date, reservation_time, party_size, status, service_period_id)
    VALUES (rest, CURRENT_DATE+1, '13:00', 4, 'confirmed', lunch) RETURNING id INTO res1;
  INSERT INTO reservations (restaurant_id, reservation_date, reservation_time, party_size, status, service_period_id)
    VALUES (rest, CURRENT_DATE+1, '13:30', 2, 'completed', lunch) RETURNING id INTO res2;
  INSERT INTO reservations (restaurant_id, reservation_date, reservation_time, party_size, status, service_period_id)
    VALUES (rest, CURRENT_DATE+1, '14:00', 6, 'no_show', lunch);
  PERFORM refresh_daily_covers(rest, CURRENT_DATE+1);
  SELECT booked_covers, completed_covers, no_shows INTO n, q, n FROM daily_covers WHERE restaurant_id=rest AND service_period_id=lunch;
  PERFORM t_expect((SELECT booked_covers FROM daily_covers WHERE restaurant_id=rest AND service_period_id=lunch) = 6, 'daily covers: booked excludes no-shows (4+2)');
  PERFORM t_expect((SELECT no_shows FROM daily_covers WHERE restaurant_id=rest AND service_period_id=lunch) = 1, 'daily covers: counts the no-show');

  INSERT INTO deposits (restaurant_id, reservation_id, model, basis_quantity, unit_amount, amount, status)
    VALUES (rest, res1, 'per_cover', 4, 100, 400, 'collected');
  PERFORM t_expect(t_raises(format($f$INSERT INTO deposits (restaurant_id, reservation_id, model, basis_quantity, unit_amount, amount, status) VALUES (%L,%L,'per_cover',4,100,400,'waived')$f$, rest, res1)), 'waived deposit needs a reason');

  -- append-only and approvals
  INSERT INTO audit_log (restaurant_id, action, entity, entity_id) VALUES (rest,'test','reservation',res1);
  PERFORM t_expect(t_raises('UPDATE audit_log SET action = ''x'''), 'audit_log cannot be updated');
  PERFORM t_expect(t_raises('DELETE FROM audit_log'), 'audit_log cannot be deleted');
  INSERT INTO table_session_events (restaurant_id, reservation_id, event) VALUES (rest,res1,'seated');
  PERFORM t_expect(t_raises('DELETE FROM table_session_events'), 'session events cannot be deleted');
  PERFORM t_expect(t_raises(format($f$INSERT INTO table_session_events (restaurant_id, reservation_id, event) VALUES (%L,%L,'napkin_folded')$f$, rest, res1)), 'unknown session event rejected');
END $$;

-- final: report and roll back everything
DO $$ BEGIN RAISE NOTICE 'ALL 0003 BEHAVIOUR CHECKS PASSED'; END $$;
ROLLBACK;
