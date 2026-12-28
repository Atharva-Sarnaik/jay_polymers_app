-- ============================================================
-- 035_phase4_5_hardening.sql
-- Forward Migration (preserves 001-034):
--   - T11: Worker claim_generation fencing token so stale/expired
--          worker completions can never overwrite a newer claim.
--   - T11: Worker lease renewal, completion, and failure RPCs
--          restricted from PUBLIC/anon/authenticated.
--   - T11: Column-level hide of tally_workers.token_sha256 from
--          ordinary authenticated table reads.
--   - T10: Narrow record_tally_master_setup_result RPC.
-- ============================================================

-- ── 1. Hide sensitive worker token hash from ordinary SELECT ──

REVOKE SELECT ON TABLE tally_workers FROM authenticated;
GRANT SELECT (
  id, environment, company_name, company_guid, display_name,
  read_only, can_read_masters, can_post_vouchers, status,
  last_heartbeat_at, revoked_at, revoked_by, created_by,
  created_at, updated_at
) ON TABLE tally_workers TO authenticated;

-- ── 2. Claim Generation Fencing on tally_worker_jobs ──

ALTER TABLE tally_worker_jobs
  ADD COLUMN IF NOT EXISTS claim_generation INT NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION claim_tally_worker_job(
  p_worker_token_sha256 TEXT,
  p_lease_seconds       INT DEFAULT 120,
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
      claim_generation = claim_generation + 1,
      updated_at = NOW()
  WHERE id = v_job.id
  RETURNING * INTO v_job;

  RETURN jsonb_build_object(
    'claimed', TRUE,
    'job_id', v_job.id,
    'job_type', v_job.job_type,
    'company_name', v_job.company_name,
    'payload', v_job.payload,
    'attempt_count', v_job.attempt_count,
    'claim_generation', v_job.claim_generation
  );
END;
$$;

REVOKE ALL ON FUNCTION claim_tally_worker_job(TEXT, INT, TEXT) FROM PUBLIC, anon, authenticated;

-- Remove old 2-arg overload so PostgREST/RPC callers cannot bypass claim_generation
DROP FUNCTION IF EXISTS claim_tally_worker_job(TEXT, INT);

CREATE OR REPLACE FUNCTION renew_tally_worker_lease(
  p_worker_token_sha256 TEXT,
  p_job_id              UUID,
  p_claim_generation    INT,
  p_lease_seconds       INT DEFAULT 120
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_worker RECORD;
  v_lease  INT := GREATEST(15, LEAST(COALESCE(p_lease_seconds, 120), 600));
  v_rows   INT := 0;
BEGIN
  SELECT * INTO v_worker FROM tally_workers WHERE token_sha256 = p_worker_token_sha256 LIMIT 1;
  IF NOT FOUND OR v_worker.status <> 'ACTIVE' OR v_worker.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'WORKER_UNAUTHORIZED: inactive or unknown worker';
  END IF;

  UPDATE tally_worker_jobs
  SET lease_expires_at = NOW() + make_interval(secs => v_lease),
      updated_at = NOW()
  WHERE id = p_job_id
    AND claimed_by = v_worker.id
    AND status = 'CLAIMED'
    AND claim_generation = p_claim_generation
    AND lease_expires_at > NOW();
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  IF v_rows <> 1 THEN
    RETURN jsonb_build_object('renewed', FALSE, 'reason', 'STALE_OR_EXPIRED_CLAIM');
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;
  RETURN jsonb_build_object('renewed', TRUE, 'job_id', p_job_id, 'claim_generation', p_claim_generation);
END;
$$;

REVOKE ALL ON FUNCTION renew_tally_worker_lease(TEXT, UUID, INT, INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION complete_tally_worker_job(
  p_worker_token_sha256 TEXT,
  p_job_id              UUID,
  p_claim_generation    INT,
  p_result              JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_worker RECORD;
  v_rows   INT := 0;
BEGIN
  SELECT * INTO v_worker FROM tally_workers WHERE token_sha256 = p_worker_token_sha256 LIMIT 1;
  IF NOT FOUND OR v_worker.status <> 'ACTIVE' OR v_worker.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'WORKER_UNAUTHORIZED: inactive or unknown worker';
  END IF;

  UPDATE tally_worker_jobs
  SET status = 'COMPLETED',
      result = p_result,
      last_error = NULL,
      lease_expires_at = NULL,
      updated_at = NOW()
  WHERE id = p_job_id
    AND claimed_by = v_worker.id
    AND status = 'CLAIMED'
    AND claim_generation = p_claim_generation;
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  IF v_rows <> 1 THEN
    RETURN jsonb_build_object('completed', FALSE, 'reason', 'STALE_CLAIM_REJECTED');
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;
  RETURN jsonb_build_object('completed', TRUE, 'job_id', p_job_id, 'claim_generation', p_claim_generation);
END;
$$;

REVOKE ALL ON FUNCTION complete_tally_worker_job(TEXT, UUID, INT, JSONB) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION fail_tally_worker_job(
  p_worker_token_sha256 TEXT,
  p_job_id              UUID,
  p_claim_generation    INT,
  p_error               TEXT,
  p_final_status        TEXT DEFAULT 'FAILED'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_worker RECORD;
  v_rows   INT := 0;
  v_status TEXT := UPPER(TRIM(COALESCE(p_final_status, 'FAILED')));
BEGIN
  IF v_status NOT IN ('PENDING', 'FAILED', 'BLOCKED', 'UNCERTAIN') THEN
    RAISE EXCEPTION 'Invalid failure status %', v_status;
  END IF;

  SELECT * INTO v_worker FROM tally_workers WHERE token_sha256 = p_worker_token_sha256 LIMIT 1;
  IF NOT FOUND OR v_worker.status <> 'ACTIVE' OR v_worker.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'WORKER_UNAUTHORIZED: inactive or unknown worker';
  END IF;

  UPDATE tally_worker_jobs
  SET status = v_status,
      last_error = LEFT(COALESCE(p_error, ''), 500),
      claimed_by = CASE WHEN v_status = 'PENDING' THEN NULL ELSE claimed_by END,
      lease_expires_at = NULL,
      updated_at = NOW()
  WHERE id = p_job_id
    AND claimed_by = v_worker.id
    AND status = 'CLAIMED'
    AND claim_generation = p_claim_generation;
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  IF v_rows <> 1 THEN
    RETURN jsonb_build_object('updated', FALSE, 'reason', 'STALE_CLAIM_REJECTED');
  END IF;

  UPDATE tally_workers SET last_heartbeat_at = NOW(), updated_at = NOW() WHERE id = v_worker.id;
  RETURN jsonb_build_object('updated', TRUE, 'job_id', p_job_id, 'status', v_status);
END;
$$;

REVOKE ALL ON FUNCTION fail_tally_worker_job(TEXT, UUID, INT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

-- ── 3. Narrow RPC for Per-Record Master Setup Tracking (T10) ──

CREATE OR REPLACE FUNCTION record_tally_master_setup_result(
  p_company_name TEXT,
  p_master_type  TEXT,
  p_local_id     TEXT,
  p_master_name  TEXT,
  p_status       TEXT,
  p_detail       TEXT DEFAULT NULL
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
  IF v_uid IS NULL OR NOT is_active_user() OR get_my_role() NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: only active admin or accountant can record master setup outcomes';
  END IF;

  INSERT INTO tally_master_setup_runs (company_name, master_type, local_id, master_name, status, detail, actor_id)
  VALUES (TRIM(p_company_name), UPPER(TRIM(p_master_type)), TRIM(p_local_id), TRIM(p_master_name), UPPER(TRIM(p_status)), LEFT(COALESCE(p_detail, ''), 500), v_uid)
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('run_id', v_id, 'status', UPPER(TRIM(p_status)));
END;
$$;

REVOKE ALL ON FUNCTION record_tally_master_setup_result(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION record_tally_master_setup_result(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;
