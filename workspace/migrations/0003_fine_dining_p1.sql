-- ================================================================
-- 0003 · Fine-dining P1: service periods, dynamic deposits, allergens (EU-14 + Saudi local + dietary),
-- audit, session events, payments/comps/splits, ZATCA fields, consents, daily covers.
-- Idempotent: safe to run more than once. Additive except one column default on restaurants.
-- ================================================================
BEGIN;

-- ---------- Saudi tax identity (ZATCA) on the restaurant ----------
ALTER TABLE restaurants ADD COLUMN IF NOT EXISTS cr_number  TEXT;
ALTER TABLE restaurants ADD COLUMN IF NOT EXISTS vat_number TEXT;
ALTER TABLE restaurants ADD COLUMN IF NOT EXISTS vat_rate   NUMERIC(5,4) NOT NULL DEFAULT 0.15;
ALTER TABLE restaurants DROP CONSTRAINT IF EXISTS restaurants_vat_number_format;
ALTER TABLE restaurants ADD CONSTRAINT restaurants_vat_number_format
  CHECK (vat_number IS NULL OR vat_number ~ '^3[0-9]{13}[0-9]$');  -- KSA VAT: 15 digits, starts with 3

-- ---------- Service periods (Morning / Lunch / Dinner ...) ----------
CREATE TABLE IF NOT EXISTS service_periods (
  id                       UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id            UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  name                     TEXT NOT NULL,
  weekdays                 SMALLINT[] NOT NULL DEFAULT '{0,1,2,3,4,5,6}',  -- 0 = Sunday
  first_seating            TIME NOT NULL,
  last_seating             TIME NOT NULL,
  slot_minutes             SMALLINT NOT NULL DEFAULT 15 CHECK (slot_minutes IN (15,30,60)),
  covers_cap_per_30        SMALLINT NOT NULL DEFAULT 30 CHECK (covers_cap_per_30 > 0),
  default_duration_mins    SMALLINT NOT NULL DEFAULT 90 CHECK (default_duration_mins > 0),
  sort_order               SMALLINT NOT NULL DEFAULT 0,
  active                   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at               TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CHECK (first_seating < last_seating),
  UNIQUE (restaurant_id, name)
);

-- A weekday cannot have two overlapping active service periods.
CREATE OR REPLACE FUNCTION service_periods_no_overlap() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.active AND EXISTS (
    SELECT 1 FROM service_periods o
    WHERE o.restaurant_id = NEW.restaurant_id AND o.id <> NEW.id AND o.active
      AND o.weekdays && NEW.weekdays
      AND NEW.first_seating < o.last_seating AND o.first_seating < NEW.last_seating
  ) THEN
    RAISE EXCEPTION 'service period "%" overlaps another active service on the same weekday', NEW.name
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_service_periods_no_overlap ON service_periods;
CREATE TRIGGER trg_service_periods_no_overlap BEFORE INSERT OR UPDATE ON service_periods
  FOR EACH ROW EXECUTE FUNCTION service_periods_no_overlap();

ALTER TABLE reservations ADD COLUMN IF NOT EXISTS service_period_id UUID REFERENCES service_periods(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_res_service ON reservations(restaurant_id, reservation_date, service_period_id);

-- ---------- Deposit policy: dynamic per restaurant, optionally per service ----------
-- model: none | per_cover | per_table | fixed_per_booking (use for private events)
CREATE TABLE IF NOT EXISTS deposit_policies (
  id                    UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id         UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  service_period_id     UUID REFERENCES service_periods(id) ON DELETE CASCADE,   -- NULL = restaurant default
  model                 TEXT NOT NULL DEFAULT 'none'
                          CHECK (model IN ('none','per_cover','per_table','fixed_per_booking')),
  amount                NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
  currency              CHAR(3) NOT NULL DEFAULT 'SAR',
  min_party             SMALLINT NOT NULL DEFAULT 1 CHECK (min_party >= 1),   -- deposit applies from this party size
  refund_before_hours   SMALLINT NOT NULL DEFAULT 48 CHECK (refund_before_hours >= 0),
  forfeit_on_no_show    BOOLEAN NOT NULL DEFAULT TRUE,
  no_show_fee           NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (no_show_fee >= 0),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE NULLS NOT DISTINCT (restaurant_id, service_period_id)
);

-- Quote the deposit for a booking. Service-level policy wins over the restaurant default.
CREATE OR REPLACE FUNCTION deposit_quote(p_restaurant UUID, p_service UUID, p_party INT, p_tables INT)
RETURNS NUMERIC LANGUAGE plpgsql STABLE AS $$
DECLARE pol deposit_policies%ROWTYPE;
BEGIN
  SELECT * INTO pol FROM deposit_policies
   WHERE restaurant_id = p_restaurant AND service_period_id = p_service;
  IF NOT FOUND THEN
    SELECT * INTO pol FROM deposit_policies
     WHERE restaurant_id = p_restaurant AND service_period_id IS NULL;
  END IF;
  IF NOT FOUND OR pol.model = 'none' OR p_party < pol.min_party THEN RETURN 0; END IF;
  RETURN CASE pol.model
    WHEN 'per_cover'         THEN pol.amount * p_party
    WHEN 'per_table'         THEN pol.amount * GREATEST(p_tables, 1)
    WHEN 'fixed_per_booking' THEN pol.amount
  END;
END $$;

CREATE TABLE IF NOT EXISTS deposits (
  id                UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id     UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  reservation_id    UUID NOT NULL REFERENCES reservations(id) ON DELETE RESTRICT,
  model             TEXT NOT NULL CHECK (model IN ('none','per_cover','per_table','fixed_per_booking')),
  basis_quantity    SMALLINT NOT NULL CHECK (basis_quantity >= 0),          -- covers or tables used
  unit_amount       NUMERIC(10,2) NOT NULL CHECK (unit_amount >= 0),
  amount            NUMERIC(10,2) NOT NULL CHECK (amount >= 0),
  currency          CHAR(3) NOT NULL DEFAULT 'SAR',
  status            TEXT NOT NULL DEFAULT 'required'
                      CHECK (status IN ('required','collected','refunded','forfeited','applied','waived')),
  method            TEXT CHECK (method IN ('cash','mada','visa_mastercard','apple_pay','bank_transfer','link')),
  external_ref      TEXT,
  waived_reason     TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CHECK (status <> 'waived' OR waived_reason IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS idx_deposits_res ON deposits(reservation_id);
CREATE INDEX IF NOT EXISTS idx_deposits_status ON deposits(restaurant_id, status);

-- ---------- Allergen catalogue: EU-14 + Saudi/Gulf local + dietary (English and Arabic) ----------
CREATE TABLE IF NOT EXISTS allergen_catalog (
  code          TEXT PRIMARY KEY,
  group_code    TEXT NOT NULL CHECK (group_code IN ('eu14','local','dietary')),
  name_en       TEXT NOT NULL,
  name_ar       TEXT NOT NULL,
  sort_order    SMALLINT NOT NULL DEFAULT 0,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE
);
INSERT INTO allergen_catalog (code, group_code, name_en, name_ar, sort_order) VALUES
  ('gluten','eu14','Cereals with gluten (wheat, barley, rye, oats)','الحبوب المحتوية على الغلوتين',1),
  ('crustaceans','eu14','Crustaceans (shrimp, crab, lobster)','القشريات (الروبيان، السرطان، الكركند)',2),
  ('eggs','eu14','Eggs','البيض',3),
  ('fish','eu14','Fish','الأسماك',4),
  ('peanuts','eu14','Peanuts','الفول السوداني',5),
  ('soy','eu14','Soybeans','فول الصويا',6),
  ('milk','eu14','Milk and lactose','الحليب واللاكتوز',7),
  ('tree_nuts','eu14','Tree nuts (almond, walnut, cashew, hazelnut)','المكسرات (اللوز، الجوز، الكاجو، البندق)',8),
  ('celery','eu14','Celery','الكرفس',9),
  ('mustard','eu14','Mustard','الخردل',10),
  ('sesame','eu14','Sesame','السمسم',11),
  ('sulphites','eu14','Sulphur dioxide and sulphites','ثاني أكسيد الكبريت والكبريتيات',12),
  ('lupin','eu14','Lupin','الترمس',13),
  ('molluscs','eu14','Molluscs (mussels, oysters, squid)','الرخويات (بلح البحر، المحار، الحبار)',14),
  ('dates','local','Dates and date syrup','التمر ودبس التمر',20),
  ('cardamom','local','Cardamom','الهيل',21),
  ('saffron','local','Saffron','الزعفران',22),
  ('ghee','local','Ghee (clarified butter)','السمن البلدي',23),
  ('rose_water','local','Rose water','ماء الورد',24),
  ('tahini','local','Tahini (sesame paste)','الطحينة',25),
  ('pine_nuts','local','Pine nuts','الصنوبر',26),
  ('honey','local','Honey','العسل',27),
  ('halal_only','dietary','Halal only','حلال فقط',40),
  ('no_pork_gelatin','dietary','No pork or gelatin','بدون لحم خنزير أو جيلاتين',41),
  ('no_alcohol_food','dietary','No alcohol in food','بدون كحول في الطعام',42),
  ('vegetarian','dietary','Vegetarian','نباتي',43),
  ('vegan','dietary','Vegan','نباتي صرف (فيغان)',44)
ON CONFLICT (code) DO UPDATE SET group_code = EXCLUDED.group_code, name_en = EXCLUDED.name_en,
  name_ar = EXCLUDED.name_ar, sort_order = EXCLUDED.sort_order;

CREATE TABLE IF NOT EXISTS guest_allergens (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  guest_id        UUID NOT NULL REFERENCES guests(id) ON DELETE CASCADE,
  allergen_code   TEXT NOT NULL REFERENCES allergen_catalog(code),
  severity        TEXT NOT NULL DEFAULT 'allergy'
                    CHECK (severity IN ('preference','intolerance','allergy','anaphylaxis')),
  epipen_carried  BOOLEAN NOT NULL DEFAULT FALSE,
  source          TEXT NOT NULL DEFAULT 'guest' CHECK (source IN ('guest','staff','pos')),
  verified_by     UUID REFERENCES staff_profiles(id) ON DELETE SET NULL,
  verified_at     TIMESTAMPTZ,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (guest_id, allergen_code),
  CHECK (severity = 'anaphylaxis' OR NOT epipen_carried)
);
CREATE INDEX IF NOT EXISTS idx_guest_allergens_guest ON guest_allergens(guest_id);

-- ---------- Append-only tables: audit and table/course session events ----------
CREATE OR REPLACE FUNCTION forbid_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE = 'insufficient_privilege'; END $$;

CREATE TABLE IF NOT EXISTS audit_log (
  id              BIGSERIAL PRIMARY KEY,
  restaurant_id   UUID REFERENCES restaurants(id) ON DELETE SET NULL,
  actor_id        UUID REFERENCES staff_profiles(id) ON DELETE SET NULL,
  action          TEXT NOT NULL,                  -- e.g. reservation.status, deposit.status, comp.create
  entity          TEXT NOT NULL,
  entity_id       UUID,
  before_state    JSONB,
  after_state     JSONB,
  reason          TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_audit_entity ON audit_log(entity, entity_id);
CREATE INDEX IF NOT EXISTS idx_audit_restaurant_time ON audit_log(restaurant_id, created_at);
DROP TRIGGER IF EXISTS trg_audit_append_only ON audit_log;
CREATE TRIGGER trg_audit_append_only BEFORE UPDATE OR DELETE ON audit_log
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE IF NOT EXISTS table_session_events (
  id              BIGSERIAL PRIMARY KEY,
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  reservation_id  UUID REFERENCES reservations(id) ON DELETE SET NULL,
  table_id        UUID REFERENCES tables(id) ON DELETE SET NULL,
  event           TEXT NOT NULL CHECK (event IN ('seated','course_fired','course_served','check_dropped','paid','cleared','moved')),
  course_no       SMALLINT CHECK (course_no IS NULL OR course_no > 0),
  actor_id        UUID REFERENCES staff_profiles(id) ON DELETE SET NULL,
  occurred_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  meta            JSONB NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS idx_tse_res ON table_session_events(reservation_id, occurred_at);
CREATE INDEX IF NOT EXISTS idx_tse_restaurant_time ON table_session_events(restaurant_id, occurred_at);
DROP TRIGGER IF EXISTS trg_tse_append_only ON table_session_events;
CREATE TRIGGER trg_tse_append_only BEFORE UPDATE OR DELETE ON table_session_events
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- ---------- Payments, splits and comps ----------
CREATE TABLE IF NOT EXISTS payments (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  check_id        UUID NOT NULL REFERENCES pos_checks(id) ON DELETE RESTRICT,
  amount          NUMERIC(12,2) NOT NULL CHECK (amount > 0),
  method          TEXT NOT NULL CHECK (method IN ('cash','mada','visa_mastercard','apple_pay','bank_transfer','deposit_applied','other')),
  external_ref    TEXT,
  received_by     UUID REFERENCES staff_profiles(id) ON DELETE SET NULL,
  paid_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS check_splits (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  check_id        UUID NOT NULL REFERENCES pos_checks(id) ON DELETE CASCADE,
  split_no        SMALLINT NOT NULL CHECK (split_no > 0),
  payer_label     TEXT,
  guest_id        UUID REFERENCES guests(id) ON DELETE SET NULL,
  amount          NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  UNIQUE (check_id, split_no)
);

CREATE TABLE IF NOT EXISTS comps (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  check_id        UUID NOT NULL REFERENCES pos_checks(id) ON DELETE RESTRICT,
  amount          NUMERIC(12,2) NOT NULL CHECK (amount > 0),
  reason          TEXT NOT NULL CHECK (length(trim(reason)) >= 4),
  approved_by     UUID NOT NULL REFERENCES staff_profiles(id) ON DELETE RESTRICT,   -- no comp without an approver
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ---------- ZATCA e-invoicing: sequential invoice counter and hash chain ----------
CREATE TABLE IF NOT EXISTS invoices (
  id                UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id     UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  check_id          UUID REFERENCES pos_checks(id) ON DELETE RESTRICT,
  invoice_type      TEXT NOT NULL DEFAULT 'simplified' CHECK (invoice_type IN ('simplified','standard')),
  icv               BIGINT NOT NULL CHECK (icv > 0),                 -- invoice counter value, gap-free per restaurant
  invoice_uuid      UUID NOT NULL DEFAULT uuid_generate_v4(),
  previous_hash     TEXT NOT NULL,
  invoice_hash      TEXT,
  qr_payload        TEXT,
  subtotal          NUMERIC(12,2) NOT NULL,
  vat_amount        NUMERIC(12,2) NOT NULL,
  total             NUMERIC(12,2) NOT NULL,
  zatca_status      TEXT NOT NULL DEFAULT 'not_submitted'
                      CHECK (zatca_status IN ('not_submitted','reported','cleared','rejected')),
  issued_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (restaurant_id, icv)
);

-- ---------- Consent and data-subject requests (PDPL) ----------
CREATE TABLE IF NOT EXISTS consents (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  guest_id        UUID NOT NULL REFERENCES guests(id) ON DELETE CASCADE,
  purpose         TEXT NOT NULL CHECK (purpose IN ('service','marketing_sms','marketing_email','health_data_allergy','feedback_request')),
  granted         BOOLEAN NOT NULL,
  source          TEXT NOT NULL CHECK (source IN ('guest_app','web','phone','in_person','pos')),
  evidence        TEXT,
  recorded_by    UUID REFERENCES staff_profiles(id) ON DELETE SET NULL,
  recorded_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_consents_guest ON consents(guest_id, purpose, recorded_at);

CREATE TABLE IF NOT EXISTS data_requests (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  org_id          UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  guest_id        UUID REFERENCES guests(id) ON DELETE SET NULL,
  kind            TEXT NOT NULL CHECK (kind IN ('access','correction','deletion','objection')),
  status          TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received','in_progress','completed','rejected')),
  received_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  due_at          TIMESTAMPTZ NOT NULL DEFAULT NOW() + INTERVAL '30 days',   -- confirm the statutory period with counsel
  completed_at    TIMESTAMPTZ,
  notes           TEXT
);

-- ---------- Daily covers (reporting aggregate, refreshed by job) ----------
CREATE TABLE IF NOT EXISTS daily_covers (
  restaurant_id       UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  service_period_id   UUID NOT NULL REFERENCES service_periods(id) ON DELETE CASCADE,
  business_date       DATE NOT NULL,
  reservations        INT NOT NULL DEFAULT 0,
  booked_covers       INT NOT NULL DEFAULT 0,
  seated_covers       INT NOT NULL DEFAULT 0,
  completed_covers    INT NOT NULL DEFAULT 0,
  no_shows            INT NOT NULL DEFAULT 0,
  cancellations       INT NOT NULL DEFAULT 0,
  refreshed_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (restaurant_id, service_period_id, business_date)
);

CREATE OR REPLACE FUNCTION refresh_daily_covers(p_restaurant UUID, p_date DATE) RETURNS void LANGUAGE sql AS $$
  INSERT INTO daily_covers AS d (restaurant_id, service_period_id, business_date, reservations, booked_covers,
                                 seated_covers, completed_covers, no_shows, cancellations, refreshed_at)
  SELECT r.restaurant_id, r.service_period_id, r.reservation_date,
         COUNT(*) FILTER (WHERE r.status NOT IN ('cancelled','no_show')),
         COALESCE(SUM(r.party_size) FILTER (WHERE r.status NOT IN ('cancelled','no_show')), 0),
         COALESCE(SUM(r.party_size) FILTER (WHERE r.status = 'seated'), 0),
         COALESCE(SUM(r.party_size) FILTER (WHERE r.status = 'completed'), 0),
         COUNT(*) FILTER (WHERE r.status = 'no_show'),
         COUNT(*) FILTER (WHERE r.status = 'cancelled'),
         NOW()
    FROM reservations r
   WHERE r.restaurant_id = p_restaurant AND r.reservation_date = p_date AND r.service_period_id IS NOT NULL
   GROUP BY r.restaurant_id, r.service_period_id, r.reservation_date
  ON CONFLICT (restaurant_id, service_period_id, business_date) DO UPDATE SET
    reservations = EXCLUDED.reservations, booked_covers = EXCLUDED.booked_covers,
    seated_covers = EXCLUDED.seated_covers, completed_covers = EXCLUDED.completed_covers,
    no_shows = EXCLUDED.no_shows, cancellations = EXCLUDED.cancellations, refreshed_at = EXCLUDED.refreshed_at;
$$;

-- ---------- Row-level security on new restaurant-scoped tables ----------
-- Policies follow the 0002 helper pattern; they are enabled here and must be attached to the
-- restaurant-access helper before go-live (see the gap analysis, item 14).
ALTER TABLE service_periods        ENABLE ROW LEVEL SECURITY;
ALTER TABLE deposit_policies       ENABLE ROW LEVEL SECURITY;
ALTER TABLE deposits               ENABLE ROW LEVEL SECURITY;
ALTER TABLE guest_allergens        ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_log              ENABLE ROW LEVEL SECURITY;
ALTER TABLE table_session_events   ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments               ENABLE ROW LEVEL SECURITY;
ALTER TABLE comps                  ENABLE ROW LEVEL SECURITY;
ALTER TABLE consents               ENABLE ROW LEVEL SECURITY;
ALTER TABLE daily_covers           ENABLE ROW LEVEL SECURITY;
ALTER TABLE invoices               ENABLE ROW LEVEL SECURITY;

COMMIT;
