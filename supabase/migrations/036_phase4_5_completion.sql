-- ============================================================
-- 036_phase4_5_completion.sql
-- Forward Migration (preserves 001-035):
--   - T11: Add company_guid scoping to tally_worker_jobs so
--          same-name Tally companies with different GUIDs can
--          never be confused.
--   - T11: Enforce can_read_masters permission in
--          claim_tally_worker_job.
--   - T11: Add heartbeat_tally_worker (backend-only) and
--          enqueue_tally_worker_job (staff read-only allowlist).
--   - T08/N07/N08: Add raw_source_balance and reason columns to
--          tally_stock_observations plus narrow
--          record_tally_stock_observations RPC.
--   - Preserve all existing Phase 0-5 safeguards and grants.
-- ============================================================

-- ── 1. Company GUID Scoping on Worker Jobs (T11) ──

ALTER TABLE tally_worker_jobs
  ADD COLUMN IF NOT EXISTS company_guid TEXT;

-- ── 2. Worker Claim Enforcement: can_read_masters + company_guid ──

CREATE OR REPLACE FUNCTION claim_tally_worker_job(
  p_worker_token_sha256   TEXT,
  p_lease_seconds         INT DEFAULT 120,
  p_expected_company_guid TEXT DEFAULT NULL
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
  IF p_expected_company_guid IS NOT NULL
     AND v_worker.company_guid IS NOT NULL
     AND LOWER(TRIM(p_expected_company_guid)) <> LOWER(TRIM(v_worker.company_guid)) THEN
    RAISE EXCEPTION 'WORKER_COMPANY_MISMATCH: company GUID does not match registered worker';
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;

  SELECT * INTO v_job
  FROM tally_worker_jobs j
  WHERE j.environment = v_worker.environment
    AND LOWER(j.company_name) = LOWER(v_worker.company_name)
    AND (
      -- When either side carries a company_guid, require exact GUID agreement
      (j.company_guid IS NULL AND v_worker.company_guid IS NULL)
      OR (
        j.company_guid IS NOT NULL
        AND v_worker.company_guid IS NOT NULL
        AND LOWER(TRIM(j.company_guid)) = LOWER(TRIM(v_worker.company_guid))
      )
      OR (j.company_guid IS NULL AND v_worker.company_guid IS NOT NULL)
    )
    AND (
      j.status = 'PENDING'
      OR (j.status = 'CLAIMED' AND j.lease_expires_at < NOW() AND j.job_type <> 'POST_SALES_VOUCHER')
    )
    AND (
      NOT v_worker.read_only
      OR j.job_type IN ('TEST_CONNECTION', 'FETCH_LEDGERS', 'FETCH_STOCK_ITEMS', 'FETCH_STOCK_SUMMARY', 'FIND_VOUCHER', 'PREVIEW_PAYMENTS')
    )
    AND (
      v_worker.can_read_masters
      OR j.job_type NOT IN ('FETCH_LEDGERS', 'FETCH_STOCK_ITEMS', 'FETCH_STOCK_SUMMARY')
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
      claim_generation = claim_generation + 1,
      updated_at = NOW()
  WHERE id = v_job.id
  RETURNING * INTO v_job;

  RETURN jsonb_build_object(
    'claimed', TRUE,
    'job_id', v_job.id,
    'job_type', v_job.job_type,
    'company_name', v_job.company_name,
    'company_guid', v_job.company_guid,
    'payload', v_job.payload,
    'attempt_count', v_job.attempt_count,
    'claim_generation', v_job.claim_generation
  );
END;
$$;

REVOKE ALL ON FUNCTION claim_tally_worker_job(TEXT, INT, TEXT) FROM PUBLIC, anon, authenticated;

-- ── 3. Worker Startup Heartbeat (Backend-Only) ──

CREATE OR REPLACE FUNCTION heartbeat_tally_worker(
  p_worker_token_sha256   TEXT,
  p_expected_company_guid TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_worker RECORD;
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
  IF p_expected_company_guid IS NOT NULL
     AND v_worker.company_guid IS NOT NULL
     AND LOWER(TRIM(p_expected_company_guid)) <> LOWER(TRIM(v_worker.company_guid)) THEN
    RAISE EXCEPTION 'WORKER_COMPANY_MISMATCH: company GUID does not match registered worker';
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;
  RETURN jsonb_build_object(
    'ok', TRUE,
    'status', v_worker.status,
    'company_name', v_worker.company_name,
    'read_only', v_worker.read_only
  );
END;
$$;

REVOKE ALL ON FUNCTION heartbeat_tally_worker(TEXT, TEXT) FROM PUBLIC, anon, authenticated;

-- ── 4. Enqueue Read-Only Worker Job RPC (Staff Only, Allowlisted) ──

CREATE OR REPLACE FUNCTION enqueue_tally_worker_job(
  p_environment  TEXT,
  p_company_name TEXT,
  p_company_guid TEXT DEFAULT NULL,
  p_job_type     TEXT DEFAULT NULL,
  p_payload      JSONB DEFAULT '{}'::JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  UUID := auth.uid();
  v_type TEXT := UPPER(TRIM(COALESCE(p_job_type, '')));
  v_cfg  RECORD;
  v_id   UUID;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: only active admin or accountant can enqueue Tally worker jobs';
  END IF;

  IF v_type NOT IN (
    'TEST_CONNECTION', 'FETCH_LEDGERS', 'FETCH_STOCK_ITEMS',
    'FETCH_STOCK_SUMMARY', 'FIND_VOUCHER', 'PREVIEW_PAYMENTS'
  ) THEN
    RAISE EXCEPTION 'READ_ONLY_MODE: job type % is not allowed in Phase 5', v_type;
  END IF;

  SELECT * INTO v_cfg FROM tally_config LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration is missing';
  END IF;
  IF NOT COALESCE(v_cfg.worker_mode_enabled, FALSE) THEN
    RAISE EXCEPTION 'Worker mode is not enabled in tally_config';
  END IF;
  IF LOWER(TRIM(v_cfg.company_name)) <> LOWER(TRIM(COALESCE(p_company_name, ''))) THEN
    RAISE EXCEPTION 'Tally company mismatch: configured "%", requested "%"', v_cfg.company_name, p_company_name;
  END IF;
  IF NULLIF(TRIM(COALESCE(p_company_guid, '')), '') IS NOT NULL
     AND v_cfg.company_guid IS NOT NULL
     AND LOWER(TRIM(p_company_guid)) <> LOWER(TRIM(v_cfg.company_guid)) THEN
    RAISE EXCEPTION 'Tally company GUID mismatch: configured "%", requested "%"', v_cfg.company_guid, p_company_guid;
  END IF;

  INSERT INTO tally_worker_jobs (
    environment, company_name, company_guid, job_type, payload, status, requested_by
  )
  VALUES (
    TRIM(p_environment),
    TRIM(v_cfg.company_name),
    COALESCE(NULLIF(TRIM(COALESCE(p_company_guid, '')), ''), v_cfg.company_guid),
    v_type,
    COALESCE(p_payload, '{}'::JSONB),
    'PENDING',
    v_uid
  )
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('job_id', v_id, 'status', 'PENDING', 'job_type', v_type);
END;
$$;

REVOKE ALL ON FUNCTION enqueue_tally_worker_job(TEXT, TEXT, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION enqueue_tally_worker_job(TEXT, TEXT, TEXT, TEXT, JSONB) TO authenticated;

-- ── 5. Stock Observation Metadata Persistence (T08, N07, N08) ──

ALTER TABLE tally_stock_observations
  ADD COLUMN IF NOT EXISTS raw_source_balance TEXT,
  ADD COLUMN IF NOT EXISTS reason TEXT;

CREATE OR REPLACE FUNCTION record_tally_stock_observations(
  p_expected_config_version BIGINT,
  p_expected_company_name   TEXT,
  p_observations            JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      UUID := auth.uid();
  v_cfg      RECORD;
  v_obs      JSONB;
  v_inserted INT := 0;
  v_status   TEXT;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: only active admin or accountant can record stock observations';
  END IF;

  SELECT * INTO v_cfg FROM tally_config LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration is missing';
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version';
  END IF;
  IF LOWER(TRIM(v_cfg.company_name)) <> LOWER(TRIM(COALESCE(p_expected_company_name, ''))) THEN
    RAISE EXCEPTION 'Tally company mismatch';
  END IF;
  IF p_observations IS NULL OR jsonb_typeof(p_observations) <> 'array' THEN
    RAISE EXCEPTION 'Observations payload must be a JSON array';
  END IF;

  FOR v_obs IN SELECT * FROM jsonb_array_elements(p_observations) LOOP
    v_status := UPPER(TRIM(COALESCE(v_obs ->> 'status', '')));
    IF v_status NOT IN (
      'VALID', 'ZERO', 'NEGATIVE', 'UNKNOWN_CONVERSION',
      'UNIT_MISMATCH', 'MALFORMED', 'MISSING', 'STALE'
    ) THEN
      RAISE EXCEPTION 'Invalid stock observation status: %', v_status;
    END IF;

    INSERT INTO tally_stock_observations (
      company_name, variant_id, master_guid, raw_source_balance,
      source_qty, source_unit, target_unit, conversion_factor,
      conversion_version, converted_qty, status, reason,
      source_observed_at, imported_at, imported_by
    )
    VALUES (
      v_cfg.company_name,
      (v_obs ->> 'variant_id')::UUID,
      NULLIF(TRIM(COALESCE(v_obs ->> 'master_guid', '')), ''),
      v_obs ->> 'raw_source_balance',
      CASE WHEN jsonb_typeof(v_obs -> 'source_qty') = 'number' THEN (v_obs ->> 'source_qty')::NUMERIC(16,4) ELSE NULL END,
      NULLIF(TRIM(COALESCE(v_obs ->> 'source_unit', '')), ''),
      COALESCE(NULLIF(TRIM(COALESCE(v_obs ->> 'target_unit', '')), ''), 'Nos'),
      CASE WHEN jsonb_typeof(v_obs -> 'conversion_factor') = 'number' THEN (v_obs ->> 'conversion_factor')::NUMERIC(16,6) ELSE 1 END,
      CASE WHEN jsonb_typeof(v_obs -> 'conversion_version') = 'number' THEN (v_obs ->> 'conversion_version')::INT ELSE 1 END,
      CASE WHEN jsonb_typeof(v_obs -> 'converted_qty') = 'number' THEN (v_obs ->> 'converted_qty')::NUMERIC(16,4) ELSE NULL END,
      v_status,
      LEFT(COALESCE(v_obs ->> 'reason', ''), 500),
      CASE WHEN NULLIF(TRIM(COALESCE(v_obs ->> 'source_observed_at', '')), '') IS NOT NULL
           THEN (v_obs ->> 'source_observed_at')::TIMESTAMPTZ ELSE NULL END,
      NOW(),
      v_uid
    );
    v_inserted := v_inserted + 1;
  END LOOP;

  RETURN jsonb_build_object('inserted_count', v_inserted);
END;
$$;

REVOKE ALL ON FUNCTION record_tally_stock_observations(BIGINT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION record_tally_stock_observations(BIGINT, TEXT, JSONB) TO authenticated;
