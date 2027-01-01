-- ============================================================
-- 052_counter_billing_recovery.sql
-- Forward-only migration completing durable ledger-claim recovery
-- (leaves historical migrations 001-051 completely untouched):
--   1. get_active_counter_ledger_claim(uuid, text): read-only
--      authoritative claim lookup (NEVER exposes claim_token).
--   2. release_unsent_counter_ledger_claim(uuid, text): lets the
--      owning active accountant or active admin safely release an
--      interrupted CLAIMED (strictly unsent) claim after restart
--      without ever resetting SEND_AUTHORIZED / UNCERTAIN / REVIEW.
--   3. mark_counter_ledger_review(uuid, text): moves an ambiguous
--      or conflicting SEND_AUTHORIZED / UNCERTAIN readback into
--      REVIEW with audit trail, never dropping to FAILED.
-- ============================================================

BEGIN;

-- Align progress status CHECK constraint with counter_ledger_claims REVIEW state.
ALTER TABLE public.counter_ledger_setup_progress
  DROP CONSTRAINT IF EXISTS counter_ledger_setup_progress_status_check;
ALTER TABLE public.counter_ledger_setup_progress
  ADD CONSTRAINT counter_ledger_setup_progress_status_check
  CHECK (status IN ('PENDING_CREATE', 'UNCERTAIN', 'REVIEW', 'VERIFIED', 'FAILED'));

CREATE OR REPLACE FUNCTION public.get_active_counter_ledger_claim(
  p_customer_id           uuid,
  p_expected_company_name text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cfg   public.tally_config%ROWTYPE;
  v_comp  text;
  v_claim public.counter_ledger_claims%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  IF p_customer_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT * INTO v_cfg FROM public.tally_config LIMIT 1;
  v_comp := NULLIF(TRIM(COALESCE(p_expected_company_name, v_cfg.company_name, '')), '');

  -- Prefer any active unresolved claim first, then most recent historical claim.
  SELECT * INTO v_claim
  FROM public.counter_ledger_claims
  WHERE customer_id = p_customer_id
    AND (v_comp IS NULL OR LOWER(TRIM(company_name)) = LOWER(v_comp))
  ORDER BY
    CASE WHEN state IN ('CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW') THEN 0 ELSE 1 END,
    updated_at DESC,
    created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  -- Never expose claim_token through read RPCs.
  RETURN jsonb_build_object(
    'claim_id', v_claim.id,
    'customer_id', v_claim.customer_id,
    'company_name', v_claim.company_name,
    'company_guid', v_claim.company_guid,
    'config_version', v_claim.config_version,
    'ledger_name', v_claim.ledger_name,
    'state', v_claim.state,
    'actor_id', v_claim.actor_id,
    'operation_id', v_claim.operation_id,
    'verified_guid', v_claim.verified_guid,
    'detail', v_claim.detail,
    'created_at', v_claim.created_at,
    'updated_at', v_claim.updated_at,
    'is_owner', v_claim.actor_id = auth.uid(),
    'is_active_claim', v_claim.state IN ('CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW'),
    'company_matches_config', v_cfg.id IS NOT NULL AND LOWER(TRIM(v_claim.company_name)) = LOWER(TRIM(COALESCE(v_cfg.company_name, ''))),
    'config_version_matches', v_cfg.id IS NOT NULL AND v_claim.config_version = v_cfg.config_version
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.release_unsent_counter_ledger_claim(
  p_claim_id uuid,
  p_detail   text DEFAULT NULL
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_claim public.counter_ledger_claims%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  IF p_claim_id IS NULL THEN
    RAISE EXCEPTION 'Claim ID is required';
  END IF;

  SELECT * INTO v_claim
  FROM public.counter_ledger_claims
  WHERE id = p_claim_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;

  -- Only owning actor or active admin (supervised recovery) may release an unsent claim.
  IF v_claim.actor_id IS DISTINCT FROM auth.uid() AND NOT COALESCE(public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: only the owning actor or an administrator can release an unsent claim'
      USING ERRCODE = '42501';
  END IF;

  IF v_claim.state IS DISTINCT FROM 'CLAIMED' THEN
    RAISE EXCEPTION 'Cannot release claim in state %: only confirmed unsent CLAIMED operations may be released',
      v_claim.state;
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'FAILED',
         claim_token = NULL,
         detail = LEFT(COALESCE(NULLIF(TRIM(p_detail), ''), 'Released confirmed unsent claim'), 300),
         updated_at = NOW()
   WHERE id = v_claim.id;

  UPDATE public.counter_ledger_setup_progress
     SET status = 'FAILED',
         detail = LEFT(COALESCE(NULLIF(TRIM(p_detail), ''), 'Released confirmed unsent claim'), 300),
         updated_by = auth.uid(),
         updated_at = NOW()
   WHERE customer_id = v_claim.customer_id
     AND status <> 'VERIFIED';

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (
    auth.uid(),
    'COUNTER_LEDGER_CLAIM_RELEASED',
    'customer',
    v_claim.customer_id::text,
    jsonb_build_object('claim_id', v_claim.id, 'state', v_claim.state, 'owner', v_claim.actor_id),
    jsonb_build_object('claim_id', v_claim.id, 'state', 'FAILED', 'detail', LEFT(COALESCE(p_detail, ''), 200))
  );

  RETURN 'FAILED';
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_counter_ledger_review(
  p_claim_id uuid,
  p_detail   text DEFAULT NULL
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_claim public.counter_ledger_claims%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  IF p_claim_id IS NULL THEN
    RAISE EXCEPTION 'Claim ID is required';
  END IF;

  SELECT * INTO v_claim
  FROM public.counter_ledger_claims
  WHERE id = p_claim_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;

  IF v_claim.state IN ('VERIFIED', 'FAILED') THEN
    RAISE EXCEPTION 'Cannot move % ledger claim to REVIEW', v_claim.state;
  END IF;

  IF v_claim.state NOT IN ('SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW') THEN
    RAISE EXCEPTION 'Invalid state transition from % to REVIEW', v_claim.state;
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'REVIEW',
         claim_token = NULL,
         detail = LEFT(COALESCE(NULLIF(TRIM(p_detail), ''), detail, 'Manual review required'), 300),
         updated_at = NOW()
   WHERE id = v_claim.id;

  INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by, updated_at)
  VALUES (
    v_claim.customer_id,
    v_claim.company_name,
    v_claim.ledger_name,
    'REVIEW',
    LEFT(COALESCE(NULLIF(TRIM(p_detail), ''), 'Manual review required'), 300),
    auth.uid(),
    NOW()
  )
  ON CONFLICT (customer_id) DO UPDATE
    SET status = CASE WHEN counter_ledger_setup_progress.status = 'VERIFIED' THEN 'VERIFIED' ELSE 'REVIEW' END,
        detail = CASE WHEN counter_ledger_setup_progress.status = 'VERIFIED' THEN counter_ledger_setup_progress.detail ELSE EXCLUDED.detail END,
        updated_by = EXCLUDED.updated_by,
        updated_at = NOW();

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (
    auth.uid(),
    'COUNTER_LEDGER_REVIEW',
    'customer',
    v_claim.customer_id::text,
    jsonb_build_object('claim_id', v_claim.id, 'state', v_claim.state),
    jsonb_build_object('claim_id', v_claim.id, 'state', 'REVIEW', 'detail', LEFT(COALESCE(p_detail, ''), 200))
  );

  RETURN 'REVIEW';
END;
$$;

REVOKE ALL ON FUNCTION public.get_active_counter_ledger_claim(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.release_unsent_counter_ledger_claim(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_counter_ledger_review(uuid, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_active_counter_ledger_claim(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.release_unsent_counter_ledger_claim(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_counter_ledger_review(uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
