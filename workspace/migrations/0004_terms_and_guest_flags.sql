-- 0004 · Deposit terms per restaurant (versioned, accepted by guest) and compute-on-read guest flags.
-- Additive and idempotent. Runs after 0003. PostgreSQL 15 compatible.
BEGIN;

-- The base schema rejected any reservation more than one day in the past, which makes visit history
-- impossible to store. Past bookings are normal data (history, reports, guest patterns).
ALTER TABLE reservations DROP CONSTRAINT IF EXISTS res_date_future;

-- Terms and conditions set by each restaurant. Saving new text increments terms_version.
ALTER TABLE deposit_policies ADD COLUMN IF NOT EXISTS terms_text    TEXT;
ALTER TABLE deposit_policies ADD COLUMN IF NOT EXISTS terms_version INT NOT NULL DEFAULT 0 CHECK (terms_version >= 0);

-- Each deposit records the terms version the guest accepted.
ALTER TABLE deposits ADD COLUMN IF NOT EXISTS terms_version     INT;
ALTER TABLE deposits ADD COLUMN IF NOT EXISTS terms_accepted    BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE deposits ADD COLUMN IF NOT EXISTS terms_accepted_at TIMESTAMPTZ;
ALTER TABLE deposits DROP CONSTRAINT IF EXISTS deposits_terms_required;
-- A deposit above zero needs accepted terms. NOT VALID keeps rows created before this migration.
ALTER TABLE deposits ADD CONSTRAINT deposits_terms_required CHECK (amount = 0 OR terms_accepted) NOT VALID;

-- Visit pattern per guest and restaurant, rolling 12 months. Computed on read, never stored as tags.
-- security_invoker = true: the view runs with the caller's row-level security, so one property
-- cannot see another property's guests.
CREATE OR REPLACE VIEW guest_visit_stats WITH (security_invoker = true) AS
SELECT r.restaurant_id,
       r.guest_id,
       COUNT(*) FILTER (WHERE r.status = 'completed')                         AS visits_12m,
       COUNT(*) FILTER (WHERE r.status = 'cancelled')                         AS cancels_12m,
       COUNT(*) FILTER (WHERE r.status = 'no_show')                           AS noshows_12m,
       COUNT(*) FILTER (WHERE r.status IN ('completed','cancelled','no_show')) AS closed_12m,
       CASE WHEN COUNT(*) FILTER (WHERE r.status IN ('completed','cancelled','no_show')) = 0 THEN NULL
            ELSE ROUND(COUNT(*) FILTER (WHERE r.status = 'cancelled')::numeric
                 / COUNT(*) FILTER (WHERE r.status IN ('completed','cancelled','no_show')), 4)
       END                                                                    AS cancel_rate
  FROM reservations r
 WHERE r.guest_id IS NOT NULL
   AND r.reservation_date >= (CURRENT_DATE - INTERVAL '12 months')::date
   AND r.reservation_date <= CURRENT_DATE
 GROUP BY r.restaurant_id, r.guest_id;

-- Flags from thresholds stored in restaurants.settings -> 'guest_flags'. Defaults match the host app.
CREATE OR REPLACE FUNCTION guest_flags(p_restaurant UUID, p_guest UUID)
RETURNS TABLE (frequent_guest BOOLEAN, frequent_canceller BOOLEAN, no_show_risk BOOLEAN)
LANGUAGE sql STABLE SECURITY INVOKER AS $$
  WITH cfg AS (
    SELECT COALESCE((settings->'guest_flags'->>'frequent_visits')::int, 5)        AS frequent_visits,
           COALESCE((settings->'guest_flags'->>'cancel_count')::int, 2)           AS cancel_count,
           COALESCE((settings->'guest_flags'->>'cancel_rate_pct')::numeric, 30)   AS cancel_rate_pct,
           COALESCE((settings->'guest_flags'->>'min_bookings')::int, 3)           AS min_bookings,
           COALESCE((settings->'guest_flags'->>'no_show_count')::int, 2)          AS no_show_count
      FROM restaurants WHERE id = p_restaurant
  ), s AS (
    SELECT * FROM guest_visit_stats WHERE restaurant_id = p_restaurant AND guest_id = p_guest
  )
  SELECT COALESCE(s.visits_12m, 0) >= cfg.frequent_visits,
         COALESCE(s.cancels_12m, 0) >= cfg.cancel_count
           OR (COALESCE(s.closed_12m, 0) >= cfg.min_bookings
               AND COALESCE(s.cancel_rate, 0) * 100 >= cfg.cancel_rate_pct),
         COALESCE(s.noshows_12m, 0) >= cfg.no_show_count
    FROM cfg LEFT JOIN s ON TRUE;
$$;

-- ---------- Print jobs for the outbound-only print agent ----------
-- The cloud queues jobs; the agent on the restaurant network claims and completes them.
CREATE TABLE IF NOT EXISTS print_jobs (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  site_id         TEXT NOT NULL,
  restaurant_id   UUID REFERENCES restaurants(id) ON DELETE CASCADE,
  printer_id      TEXT NOT NULL,
  kind            TEXT NOT NULL CHECK (kind IN ('check','test')),
  payload         JSONB NOT NULL DEFAULT '{}',
  status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','claimed','done','failed')),
  attempts        INT NOT NULL DEFAULT 0,
  error           TEXT,
  claimed_by      TEXT,
  claimed_at      TIMESTAMPTZ,
  finished_at     TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_print_jobs_queue ON print_jobs(site_id, status, created_at);

CREATE TABLE IF NOT EXISTS agent_heartbeats (
  agent_id   TEXT PRIMARY KEY,
  site_id    TEXT NOT NULL,
  seen_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  printers   JSONB NOT NULL DEFAULT '{}'
);

-- Deny by default. The agent's own database role and its policies are set up with the cloud project.
ALTER TABLE print_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_heartbeats ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON print_jobs, agent_heartbeats FROM anon;

COMMIT;
