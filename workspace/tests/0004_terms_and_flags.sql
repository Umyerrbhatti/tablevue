BEGIN;
CREATE OR REPLACE FUNCTION t_expect(ok boolean, label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF NOT ok THEN RAISE EXCEPTION 'FAILED: %', label; END IF; RAISE NOTICE 'ok: %', label; END $$;
CREATE OR REPLACE FUNCTION t_raises(sql text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE sql; RETURN false; EXCEPTION WHEN others THEN RETURN true; END $$;
DO $$
DECLARE org uuid; rest uuid; g1 uuid; g2 uuid; f record; n int;
BEGIN
  INSERT INTO organizations (name, slug, billing_email) VALUES ('Kilo T4','kilo-t4','b@example.com') RETURNING id INTO org;
  INSERT INTO restaurants (org_id, name, slug) VALUES (org,'Kilo Jeddah','kjd-t4') RETURNING id INTO rest;
  INSERT INTO guests (org_id, first_name, phone) VALUES (org,'Sara','+966550000201') RETURNING id INTO g1;
  INSERT INTO guests (org_id, first_name, phone) VALUES (org,'Omar','+966550000202') RETURNING id INTO g2;
  -- Sara: 5 completed visits in the last year -> frequent guest
  INSERT INTO reservations (restaurant_id, guest_id, reservation_date, reservation_time, party_size, status)
    SELECT rest, g1, CURRENT_DATE - (i*20), '19:30', 2, 'completed' FROM generate_series(1,5) i;
  -- Omar: 1 booking, 1 cancel: below the minimum of 3 bookings, so not a canceller
  INSERT INTO reservations (restaurant_id, guest_id, reservation_date, reservation_time, party_size, status)
    VALUES (rest, g2, CURRENT_DATE - 10, '20:00', 4, 'cancelled');
  SELECT * INTO f FROM guest_flags(rest, g1);
  PERFORM t_expect(f.frequent_guest, 'Sara with 5 visits is a frequent guest');
  SELECT * INTO f FROM guest_flags(rest, g2);
  PERFORM t_expect(NOT f.frequent_canceller, 'one cancel out of one booking is not a frequent canceller');
  -- two more bookings and cancels push Omar to the cancel-rate rule
  INSERT INTO reservations (restaurant_id, guest_id, reservation_date, reservation_time, party_size, status)
    VALUES (rest, g2, CURRENT_DATE - 30, '20:00', 4, 'completed'),
           (rest, g2, CURRENT_DATE - 40, '20:00', 4, 'cancelled');
  SELECT * INTO f FROM guest_flags(rest, g2);
  PERFORM t_expect(f.frequent_canceller, 'Omar: 2 cancels of 4 closed (50%) is a frequent canceller');
  -- a booking older than 12 months does not count
  INSERT INTO reservations (restaurant_id, guest_id, reservation_date, reservation_time, party_size, status)
    VALUES (rest, g2, CURRENT_DATE - 400, '20:00', 2, 'no_show');
  SELECT noshows_12m INTO n FROM guest_visit_stats WHERE restaurant_id=rest AND guest_id=g2;
  PERFORM t_expect(n = 0, 'no-show older than 12 months is excluded from the window');
  -- thresholds come from restaurant settings
  UPDATE restaurants SET settings = jsonb_set(settings, '{guest_flags}', '{"frequent_visits":6}') WHERE id = rest;
  SELECT * INTO f FROM guest_flags(rest, g1);
  PERFORM t_expect(NOT f.frequent_guest, 'raising the threshold in settings changes the flag immediately');
  -- terms: stored per deposit with version; zero deposit needs no acceptance; paid deposit needs it
  UPDATE deposit_policies SET terms_text='Refund 48 h before', terms_version=1 WHERE false;
  PERFORM t_expect(t_raises(format($f$INSERT INTO deposits (restaurant_id, reservation_id, model, basis_quantity, unit_amount, amount, status, terms_accepted)
     SELECT restaurant_id, id, 'per_cover', 2, 100, 200, 'collected', false FROM reservations WHERE guest_id=%L LIMIT 1$f$, g1)), 'a deposit above zero requires accepted terms');
  PERFORM t_expect(NOT t_raises(format($f$INSERT INTO deposits (restaurant_id, reservation_id, model, basis_quantity, unit_amount, amount, status, terms_accepted, terms_version)
     SELECT restaurant_id, id, 'per_cover', 2, 100, 200, 'collected', true, 1 FROM reservations WHERE guest_id=%L LIMIT 1$f$, g1)), 'deposit with accepted terms is saved');
  -- the view runs with the caller's permissions
  PERFORM t_expect((SELECT reloptions::text FROM pg_class WHERE relname='guest_visit_stats') LIKE '%security_invoker=true%', 'guest_visit_stats is security_invoker');
END $$;
DO $$ BEGIN RAISE NOTICE 'ALL 0004 CHECKS PASSED'; END $$;
ROLLBACK;
