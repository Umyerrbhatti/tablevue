-- ================================================================
-- TableVue · SaaS Database Schema
-- Compatible with: Supabase (PostgreSQL 15+)
-- Multi-tenant design: Organization → Restaurants → Data
-- ================================================================

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "pg_trgm";   -- fuzzy guest search
CREATE EXTENSION IF NOT EXISTS "moddatetime"; -- auto updated_at

-- ================================================================
-- TIER 1: TENANCY & AUTH
-- ================================================================

CREATE TABLE organizations (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name            TEXT NOT NULL,
  slug            TEXT NOT NULL UNIQUE,                -- tablevue.app/kilo-group
  plan            TEXT NOT NULL DEFAULT 'starter'      -- starter | growth | enterprise
                    CHECK (plan IN ('starter','growth','enterprise')),
  billing_email   TEXT NOT NULL,
  country         CHAR(2) NOT NULL DEFAULT 'SA',       -- ISO 3166-1 alpha-2
  timezone        TEXT NOT NULL DEFAULT 'Asia/Riyadh',
  currency        CHAR(3) NOT NULL DEFAULT 'SAR',
  settings        JSONB NOT NULL DEFAULT '{}',         -- branding, notifications, etc.
  trial_ends_at   TIMESTAMPTZ,
  suspended_at    TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Supabase auth.users links here via user_id
CREATE TABLE staff_profiles (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id         UUID NOT NULL UNIQUE,               -- references auth.users(id)
  org_id          UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  full_name       TEXT NOT NULL,
  phone           TEXT,
  avatar_url      TEXT,
  role            TEXT NOT NULL DEFAULT 'host'
                    CHECK (role IN ('owner','admin','manager','host','readonly')),
  permissions     JSONB NOT NULL DEFAULT '{}',         -- granular overrides
  active          BOOLEAN NOT NULL DEFAULT TRUE,
  last_login_at   TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Staff ↔ Restaurant many-to-many (a manager may run multiple properties)
CREATE TABLE staff_restaurant_access (
  staff_id        UUID NOT NULL REFERENCES staff_profiles(id) ON DELETE CASCADE,
  restaurant_id   UUID NOT NULL,                      -- FK added after restaurants table
  can_edit        BOOLEAN NOT NULL DEFAULT FALSE,
  PRIMARY KEY (staff_id, restaurant_id)
);

-- ================================================================
-- TIER 2: RESTAURANT PROPERTIES
-- ================================================================

CREATE TABLE restaurants (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  org_id          UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  slug            TEXT NOT NULL,
  phone           TEXT,
  email           TEXT,
  address         TEXT,
  city            TEXT,
  country         CHAR(2) NOT NULL DEFAULT 'SA',
  timezone        TEXT NOT NULL DEFAULT 'Asia/Riyadh',
  currency        CHAR(3) NOT NULL DEFAULT 'SAR',
  total_capacity  SMALLINT NOT NULL DEFAULT 0,
  cuisine_tags    TEXT[] DEFAULT '{}',
  cover_image_url TEXT,
  settings        JSONB NOT NULL DEFAULT '{
    "booking": {
      "slot_duration_mins": 90,
      "advance_days": 30,
      "min_party": 1,
      "max_party": 20,
      "auto_confirm": true,
      "require_cc": false,
      "cancellation_window_hrs": 2
    },
    "notifications": {
      "new_reservation": true,
      "cancellation": true,
      "no_show": true,
      "daily_summary": true,
      "email": true,
      "sms": false
    },
    "waitlist": {
      "enabled": true,
      "auto_notify_sms": false
    }
  }',
  active          BOOLEAN NOT NULL DEFAULT TRUE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (org_id, slug)
);

ALTER TABLE staff_restaurant_access
  ADD CONSTRAINT fk_sra_restaurant
  FOREIGN KEY (restaurant_id) REFERENCES restaurants(id) ON DELETE CASCADE;

-- Opening hours (per restaurant, per day)
CREATE TABLE opening_hours (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  day_of_week     SMALLINT NOT NULL CHECK (day_of_week BETWEEN 0 AND 6), -- 0=Sun
  opens_at        TIME NOT NULL,
  closes_at       TIME NOT NULL,
  is_closed       BOOLEAN NOT NULL DEFAULT FALSE,
  UNIQUE (restaurant_id, day_of_week)
);

-- Blackout / special dates
CREATE TABLE blackout_dates (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  date            DATE NOT NULL,
  reason          TEXT,
  full_day        BOOLEAN NOT NULL DEFAULT TRUE,
  UNIQUE (restaurant_id, date)
);

-- ================================================================
-- TIER 3: FLOOR PLAN
-- ================================================================

CREATE TABLE floor_plans (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  name            TEXT NOT NULL DEFAULT 'Main Floor',
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  canvas_width    SMALLINT NOT NULL DEFAULT 700,
  canvas_height   SMALLINT NOT NULL DEFAULT 520,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE sections (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  floor_plan_id   UUID NOT NULL REFERENCES floor_plans(id) ON DELETE CASCADE,
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  type            TEXT NOT NULL DEFAULT 'indoor'
                    CHECK (type IN ('indoor','outdoor','bar','private','terrace','rooftop')),
  x               NUMERIC(6,1) NOT NULL DEFAULT 0,
  y               NUMERIC(6,1) NOT NULL DEFAULT 0,
  width           NUMERIC(6,1) NOT NULL DEFAULT 100,
  height          NUMERIC(6,1) NOT NULL DEFAULT 100,
  color           TEXT,
  sort_order      SMALLINT NOT NULL DEFAULT 0
);

CREATE TABLE tables (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  section_id      UUID REFERENCES sections(id) ON DELETE SET NULL,
  floor_plan_id   UUID REFERENCES floor_plans(id) ON DELETE SET NULL,
  table_number    TEXT NOT NULL,                       -- "T11", "12", "Bar-3"
  label           TEXT,                                -- display label
  seats_min       SMALLINT NOT NULL DEFAULT 1,
  seats_max       SMALLINT NOT NULL DEFAULT 4,
  shape           TEXT NOT NULL DEFAULT 'round'
                    CHECK (shape IN ('round','square','rectangle','booth')),
  x_pos           NUMERIC(6,1) NOT NULL DEFAULT 0,
  y_pos           NUMERIC(6,1) NOT NULL DEFAULT 0,
  width           NUMERIC(6,1),                        -- for rect/booth
  height          NUMERIC(6,1),
  rotation        SMALLINT NOT NULL DEFAULT 0,
  view_tag        TEXT,                                -- "Window", "Terrace", "Private"
  status          TEXT NOT NULL DEFAULT 'available'
                    CHECK (status IN ('available','occupied','reserved','blocked','maintenance')),
  is_combinable   BOOLEAN NOT NULL DEFAULT FALSE,
  active          BOOLEAN NOT NULL DEFAULT TRUE,
  pos_table_id    TEXT,                               -- external POS table reference
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (restaurant_id, table_number)
);

-- Table combination groups (e.g. T1+T2 combined as one 8-top)
CREATE TABLE table_combinations (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  total_seats     SMALLINT NOT NULL,
  active          BOOLEAN NOT NULL DEFAULT FALSE
);
CREATE TABLE table_combination_members (
  combination_id  UUID NOT NULL REFERENCES table_combinations(id) ON DELETE CASCADE,
  table_id        UUID NOT NULL REFERENCES tables(id) ON DELETE CASCADE,
  PRIMARY KEY (combination_id, table_id)
);

-- ================================================================
-- TIER 4: GUEST CRM
-- ================================================================

CREATE TABLE guests (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  org_id          UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  first_name      TEXT NOT NULL,
  last_name       TEXT,
  phone           TEXT,
  phone_country   CHAR(2),
  email           TEXT,
  nationality     CHAR(2),
  language        CHAR(5) DEFAULT 'en',               -- BCP 47
  birthday        DATE,
  anniversary     DATE,
  tags            TEXT[] DEFAULT '{}',                 -- vip, regular, new, blocked, media
  dietary         TEXT[] DEFAULT '{}',                 -- halal, vegan, gluten-free, nut-allergy
  allergies       TEXT,
  preferences     TEXT,
  internal_notes  TEXT,
  -- Computed stats (updated by trigger / Edge Function)
  total_visits    INT NOT NULL DEFAULT 0,
  total_no_shows  INT NOT NULL DEFAULT 0,
  lifetime_spend  NUMERIC(12,2) NOT NULL DEFAULT 0,
  avg_spend       NUMERIC(10,2),
  avg_party_size  NUMERIC(4,1),
  last_visit_at   TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  -- Soft-deleted guests stay for audit
  deleted_at      TIMESTAMPTZ,
  UNIQUE NULLS NOT DISTINCT (org_id, phone)
);
CREATE INDEX idx_guests_org ON guests(org_id);
CREATE INDEX idx_guests_phone ON guests USING btree(phone);
CREATE INDEX idx_guests_name ON guests USING gin(
  (to_tsvector('simple', coalesce(first_name,'') || ' ' || coalesce(last_name,'')))
);

-- ================================================================
-- TIER 5: RESERVATIONS
-- ================================================================

CREATE TABLE reservations (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  guest_id        UUID REFERENCES guests(id) ON DELETE SET NULL,
  table_id        UUID REFERENCES tables(id) ON DELETE SET NULL,
  combination_id  UUID REFERENCES table_combinations(id) ON DELETE SET NULL,
  -- Booking details
  reservation_date    DATE NOT NULL,
  reservation_time    TIME NOT NULL,
  duration_mins       SMALLINT NOT NULL DEFAULT 90,
  party_size          SMALLINT NOT NULL,
  -- Status lifecycle
  status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','confirmed','seated','completed',
                                      'cancelled','no_show','waitlisted')),
  source          TEXT NOT NULL DEFAULT 'web_portal'
                    CHECK (source IN ('mobile_app','web_portal','phone','walkin',
                                      'pos_sync','api','instagram','google')),
  -- Guest-facing details
  notes           TEXT,
  special_requests TEXT,
  occasion_tags   TEXT[] DEFAULT '{}',                -- birthday, anniversary, proposal, business
  -- Internal
  staff_note      TEXT,
  confirmed_by    UUID REFERENCES staff_profiles(id),
  seated_by       UUID REFERENCES staff_profiles(id),
  -- Timestamps
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  confirmed_at    TIMESTAMPTZ,
  seated_at       TIMESTAMPTZ,
  completed_at    TIMESTAMPTZ,
  cancelled_at    TIMESTAMPTZ,
  -- POS link
  pos_check_id    TEXT,
  -- Soft cancel
  cancel_reason   TEXT
);
CREATE INDEX idx_res_restaurant_date ON reservations(restaurant_id, reservation_date);
CREATE INDEX idx_res_guest ON reservations(guest_id);
CREATE INDEX idx_res_status ON reservations(status);
CREATE INDEX idx_res_table ON reservations(table_id, reservation_date);

-- ================================================================
-- TIER 6: WAITLIST
-- ================================================================

CREATE TABLE waitlist_entries (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  guest_id        UUID REFERENCES guests(id) ON DELETE SET NULL,
  party_size      SMALLINT NOT NULL,
  status          TEXT NOT NULL DEFAULT 'waiting'
                    CHECK (status IN ('waiting','notified','seated','left','expired')),
  estimated_wait_mins SMALLINT,
  notes           TEXT,
  added_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  notified_at     TIMESTAMPTZ,
  seated_at       TIMESTAMPTZ,
  converted_reservation_id UUID REFERENCES reservations(id)
);

-- ================================================================
-- TIER 7: POS INTEGRATIONS
-- ================================================================

CREATE TYPE pos_provider AS ENUM (
  'revel',          -- Revel Systems (iPad POS)
  'oracle_micros',  -- Oracle MICROS (Res3700/9700)
  'oracle_simphony',-- Oracle MICROS Simphony (cloud)
  'foodics',        -- Foodics (popular in MENA/KSA)
  'toast',          -- Toast POS
  'square',         -- Square for Restaurants
  'lightspeed',     -- Lightspeed Restaurant
  'custom'          -- Generic REST adapter
);

CREATE TABLE pos_integrations (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  provider        pos_provider NOT NULL,
  display_name    TEXT,                               -- "Kilo Jeddah - Revel"
  -- Credentials (never expose in API responses — stored encrypted at rest)
  api_key         TEXT,                               -- Supabase Vault / pgp_sym_encrypt
  api_secret      TEXT,
  endpoint_url    TEXT,                               -- base URL for self-hosted MICROS
  -- Provider-specific config
  config          JSONB NOT NULL DEFAULT '{}',
  /*
    Revel config example:
    {
      "establishment_id": "123",
      "api_version": "v2",
      "sync_tables": true,
      "sync_menu": true
    }
    Oracle Simphony example:
    {
      "org_short_name": "KILO",
      "loc_ref": "1",
      "simphony_pos_api_url": "https://…/SimphonyPosApi",
      "workstation_id": "1",
      "employee_object_num": "10001"
    }
    Foodics example:
    {
      "branch_id": "abc-123",
      "pos_version": "5",
      "sync_tables": true,
      "menu_sync_enabled": true
    }
  */
  -- Sync state
  sync_enabled    BOOLEAN NOT NULL DEFAULT FALSE,
  sync_direction  TEXT NOT NULL DEFAULT 'bidirectional'
                    CHECK (sync_direction IN ('inbound','outbound','bidirectional')),
  last_sync_at    TIMESTAMPTZ,
  last_error      TEXT,
  status          TEXT NOT NULL DEFAULT 'disconnected'
                    CHECK (status IN ('active','error','disconnected','testing')),
  -- Webhook
  webhook_secret  TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (restaurant_id, provider)
);

-- POS checks (order/bill records synced from POS)
CREATE TABLE pos_checks (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  integration_id  UUID NOT NULL REFERENCES pos_integrations(id) ON DELETE CASCADE,
  reservation_id  UUID REFERENCES reservations(id) ON DELETE SET NULL,
  table_id        UUID REFERENCES tables(id) ON DELETE SET NULL,
  -- External POS identifiers
  pos_check_id    TEXT NOT NULL,                      -- POS-native check/order ID
  pos_table_id    TEXT,                               -- POS table reference
  pos_employee_id TEXT,                               -- server/waiter ID in POS
  -- Financial
  subtotal        NUMERIC(12,2) NOT NULL DEFAULT 0,
  tax             NUMERIC(12,2) NOT NULL DEFAULT 0,
  service_charge  NUMERIC(12,2) NOT NULL DEFAULT 0,
  discount        NUMERIC(12,2) NOT NULL DEFAULT 0,
  tip             NUMERIC(12,2) NOT NULL DEFAULT 0,
  total           NUMERIC(12,2) NOT NULL DEFAULT 0,
  currency        CHAR(3) NOT NULL DEFAULT 'SAR',
  covers          SMALLINT,
  -- Status
  status          TEXT NOT NULL DEFAULT 'open'
                    CHECK (status IN ('open','closed','voided','transferred')),
  opened_at       TIMESTAMPTZ NOT NULL,
  closed_at       TIMESTAMPTZ,
  raw_payload     JSONB,                              -- full POS response stored for debugging
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (integration_id, pos_check_id)
);

-- POS check line items
CREATE TABLE pos_check_items (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  check_id        UUID NOT NULL REFERENCES pos_checks(id) ON DELETE CASCADE,
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  pos_item_id     TEXT NOT NULL,
  name            TEXT NOT NULL,
  category        TEXT,
  quantity        NUMERIC(6,2) NOT NULL DEFAULT 1,
  unit_price      NUMERIC(10,2) NOT NULL,
  total_price     NUMERIC(10,2) NOT NULL,
  modifiers       JSONB DEFAULT '[]',
  void            BOOLEAN NOT NULL DEFAULT FALSE
);

-- POS menu items (synced from POS, read-only)
CREATE TABLE pos_menu_items (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  integration_id  UUID NOT NULL REFERENCES pos_integrations(id) ON DELETE CASCADE,
  pos_item_id     TEXT NOT NULL,
  name            TEXT NOT NULL,
  category        TEXT,
  subcategory     TEXT,
  price           NUMERIC(10,2) NOT NULL DEFAULT 0,
  currency        CHAR(3) NOT NULL DEFAULT 'SAR',
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  metadata        JSONB DEFAULT '{}',
  synced_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (integration_id, pos_item_id)
);

-- ================================================================
-- TIER 8: ANALYTICS EVENTS (append-only)
-- ================================================================

CREATE TABLE analytics_events (
  id              UUID NOT NULL DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  event_type      TEXT NOT NULL,                      -- reservation.created, table.seated, etc.
  source          TEXT,                               -- mobile_app, portal, pos, api
  actor_id        UUID,                               -- staff_profile who triggered
  resource_type   TEXT,                               -- reservation, table, guest
  resource_id     UUID,
  payload         JSONB NOT NULL DEFAULT '{}',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- Monthly partitions (auto-manage in production)
CREATE TABLE analytics_events_2026_11 PARTITION OF analytics_events
  FOR VALUES FROM ('2026-11-01') TO ('2026-12-01');
CREATE TABLE analytics_events_2026_12 PARTITION OF analytics_events
  FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');
CREATE INDEX idx_ae_restaurant_type ON analytics_events(restaurant_id, event_type, created_at);

-- ================================================================
-- TIER 9: WEBHOOKS (outbound to POS / 3rd parties)
-- ================================================================

CREATE TABLE webhook_endpoints (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  restaurant_id   UUID NOT NULL REFERENCES restaurants(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  url             TEXT NOT NULL,
  secret          TEXT NOT NULL,                      -- HMAC signing secret
  events          TEXT[] NOT NULL DEFAULT '{}',       -- reservation.*, table.*, guest.*
  active          BOOLEAN NOT NULL DEFAULT TRUE,
  failure_count   SMALLINT NOT NULL DEFAULT 0,
  last_triggered  TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE webhook_deliveries (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  endpoint_id     UUID NOT NULL REFERENCES webhook_endpoints(id) ON DELETE CASCADE,
  event_type      TEXT NOT NULL,
  payload         JSONB NOT NULL,
  http_status     SMALLINT,
  response_body   TEXT,
  delivered       BOOLEAN NOT NULL DEFAULT FALSE,
  attempt_count   SMALLINT NOT NULL DEFAULT 0,
  next_retry_at   TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ================================================================
-- TRIGGERS: auto-updated_at
-- ================================================================

CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN NEW.updated_at = NOW(); RETURN NEW; END; $$;

DO $$ DECLARE t TEXT;
BEGIN FOR t IN SELECT unnest(ARRAY[
  'organizations','staff_profiles','restaurants',
  'floor_plans','tables','guests','reservations','pos_integrations'
]) LOOP
  EXECUTE format('CREATE TRIGGER trg_%I_updated_at BEFORE UPDATE ON %I
    FOR EACH ROW EXECUTE FUNCTION set_updated_at()', t, t);
END LOOP; END; $$;

-- ================================================================
-- ROW LEVEL SECURITY (Supabase multi-tenant isolation)
-- ================================================================

ALTER TABLE organizations       ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurants         ENABLE ROW LEVEL SECURITY;
ALTER TABLE staff_profiles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE guests              ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservations        ENABLE ROW LEVEL SECURITY;
ALTER TABLE tables              ENABLE ROW LEVEL SECURITY;
ALTER TABLE pos_integrations    ENABLE ROW LEVEL SECURITY;
ALTER TABLE pos_checks          ENABLE ROW LEVEL SECURITY;
ALTER TABLE analytics_events    ENABLE ROW LEVEL SECURITY;

-- Staff see only their org's restaurants
CREATE POLICY "staff_own_org_restaurants" ON restaurants
  FOR ALL USING (
    org_id = (SELECT org_id FROM staff_profiles WHERE user_id = auth.uid())
  );

-- Staff see only reservations for their accessible restaurants
CREATE POLICY "staff_accessible_restaurants_res" ON reservations
  FOR ALL USING (
    restaurant_id IN (
      SELECT sra.restaurant_id FROM staff_restaurant_access sra
      JOIN staff_profiles sp ON sp.id = sra.staff_id
      WHERE sp.user_id = auth.uid()
    )
  );

-- Guests scoped to org
CREATE POLICY "staff_own_org_guests" ON guests
  FOR ALL USING (
    org_id = (SELECT org_id FROM staff_profiles WHERE user_id = auth.uid())
  );

-- POS integrations — managers and above only
CREATE POLICY "managers_pos_integrations" ON pos_integrations
  FOR ALL USING (
    restaurant_id IN (
      SELECT sra.restaurant_id FROM staff_restaurant_access sra
      JOIN staff_profiles sp ON sp.id = sra.staff_id
      WHERE sp.user_id = auth.uid() AND sp.role IN ('owner','admin','manager')
    )
  );

-- ================================================================
-- SEED: 4 Restaurants for Kilo Group (matches the UI mock data)
-- ================================================================

INSERT INTO organizations (id, name, slug, billing_email, country, timezone, currency)
VALUES ('00000000-0000-0000-0000-000000000001',
        'Kilo Hospitality Group', 'kilo-group',
        'ops@kilojeddah.com', 'SA', 'Asia/Riyadh', 'SAR');

INSERT INTO restaurants (org_id, name, slug, city, country, cuisine_tags)
VALUES
  ('00000000-0000-0000-0000-000000000001', 'Kilo Jeddah',       'kilo-jeddah',   'Jeddah',  'SA', ARRAY['modern-saudi','mediterranean']),
  ('00000000-0000-0000-0000-000000000001', 'Nobu Jeddah',       'nobu-jeddah',   'Jeddah',  'SA', ARRAY['japanese','fusion']),
  ('00000000-0000-0000-0000-000000000001', 'Cielo Sky Lounge',  'cielo-jeddah',  'Jeddah',  'SA', ARRAY['international','rooftop']),
  ('00000000-0000-0000-0000-000000000001', 'Bab Al-Hara',       'bab-al-hara',   'Jeddah',  'SA', ARRAY['arabic','traditional']);

-- ================================================================
-- POS INTEGRATION ADAPTER NOTES (comments for dev team)
-- ================================================================

/*
  REVEL SYSTEMS
  API base: https://<domain>.revelup.com/resources/
  Auth: api_key + api_secret in HTTP headers
  Key endpoints used:
    GET  /resources/OrderHistory/           → sync completed checks
    GET  /resources/TableLayout/            → sync tables
    POST /resources/Order/                  → push walk-in order
    GET  /resources/Product/               → sync menu items
  Webhook events: order.closed, order.created, table.status_changed
  config fields: establishment_id, api_version, sync_menu

  ORACLE MICROS (on-premise 3700/9700/E7)
  API base: http://<pos-server>:9444/fcws/MicrosXmlService
  Auth: operator_id + password in SOAP envelope
  Protocol: SOAP/XML (legacy) or REST (Simphony)
  Key operations:
    QueryOrderMenu        → get menu
    PostTransactionsByRef → push check
    GetTableStatus        → table occupancy
  config fields: endpoint_url, pos_number, operator_id

  ORACLE SIMPHONY (cloud / on-premise v2.7+)
  API base: https://<hostname>/SimphonyPosApi/api/
  Auth: OAuth 2.0 (client_credentials)
  Key endpoints used:
    POST /transaction/saveorder   → push reservation pre-order
    GET  /config/tableinventory   → table map
    GET  /config/menuitems        → menu sync
    POST /transaction/closecheck  → mark table complete
  config fields: org_short_name, loc_ref, workstation_id, employee_object_num

  FOODICS (REST, popular in KSA/MENA)
  API base: https://api.foodics.com/api/v5/
  Auth: Bearer token (OAuth 2.0 — restaurant connects via OAuth flow)
  Key endpoints used:
    GET  /branches/{branch_id}/tables      → sync tables
    GET  /orders?branch_id=&status=open    → open checks
    POST /reservations                     → push reservation
    GET  /categories, /products            → menu sync
  Webhook events: order.created, order.updated, order.voided
  config fields: branch_id, pos_version
  NOTE: Foodics has a Marketplace / developer program —
        register at developers.foodics.com for production API key
*/
