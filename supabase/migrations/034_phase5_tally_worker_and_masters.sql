-- ============================================================
-- 034_phase5_tally_worker_and_masters.sql
-- Phase 5 Forward Migration (Additive; preserves 001-033):
--   - T11: Company-side Windows worker registry & job queue
--          (read-only default, revocable token hash, heartbeat,
--          FOR UPDATE SKIP LOCKED lease claims, strict scope).
--   - T07/T12: Company-scoped versioned master mappings &
--              audited unlink RPCs (preserving historical invoices).
--   - T08: Stock observations table preserving signed decimal
--          quantities, unit conversions, observation timestamps,
--          and status without weakening Phase 2 stock sync RPC.
--   - T10: Per-record master setup run tracking.
--   - Staged cutover switches on tally_config (disabled by default).
-- ============================================================

-- ── 1. Staged Feature Switches on tally_config (T11, T09) ──

ALTER TABLE tally_config
  ADD COLUMN IF NOT EXISTS company_guid TEXT,
  ADD COLUMN IF NOT EXISTS expected_fy_start DATE,
  ADD COLUMN IF NOT EXISTS worker_mode_enabled BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS direct_client_tally_disabled BOOLEAN NOT NULL DEFAULT FALSE;

-- ── 2. Company-Side Windows Workers Registry (T11) ──

CREATE TABLE IF NOT EXISTS tally_workers (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  environment       TEXT NOT NULL,
  company_name      TEXT NOT NULL,
  company_guid      TEXT,
  display_name      TEXT NOT NULL,
  token_sha256      TEXT NOT NULL UNIQUE,
  read_only         BOOLEAN NOT NULL DEFAULT TRUE,
  can_read_masters  BOOLEAN NOT NULL DEFAULT TRUE,
  can_post_vouchers BOOLEAN NOT NULL DEFAULT FALSE,
  status            TEXT NOT NULL DEFAULT 'ACTIVE'
                    CHECK (status IN ('ACTIVE', 'PAUSED', 'REVOKED')),
  last_heartbeat_at TIMESTAMPTZ,
  revoked_at        TIMESTAMPTZ,
  revoked_by        UUID,
  created_by        UUID NOT NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE tally_workers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tally_workers_admin_read ON tally_workers;
CREATE POLICY tally_workers_admin_read ON tally_workers
  FOR SELECT TO authenticated
  USING (is_active_user() AND get_my_role() IN ('admin', 'accountant'));

REVOKE ALL ON TABLE tally_workers FROM PUBLIC, anon;
GRANT SELECT ON TABLE tally_workers TO authenticated;

-- ── 3. Worker Job Queue (T11, concurrency-safe claims) ──

CREATE TABLE IF NOT EXISTS tally_worker_jobs (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  environment      TEXT NOT NULL,
  company_name     TEXT NOT NULL,
  job_type         TEXT NOT NULL CHECK (job_type IN (
                     'TEST_CONNECTION', 'FETCH_LEDGERS', 'FETCH_STOCK_ITEMS',
                     'FETCH_STOCK_SUMMARY', 'FIND_VOUCHER', 'PREVIEW_PAYMENTS',
                     'SETUP_MASTER', 'POST_SALES_VOUCHER'
                   )),
  payload          JSONB NOT NULL DEFAULT '{}'::JSONB,
  status           TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN (
                     'PENDING', 'CLAIMED', 'COMPLETED', 'FAILED', 'BLOCKED', 'UNCERTAIN', 'CANCELLED'
                   )),
  claimed_by       UUID REFERENCES tally_workers(id),
  lease_expires_at TIMESTAMPTZ,
  attempt_count    INT NOT NULL DEFAULT 0,
  result           JSONB,
  last_error       TEXT,
  requested_by     UUID NOT NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE tally_worker_jobs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tally_worker_jobs_staff_read ON tally_worker_jobs;
CREATE POLICY tally_worker_jobs_staff_read ON tally_worker_jobs
  FOR SELECT TO authenticated
  USING (is_active_user() AND get_my_role() IN ('admin', 'accountant'));

REVOKE ALL ON TABLE tally_worker_jobs FROM PUBLIC, anon;
GRANT SELECT ON TABLE tally_worker_jobs TO authenticated;

CREATE INDEX IF NOT EXISTS idx_tally_worker_jobs_pending
  ON tally_worker_jobs (environment, company_name, status, lease_expires_at);

-- ── 4. Worker Management & Claim RPCs (T11) ──

CREATE OR REPLACE FUNCTION register_tally_worker(
  p_environment       TEXT,
  p_company_name      TEXT,
  p_display_name      TEXT,
  p_token_sha256      TEXT,
  p_company_guid      TEXT DEFAULT NULL,
  p_read_only         BOOLEAN DEFAULT TRUE,
  p_can_post_vouchers BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_id  UUID;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() <> 'admin' THEN
    RAISE EXCEPTION 'Forbidden: only active administrators can register Tally workers';
  END IF;
  IF NULLIF(TRIM(COALESCE(p_environment, '')), '') IS NULL
     OR NULLIF(TRIM(COALESCE(p_company_name, '')), '') IS NULL
     OR NULLIF(TRIM(COALESCE(p_token_sha256, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Environment, company_name, and token_sha256 are required';
  END IF;
  IF p_read_only AND p_can_post_vouchers THEN
    RAISE EXCEPTION 'Invalid worker permissions: read_only worker cannot post vouchers';
  END IF;

  INSERT INTO tally_workers (
    environment, company_name, company_guid, display_name, token_sha256,
    read_only, can_post_vouchers, created_by
  )
  VALUES (
    TRIM(p_environment), TRIM(p_company_name), NULLIF(TRIM(COALESCE(p_company_guid, '')), ''),
    TRIM(COALESCE(p_display_name, 'Windows Worker')), TRIM(p_token_sha256),
    p_read_only, p_can_post_vouchers, v_uid
  )
  RETURNING id INTO v_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (v_uid, 'TALLY_WORKER_REGISTERED', 'tally_worker', v_id::TEXT,
    jsonb_build_object('environment', TRIM(p_environment), 'company_name', TRIM(p_company_name), 'read_only', p_read_only));

  RETURN jsonb_build_object('worker_id', v_id, 'status', 'ACTIVE', 'read_only', p_read_only);
END;
$$;

REVOKE ALL ON FUNCTION register_tally_worker(TEXT, TEXT, TEXT, TEXT, TEXT, BOOLEAN, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION register_tally_worker(TEXT, TEXT, TEXT, TEXT, TEXT, BOOLEAN, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION revoke_tally_worker(p_worker_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_row RECORD;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() <> 'admin' THEN
    RAISE EXCEPTION 'Forbidden: only active administrators can revoke Tally workers';
  END IF;

  UPDATE tally_workers
  SET status = 'REVOKED', revoked_at = NOW(), revoked_by = v_uid, updated_at = NOW()
  WHERE id = p_worker_id AND status <> 'REVOKED'
  RETURNING id, company_name INTO v_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Worker not found or already revoked';
  END IF;

  -- Release unstarted claimed jobs back to PENDING (never drop queued work)
  UPDATE tally_worker_jobs
  SET status = 'PENDING', claimed_by = NULL, lease_expires_at = NULL, updated_at = NOW()
  WHERE claimed_by = p_worker_id AND status = 'CLAIMED';

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (v_uid, 'TALLY_WORKER_REVOKED', 'tally_worker', p_worker_id::TEXT,
    jsonb_build_object('company_name', v_row.company_name));

  RETURN jsonb_build_object('worker_id', v_row.id, 'status', 'REVOKED');
END;
$$;

REVOKE ALL ON FUNCTION revoke_tally_worker(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION revoke_tally_worker(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION claim_tally_worker_job(
  p_worker_token_sha256 TEXT,
  p_lease_seconds       INT DEFAULT 120
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_worker RECORD;
  v_job    RECORD;
  v_lease  INT := GREATEST(15, LEAST(COALESCE(p_lease_seconds, 120), 600));
BEGIN
  SELECT * INTO v_worker
  FROM tally_workers
  WHERE token_sha256 = p_worker_token_sha256
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'WORKER_UNAUTHORIZED: unknown worker identity';
  END IF;
  IF v_worker.status <> 'ACTIVE' OR v_worker.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'WORKER_REVOKED: worker is not active (status=%)', v_worker.status;
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;

  -- Claim strictly within worker's environment/company & capability scope
  SELECT * INTO v_job
  FROM tally_worker_jobs j
  WHERE j.environment = v_worker.environment
    AND LOWER(j.company_name) = LOWER(v_worker.company_name)
    AND (
      j.status = 'PENDING'
      OR (j.status = 'CLAIMED' AND j.lease_expires_at < NOW() AND j.job_type <> 'POST_SALES_VOUCHER')
    )
    AND (
      NOT v_worker.read_only
      OR j.job_type IN ('TEST_CONNECTION', 'FETCH_LEDGERS', 'FETCH_STOCK_ITEMS', 'FETCH_STOCK_SUMMARY', 'FIND_VOUCHER', 'PREVIEW_PAYMENTS')
    )
    AND (
      v_worker.can_post_vouchers
      OR j.job_type <> 'POST_SALES_VOUCHER'
    )
  ORDER BY j.created_at ASC
  FOR UPDATE SKIP LOCKED
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('claimed', FALSE);
  END IF;

  UPDATE tally_worker_jobs
  SET status = 'CLAIMED',
      claimed_by = v_worker.id,
      lease_expires_at = NOW() + make_interval(secs => v_lease),
      attempt_count = attempt_count + 1,
      updated_at = NOW()
  WHERE id = v_job.id;

  RETURN jsonb_build_object(
    'claimed', TRUE,
    'job_id', v_job.id,
    'job_type', v_job.job_type,
    'company_name', v_job.company_name,
    'payload', v_job.payload,
    'attempt_count', v_job.attempt_count + 1
  );
END;
$$;

REVOKE ALL ON FUNCTION claim_tally_worker_job(TEXT, INT) FROM PUBLIC, anon, authenticated;

-- ── 5. Versioned Company-Scoped Master Mappings & Audited Unlink (T07, T12) ──

CREATE TABLE IF NOT EXISTS tally_master_mappings (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_name    TEXT NOT NULL,
  master_type     TEXT NOT NULL CHECK (master_type IN ('CUSTOMER_LEDGER', 'VARIANT_STOCK_ITEM')),
  local_entity_id UUID NOT NULL,
  tally_guid      TEXT,
  tally_name      TEXT NOT NULL,
  tally_unit      TEXT,
  mapping_version INT NOT NULL DEFAULT 1,
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  updated_by      UUID,
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (company_name, master_type, local_entity_id)
);

ALTER TABLE tally_master_mappings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tally_master_mappings_staff_read ON tally_master_mappings;
CREATE POLICY tally_master_mappings_staff_read ON tally_master_mappings
  FOR SELECT TO authenticated
  USING (is_active_user() AND get_my_role() IN ('admin', 'accountant'));

REVOKE ALL ON TABLE tally_master_mappings FROM PUBLIC, anon;
GRANT SELECT ON TABLE tally_master_mappings TO authenticated;

CREATE OR REPLACE FUNCTION unlink_customer_tally_ledger(
  p_customer_id             UUID,
  p_expected_config_version INT,
  p_expected_company_name   TEXT,
  p_reason                  TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_cfg RECORD;
  v_old RECORD;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: only active admin or accountant can unlink customer Tally mappings';
  END IF;

  SELECT * INTO v_cfg FROM tally_config LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration is missing';
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version';
  END IF;
  IF LOWER(TRIM(v_cfg.company_name)) <> LOWER(TRIM(p_expected_company_name)) THEN
    RAISE EXCEPTION 'Tally company mismatch';
  END IF;

  SELECT id, tally_ledger_name, tally_guid INTO v_old FROM customers WHERE id = p_customer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

  UPDATE customers
  SET tally_ledger_name = NULL, tally_guid = NULL, updated_at = NOW()
  WHERE id = p_customer_id;

  UPDATE tally_master_mappings
  SET is_active = FALSE, mapping_version = mapping_version + 1, updated_by = v_uid, updated_at = NOW()
  WHERE company_name = v_cfg.company_name
    AND master_type = 'CUSTOMER_LEDGER'
    AND local_entity_id = p_customer_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (v_uid, 'TALLY_CUSTOMER_UNLINKED', 'customer', p_customer_id::TEXT,
    jsonb_build_object('ledger_name', v_old.tally_ledger_name, 'guid', v_old.tally_guid),
    jsonb_build_object('reason', NULLIF(TRIM(COALESCE(p_reason, '')), ''), 'company', v_cfg.company_name));

  RETURN jsonb_build_object('unlinked', TRUE, 'customer_id', p_customer_id);
END;
$$;

REVOKE ALL ON FUNCTION unlink_customer_tally_ledger(UUID, INT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION unlink_customer_tally_ledger(UUID, INT, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION unlink_variant_tally_stock_item(
  p_variant_id              UUID,
  p_expected_config_version INT,
  p_expected_company_name   TEXT,
  p_reason                  TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_cfg RECORD;
  v_old RECORD;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: only active admin or accountant can unlink variant Tally mappings';
  END IF;

  SELECT * INTO v_cfg FROM tally_config LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration is missing';
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version';
  END IF;
  IF LOWER(TRIM(v_cfg.company_name)) <> LOWER(TRIM(p_expected_company_name)) THEN
    RAISE EXCEPTION 'Tally company mismatch';
  END IF;

  SELECT id, tally_stock_item_name, tally_guid INTO v_old FROM variants WHERE id = p_variant_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Variant not found';
  END IF;

  UPDATE variants
  SET tally_stock_item_name = NULL, tally_guid = NULL
  WHERE id = p_variant_id;

  UPDATE tally_master_mappings
  SET is_active = FALSE, mapping_version = mapping_version + 1, updated_by = v_uid, updated_at = NOW()
  WHERE company_name = v_cfg.company_name
    AND master_type = 'VARIANT_STOCK_ITEM'
    AND local_entity_id = p_variant_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (v_uid, 'TALLY_VARIANT_UNLINKED', 'variant', p_variant_id::TEXT,
    jsonb_build_object('stock_item_name', v_old.tally_stock_item_name, 'guid', v_old.tally_guid),
    jsonb_build_object('reason', NULLIF(TRIM(COALESCE(p_reason, '')), ''), 'company', v_cfg.company_name));

  RETURN jsonb_build_object('unlinked', TRUE, 'variant_id', p_variant_id);
END;
$$;

REVOKE ALL ON FUNCTION unlink_variant_tally_stock_item(UUID, INT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION unlink_variant_tally_stock_item(UUID, INT, TEXT, TEXT) TO authenticated;

-- ── 6. Signed Decimal Stock Observations Table (T08) ──

CREATE TABLE IF NOT EXISTS tally_stock_observations (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_name       TEXT NOT NULL,
  variant_id         UUID NOT NULL REFERENCES variants(id),
  master_guid        TEXT,
  source_qty         NUMERIC(16,4),
  source_unit        TEXT,
  target_unit        TEXT NOT NULL,
  conversion_factor  NUMERIC(16,6) NOT NULL DEFAULT 1,
  conversion_version INT NOT NULL DEFAULT 1,
  converted_qty      NUMERIC(16,4),
  status             TEXT NOT NULL CHECK (status IN (
                       'VALID', 'ZERO', 'NEGATIVE', 'UNKNOWN_CONVERSION',
                       'UNIT_MISMATCH', 'MALFORMED', 'MISSING', 'STALE'
                     )),
  source_observed_at TIMESTAMPTZ,
  imported_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  imported_by        UUID
);

ALTER TABLE tally_stock_observations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tally_stock_obs_staff_read ON tally_stock_observations;
CREATE POLICY tally_stock_obs_staff_read ON tally_stock_observations
  FOR SELECT TO authenticated
  USING (is_active_user() AND get_my_role() IN ('admin', 'accountant'));

REVOKE ALL ON TABLE tally_stock_observations FROM PUBLIC, anon;
GRANT SELECT ON TABLE tally_stock_observations TO authenticated;

-- ── 7. Per-Record Master Setup Run Tracking (T10) ──

CREATE TABLE IF NOT EXISTS tally_master_setup_runs (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_name TEXT NOT NULL,
  master_type  TEXT NOT NULL CHECK (master_type IN ('SYSTEM_LEDGER', 'CUSTOMER_LEDGER', 'STOCK_ITEM')),
  local_id     TEXT NOT NULL,
  master_name  TEXT NOT NULL,
  status       TEXT NOT NULL CHECK (status IN ('PENDING', 'VERIFIED', 'FAILED', 'UNCERTAIN')),
  detail       TEXT,
  actor_id     UUID NOT NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE tally_master_setup_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tally_master_setup_runs_staff_read ON tally_master_setup_runs;
CREATE POLICY tally_master_setup_runs_staff_read ON tally_master_setup_runs
  FOR SELECT TO authenticated
  USING (is_active_user() AND get_my_role() IN ('admin', 'accountant'));

REVOKE ALL ON TABLE tally_master_setup_runs FROM PUBLIC, anon;
GRANT SELECT ON TABLE tally_master_setup_runs TO authenticated;
