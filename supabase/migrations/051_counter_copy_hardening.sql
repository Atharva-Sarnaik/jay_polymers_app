-- ============================================================
-- 051_counter_copy_hardening.sql
-- Forward-only hardening addressing independent review Fixes 1-9
-- (leaves historical migrations 001-050 completely untouched):
--   Fix 1: Exclusive customer-to-Tally ledger ownership across ALL
--          writers + read-only conflict report RPC.
--   Fix 2: Exact server-backed Tally customer identity lookup
--          independent of paginated search.
--   Fix 3: Durable exclusive ledger creation claim/send/readback
--          state machine; locks down legacy progress overwrite RPC.
--   Fix 4: Mandatory fresh checkout_approvals check for every new
--          counter order; safe unsubmitted approval cancel RPC.
--   Fix 7: Truthful server-backed stock availability RPC reusing
--          recent_stock() and open commitments.
--   Fix 9: Immutable server-stored bulk-copy preview token; locks
--          down obsolete tokenless commit_copy_variants signature.
-- ============================================================

BEGIN;

-- ── Fix 1: Exclusive Customer-to-Tally Ledger Ownership ───────

CREATE OR REPLACE FUNCTION public.tally_customer_mapping_conflicts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_result jsonb;
BEGIN
  PERFORM require_accounts();

  WITH guid_dups AS (
    SELECT 'GUID' AS conflict_type,
           LOWER(TRIM(tally_guid)) AS identity_key,
           jsonb_agg(jsonb_build_object(
             'id', id, 'name', name, 'lifecycle_state', lifecycle_state,
             'tally_ledger_name', tally_ledger_name, 'tally_guid', tally_guid
           ) ORDER BY id) AS customers
    FROM public.customers
    WHERE NULLIF(TRIM(COALESCE(tally_guid, '')), '') IS NOT NULL
    GROUP BY LOWER(TRIM(tally_guid))
    HAVING COUNT(*) > 1
  ),
  name_dups AS (
    SELECT 'LEDGER_NAME' AS conflict_type,
           LOWER(TRIM(tally_ledger_name)) AS identity_key,
           jsonb_agg(jsonb_build_object(
             'id', id, 'name', name, 'lifecycle_state', lifecycle_state,
             'tally_ledger_name', tally_ledger_name, 'tally_guid', tally_guid
           ) ORDER BY id) AS customers
    FROM public.customers
    WHERE NULLIF(TRIM(COALESCE(tally_ledger_name, '')), '') IS NOT NULL
    GROUP BY LOWER(TRIM(tally_ledger_name))
    HAVING COUNT(*) > 1
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(c)), '[]'::jsonb)
  INTO v_result
  FROM (SELECT * FROM guid_dups UNION ALL SELECT * FROM name_dups) c;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.map_customer_tally_ledger(
  p_customer_id             uuid,
  p_ledger_name             text,
  p_expected_config_version bigint,
  p_expected_company_name   text,
  p_guid                    text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ledger   text := TRIM(COALESCE(p_ledger_name, ''));
  v_comp     text := TRIM(COALESCE(p_expected_company_name, ''));
  v_guid     text := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cfg      RECORD;
  v_target   public.customers%ROWTYPE;
  v_cnt      int := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;
  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;
  IF v_comp = '' THEN
    RAISE EXCEPTION 'Expected company_name is required';
  END IF;
  IF v_ledger = '' THEN
    RAISE EXCEPTION 'Tally ledger name cannot be empty';
  END IF;
  IF v_guid IS NULL THEN
    RAISE EXCEPTION 'Verified Tally ledger GUID is required';
  END IF;

  SELECT COUNT(*)::int INTO v_cnt FROM public.tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name
    INTO v_cfg FROM public.tally_config LIMIT 1 FOR SHARE;
  IF NOT v_cfg.is_enabled OR v_cfg.issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Tally mapping blocked: issuer mode is %', v_cfg.issuer_mode;
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version (expected %, current %)',
      p_expected_config_version, v_cfg.config_version;
  END IF;
  IF TRIM(COALESCE(v_cfg.company_name, '')) = ''
     OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)',
      p_expected_company_name, v_cfg.company_name;
  END IF;

  -- Shared lock across every customer-Tally writer prevents races.
  PERFORM pg_advisory_xact_lock(hashtext('tally_cust_lock'));

  SELECT * INTO v_target FROM public.customers WHERE id = p_customer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer % not found; 0 rows updated', p_customer_id;
  END IF;
  IF v_target.lifecycle_state IS DISTINCT FROM 'ACTIVE' OR v_target.is_active IS NOT TRUE THEN
    RAISE EXCEPTION 'Customer % is inactive and cannot receive a new Tally ledger link', p_customer_id;
  END IF;

  -- Idempotent replay of exact same verified ownership.
  IF LOWER(TRIM(COALESCE(v_target.tally_guid, ''))) = LOWER(v_guid)
     AND LOWER(TRIM(COALESCE(v_target.tally_ledger_name, ''))) = LOWER(v_ledger) THEN
    RETURN jsonb_build_object(
      'updated_count', 1,
      'customer_id', p_customer_id,
      'tally_ledger_name', v_target.tally_ledger_name,
      'tally_guid', v_target.tally_guid,
      'idempotent', TRUE
    );
  END IF;

  -- Block hijacking any ledger identity already owned by another customer (even disabled/archived).
  IF EXISTS (
    SELECT 1 FROM public.customers other
    WHERE other.id <> p_customer_id
      AND LOWER(TRIM(COALESCE(other.tally_guid, ''))) = LOWER(v_guid)
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_TALLY_LEDGER_IDENTITY: Tally ledger GUID is already owned by another customer.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.customers other
    WHERE other.id <> p_customer_id
      AND LOWER(TRIM(COALESCE(other.tally_ledger_name, ''))) = LOWER(v_ledger)
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_TALLY_LEDGER_IDENTITY: Tally ledger "%" is already owned by another customer.', v_ledger;
  END IF;

  UPDATE public.customers
  SET
    tally_ledger_name = v_ledger,
    tally_guid        = v_guid,
    tally_synced_at   = NOW(),
    updated_at        = NOW()
  WHERE id = p_customer_id;

  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  IF v_cnt = 0 THEN
    RAISE EXCEPTION 'Customer % not found; 0 rows updated', p_customer_id;
  END IF;

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (
    auth.uid(),
    'TALLY_CUSTOMER_MAPPED',
    'customer',
    p_customer_id::text,
    jsonb_build_object('ledger_name', v_target.tally_ledger_name, 'guid', v_target.tally_guid),
    jsonb_build_object('ledger_name', v_ledger, 'guid', v_guid, 'company', v_cfg.company_name)
  );

  RETURN jsonb_build_object(
    'updated_count', v_cnt,
    'customer_id', p_customer_id,
    'tally_ledger_name', v_ledger,
    'tally_guid', v_guid
  );
END;
$$;

-- ── Fix 2: Exact Server-Backed Tally Identity Lookup ──────────

CREATE OR REPLACE FUNCTION public.find_customer_by_tally_identity(
  p_company_name text,
  p_guid         text,
  p_ledger_name  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_comp   text := LOWER(TRIM(COALESCE(p_company_name, '')));
  v_guid   text := LOWER(TRIM(COALESCE(p_guid, '')));
  v_name   text := LOWER(TRIM(COALESCE(p_ledger_name, '')));
  v_cfg    public.tally_config%ROWTYPE;
  v_by_guid jsonb;
  v_by_name jsonb;
BEGIN
  PERFORM require_accounts();

  SELECT * INTO STRICT v_cfg FROM public.tally_config LIMIT 1;
  IF v_comp = '' OR LOWER(TRIM(COALESCE(v_cfg.company_name, ''))) <> v_comp THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)', p_company_name, v_cfg.company_name;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id, 'name', c.name, 'phone', c.phone, 'email', c.email, 'address', c.address,
    'gstin', c.gstin, 'state_code', c.state_code, 'gst_registration_type', c.gst_registration_type,
    'tally_ledger_name', c.tally_ledger_name, 'tally_guid', c.tally_guid,
    'credit_limit', c.credit_limit, 'is_unlimited_credit', c.is_unlimited_credit,
    'is_active', c.is_active, 'lifecycle_state', c.lifecycle_state
  ) ORDER BY c.id), '[]'::jsonb)
  INTO v_by_guid
  FROM public.customers c
  WHERE v_guid <> '' AND LOWER(TRIM(COALESCE(c.tally_guid, ''))) = v_guid;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id, 'name', c.name, 'phone', c.phone, 'email', c.email, 'address', c.address,
    'gstin', c.gstin, 'state_code', c.state_code, 'gst_registration_type', c.gst_registration_type,
    'tally_ledger_name', c.tally_ledger_name, 'tally_guid', c.tally_guid,
    'credit_limit', c.credit_limit, 'is_unlimited_credit', c.is_unlimited_credit,
    'is_active', c.is_active, 'lifecycle_state', c.lifecycle_state
  ) ORDER BY c.id), '[]'::jsonb)
  INTO v_by_name
  FROM public.customers c
  WHERE v_name <> ''
    AND (LOWER(TRIM(COALESCE(c.tally_ledger_name, ''))) = v_name
         OR LOWER(TRIM(COALESCE(c.name, ''))) = v_name);

  RETURN jsonb_build_object(
    'guid_matches', v_by_guid,
    'name_matches', v_by_name
  );
END;
$$;

-- ── Fix 3: Durable Exclusive Ledger Creation State Machine ────

CREATE TABLE IF NOT EXISTS public.counter_ledger_claims (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id    uuid NOT NULL REFERENCES public.customers(id),
  company_name   text NOT NULL,
  company_guid   text,
  config_version bigint NOT NULL,
  ledger_name    text NOT NULL,
  state          text NOT NULL CHECK (state IN ('CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW', 'VERIFIED', 'FAILED')),
  claim_token    uuid,
  actor_id       uuid NOT NULL REFERENCES auth.users(id),
  operation_id   text NOT NULL,
  verified_guid  text,
  detail         text,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (actor_id, operation_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_counter_ledger_claims_active_cust
  ON public.counter_ledger_claims (customer_id, LOWER(TRIM(company_name)))
  WHERE state IN ('CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW');

ALTER TABLE public.counter_ledger_claims ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.counter_ledger_claims FROM PUBLIC, anon, authenticated;

-- Lock down legacy client-controlled status overwrite RPC.
CREATE OR REPLACE FUNCTION public.record_counter_ledger_progress(
  p_customer_id  uuid,
  p_company_name text,
  p_ledger_name  text,
  p_status       text,
  p_detail       text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Legacy progress overwrite is disabled; use claim_counter_ledger_create and complete_counter_ledger_from_readback.';
END;
$$;
REVOKE ALL ON FUNCTION public.record_counter_ledger_progress(uuid, text, text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.claim_counter_ledger_create(
  p_customer_id             uuid,
  p_operation_id            text,
  p_ledger_name             text,
  p_expected_config_version bigint,
  p_expected_company_name   text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_op       text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_ledger   text := NULLIF(TRIM(COALESCE(p_ledger_name, '')), '');
  v_comp     text := NULLIF(TRIM(COALESCE(p_expected_company_name, '')), '');
  v_cfg      public.tally_config%ROWTYPE;
  v_cust     public.customers%ROWTYPE;
  v_existing public.counter_ledger_claims%ROWTYPE;
  v_claim    public.counter_ledger_claims%ROWTYPE;
  v_token    uuid;
BEGIN
  PERFORM require_accounts();

  IF v_op IS NULL OR v_ledger IS NULL OR v_comp IS NULL OR p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Customer, operation ID, ledger name, company, and config version are required';
  END IF;

  SELECT * INTO STRICT v_cfg FROM public.tally_config LIMIT 1 FOR SHARE;
  IF v_cfg.is_enabled IS NOT TRUE
     OR v_cfg.issuer_mode IS DISTINCT FROM 'TALLY'
     OR v_cfg.config_version IS DISTINCT FROM p_expected_config_version
     OR LOWER(TRIM(COALESCE(v_cfg.company_name, ''))) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Tally configuration changed or wrong company selected';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('tally_cust_lock'));

  -- True replay for same (actor, operation_id).
  SELECT * INTO v_existing
  FROM public.counter_ledger_claims
  WHERE actor_id = v_uid AND operation_id = v_op
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing.customer_id IS DISTINCT FROM p_customer_id
       OR LOWER(TRIM(v_existing.company_name)) <> LOWER(v_comp)
       OR LOWER(TRIM(v_existing.ledger_name)) <> LOWER(v_ledger) THEN
      RAISE EXCEPTION 'LEDGER_CLAIM_CONFLICT: operation ID already used with different details';
    END IF;
    RETURN jsonb_build_object(
      'claim_id', v_existing.id,
      'state', v_existing.state,
      'claim_token', CASE WHEN v_existing.state = 'CLAIMED' THEN v_existing.claim_token ELSE NULL END,
      'replayed', TRUE
    );
  END IF;

  SELECT * INTO v_cust FROM public.customers WHERE id = p_customer_id FOR UPDATE;
  IF NOT FOUND OR v_cust.lifecycle_state IS DISTINCT FROM 'ACTIVE' OR v_cust.is_active IS NOT TRUE THEN
    RAISE EXCEPTION 'Customer is missing or inactive';
  END IF;
  IF NULLIF(TRIM(COALESCE(v_cust.tally_guid, '')), '') IS NOT NULL
     AND NULLIF(TRIM(COALESCE(v_cust.tally_ledger_name, '')), '') IS NOT NULL THEN
    RAISE EXCEPTION 'Customer already has a verified Tally ledger link';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.customers other
    WHERE other.id <> p_customer_id
      AND LOWER(TRIM(COALESCE(other.tally_ledger_name, ''))) = LOWER(v_ledger)
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_TALLY_LEDGER_IDENTITY: ledger name is already owned by another customer';
  END IF;

  SELECT * INTO v_existing
  FROM public.counter_ledger_claims
  WHERE customer_id = p_customer_id
    AND LOWER(TRIM(company_name)) = LOWER(v_comp)
    AND state IN ('CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW')
  FOR UPDATE;
  IF FOUND THEN
    RAISE EXCEPTION 'LEDGER_CLAIM_ACTIVE: existing ledger creation is % (claim %). Reconcile by readback before retrying.',
      v_existing.state, v_existing.id;
  END IF;

  v_token := gen_random_uuid();
  INSERT INTO public.counter_ledger_claims (
    customer_id, company_name, company_guid, config_version, ledger_name,
    state, claim_token, actor_id, operation_id
  )
  VALUES (
    p_customer_id, v_cfg.company_name, v_cfg.company_guid, v_cfg.config_version, v_ledger,
    'CLAIMED', v_token, v_uid, v_op
  )
  RETURNING * INTO v_claim;

  INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by, updated_at)
  VALUES (p_customer_id, v_cfg.company_name, v_ledger, 'PENDING_CREATE', 'Claim ' || v_claim.id::text, v_uid, NOW())
  ON CONFLICT (customer_id) DO UPDATE
    SET company_name = EXCLUDED.company_name,
        ledger_name = EXCLUDED.ledger_name,
        status = 'PENDING_CREATE',
        detail = EXCLUDED.detail,
        updated_by = EXCLUDED.updated_by,
        updated_at = NOW();

  RETURN jsonb_build_object(
    'claim_id', v_claim.id,
    'state', v_claim.state,
    'claim_token', v_token,
    'replayed', FALSE
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.authorize_counter_ledger_send(
  p_claim_id                uuid,
  p_claim_token             uuid,
  p_expected_config_version bigint,
  p_expected_company_name   text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_claim public.counter_ledger_claims%ROWTYPE;
  v_cfg   public.tally_config%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  SELECT * INTO STRICT v_cfg FROM public.tally_config LIMIT 1 FOR SHARE;
  IF v_cfg.is_enabled IS NOT TRUE
     OR v_cfg.issuer_mode IS DISTINCT FROM 'TALLY'
     OR v_cfg.config_version IS DISTINCT FROM p_expected_config_version
     OR LOWER(TRIM(COALESCE(v_cfg.company_name, ''))) <> LOWER(TRIM(COALESCE(p_expected_company_name, ''))) THEN
    RAISE EXCEPTION 'Tally configuration changed or wrong company selected';
  END IF;

  SELECT * INTO v_claim FROM public.counter_ledger_claims WHERE id = p_claim_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;
  IF v_claim.actor_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden: claim belongs to another actor';
  END IF;
  IF v_claim.state IS DISTINCT FROM 'CLAIMED'
     OR p_claim_token IS NULL
     OR v_claim.claim_token IS DISTINCT FROM p_claim_token THEN
    RAISE EXCEPTION 'Invalid or already-consumed ledger send token';
  END IF;
  IF v_claim.config_version IS DISTINCT FROM v_cfg.config_version
     OR LOWER(TRIM(v_claim.company_name)) <> LOWER(TRIM(v_cfg.company_name)) THEN
    RAISE EXCEPTION 'Ledger claim route no longer matches active Tally configuration';
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'SEND_AUTHORIZED',
         claim_token = NULL,
         updated_at = NOW()
   WHERE id = v_claim.id;

  RETURN 'SEND_AUTHORIZED';
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_counter_ledger_uncertain(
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

  SELECT * INTO v_claim FROM public.counter_ledger_claims WHERE id = p_claim_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;
  IF v_claim.state = 'VERIFIED' THEN
    RAISE EXCEPTION 'Cannot revert a VERIFIED ledger claim';
  END IF;
  IF v_claim.state NOT IN ('SEND_AUTHORIZED', 'UNCERTAIN') THEN
    RAISE EXCEPTION 'Invalid state transition from % to UNCERTAIN', v_claim.state;
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'UNCERTAIN',
         detail = LEFT(COALESCE(p_detail, detail, ''), 300),
         updated_at = NOW()
   WHERE id = v_claim.id;

  UPDATE public.counter_ledger_setup_progress
     SET status = 'UNCERTAIN',
         detail = LEFT(COALESCE(p_detail, ''), 300),
         updated_by = auth.uid(),
         updated_at = NOW()
   WHERE customer_id = v_claim.customer_id
     AND status <> 'VERIFIED';

  RETURN 'UNCERTAIN';
END;
$$;

CREATE OR REPLACE FUNCTION public.fail_counter_ledger_unsent(
  p_claim_id    uuid,
  p_claim_token uuid,
  p_detail      text DEFAULT NULL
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
  SELECT * INTO v_claim FROM public.counter_ledger_claims WHERE id = p_claim_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;
  IF v_claim.actor_id IS DISTINCT FROM auth.uid()
     OR v_claim.state IS DISTINCT FROM 'CLAIMED'
     OR p_claim_token IS NULL
     OR v_claim.claim_token IS DISTINCT FROM p_claim_token THEN
    RAISE EXCEPTION 'Only the owning unsent CLAIMED operation can be released as FAILED';
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'FAILED',
         claim_token = NULL,
         detail = LEFT(COALESCE(p_detail, ''), 300),
         updated_at = NOW()
   WHERE id = v_claim.id;

  UPDATE public.counter_ledger_setup_progress
     SET status = 'FAILED',
         detail = LEFT(COALESCE(p_detail, ''), 300),
         updated_by = auth.uid(),
         updated_at = NOW()
   WHERE customer_id = v_claim.customer_id
     AND status <> 'VERIFIED';

  RETURN 'FAILED';
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_counter_ledger_from_readback(
  p_claim_id                uuid,
  p_expected_config_version bigint,
  p_expected_company_name   text,
  p_ledger_name             text,
  p_guid                    text,
  p_is_billwise             boolean,
  p_company_guid            text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_claim public.counter_ledger_claims%ROWTYPE;
  v_cfg   public.tally_config%ROWTYPE;
  v_guid  text := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_name  text := NULLIF(TRIM(COALESCE(p_ledger_name, '')), '');
  v_cguid text := NULLIF(TRIM(COALESCE(p_company_guid, '')), '');
BEGIN
  PERFORM require_accounts();
  SELECT * INTO STRICT v_cfg FROM public.tally_config LIMIT 1 FOR SHARE;
  IF v_cfg.is_enabled IS NOT TRUE
     OR v_cfg.issuer_mode IS DISTINCT FROM 'TALLY'
     OR v_cfg.config_version IS DISTINCT FROM p_expected_config_version
     OR LOWER(TRIM(COALESCE(v_cfg.company_name, ''))) <> LOWER(TRIM(COALESCE(p_expected_company_name, ''))) THEN
    RAISE EXCEPTION 'Tally configuration changed or wrong company selected';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('tally_cust_lock'));

  SELECT * INTO v_claim FROM public.counter_ledger_claims WHERE id = p_claim_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ledger claim not found';
  END IF;
  IF LOWER(TRIM(v_claim.company_name)) <> LOWER(TRIM(v_cfg.company_name)) THEN
    RAISE EXCEPTION 'Wrong Tally company for claim %', p_claim_id;
  END IF;
  IF v_claim.state = 'VERIFIED' THEN
    IF LOWER(TRIM(COALESCE(v_claim.verified_guid, ''))) = LOWER(COALESCE(v_guid, '')) THEN
      RETURN jsonb_build_object('state', 'VERIFIED', 'idempotent', TRUE, 'guid', v_claim.verified_guid);
    END IF;
    RAISE EXCEPTION 'Ledger claim already verified with a different GUID';
  END IF;
  IF v_claim.state NOT IN ('SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW') THEN
    RAISE EXCEPTION 'Cannot verify claim in state %', v_claim.state;
  END IF;

  -- Require verified bill-wise readback + exact ledger name + GUID + company GUID agreement (if configured).
  IF p_is_billwise IS NOT TRUE
     OR v_guid IS NULL
     OR v_name IS NULL
     OR LOWER(v_name) <> LOWER(TRIM(v_claim.ledger_name))
     OR (NULLIF(TRIM(COALESCE(v_cfg.company_guid, '')), '') IS NOT NULL
         AND (v_cguid IS NULL OR LOWER(v_cguid) <> LOWER(TRIM(v_cfg.company_guid)))) THEN
    UPDATE public.counter_ledger_claims
       SET state = 'REVIEW',
           detail = 'Readback did not confirm bill-wise matching ledger and company identity',
           updated_at = NOW()
     WHERE id = v_claim.id;
    RETURN jsonb_build_object('state', 'REVIEW', 'linked', FALSE);
  END IF;

  -- Atomically enforce exclusive ownership via map_customer_tally_ledger.
  IF EXISTS (
    SELECT 1 FROM public.customers other
    WHERE other.id <> v_claim.customer_id
      AND (LOWER(TRIM(COALESCE(other.tally_guid, ''))) = LOWER(v_guid)
           OR LOWER(TRIM(COALESCE(other.tally_ledger_name, ''))) = LOWER(v_name))
  ) THEN
    UPDATE public.counter_ledger_claims
       SET state = 'REVIEW',
           detail = 'Readback ledger identity is already owned by another customer',
           updated_at = NOW()
     WHERE id = v_claim.id;
    RETURN jsonb_build_object('state', 'REVIEW', 'linked', FALSE, 'conflict', TRUE);
  END IF;

  UPDATE public.customers
     SET tally_ledger_name = v_name,
         tally_guid = v_guid,
         tally_synced_at = NOW(),
         updated_at = NOW()
   WHERE id = v_claim.customer_id
     AND lifecycle_state = 'ACTIVE'
     AND is_active IS TRUE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer is inactive or missing during verification';
  END IF;

  UPDATE public.counter_ledger_claims
     SET state = 'VERIFIED',
         verified_guid = v_guid,
         claim_token = NULL,
         detail = 'Verified from Tally readback',
         updated_at = NOW()
   WHERE id = v_claim.id;

  INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by, updated_at)
  VALUES (v_claim.customer_id, v_cfg.company_name, v_name, 'VERIFIED', 'Verified claim ' || v_claim.id::text, auth.uid(), NOW())
  ON CONFLICT (customer_id) DO UPDATE
    SET company_name = EXCLUDED.company_name,
        ledger_name = EXCLUDED.ledger_name,
        status = 'VERIFIED',
        detail = EXCLUDED.detail,
        updated_by = EXCLUDED.updated_by,
        updated_at = NOW();

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    auth.uid(),
    'COUNTER_LEDGER_VERIFIED',
    'customer',
    v_claim.customer_id::text,
    jsonb_build_object('claim_id', v_claim.id, 'ledger_name', v_name, 'guid', v_guid, 'company', v_cfg.company_name)
  );

  RETURN jsonb_build_object('state', 'VERIFIED', 'linked', TRUE, 'guid', v_guid, 'ledger_name', v_name);
END;
$$;

-- Add shared lock to create_counter_customer for Fix 1 consistency.
CREATE OR REPLACE FUNCTION public.create_counter_customer(
  p_operation_id            text,
  p_name                    text,
  p_gst_registration_type   text,
  p_gstin                   text DEFAULT NULL,
  p_state_code              text DEFAULT NULL,
  p_phone                   text DEFAULT NULL,
  p_email                   text DEFAULT NULL,
  p_address                 text DEFAULT NULL,
  p_tally_ledger_name       text DEFAULT NULL,
  p_tally_guid              text DEFAULT NULL,
  p_expected_config_version bigint DEFAULT NULL,
  p_expected_company_name   text DEFAULT NULL,
  p_confirm_duplicate_ack   boolean DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_op            text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_name          text := NULLIF(TRIM(COALESCE(p_name, '')), '');
  v_norm_name     text;
  v_reg           text := UPPER(TRIM(COALESCE(p_gst_registration_type, '')));
  v_gstin         text := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_state_code    text := NULLIF(TRIM(COALESCE(p_state_code, '')), '');
  v_phone         text := NULLIF(TRIM(COALESCE(p_phone, '')), '');
  v_phone_digits  text;
  v_email         text := NULLIF(TRIM(COALESCE(p_email, '')), '');
  v_address       text := NULLIF(TRIM(COALESCE(p_address, '')), '');
  v_ledger        text := NULLIF(TRIM(COALESCE(p_tally_ledger_name, '')), '');
  v_guid          text := NULLIF(TRIM(COALESCE(p_tally_guid, '')), '');
  v_comp          text := NULLIF(TRIM(COALESCE(p_expected_company_name, '')), '');
  v_valid_states  text[] := ARRAY[
    '01','02','03','04','05','06','07','08','09','10',
    '11','12','13','14','15','16','17','18','19','20',
    '21','22','23','24','26','27','29','30','31','32',
    '33','34','35','36','37','38','97'
  ];
  v_gstin_prefix  text;
  v_fingerprint   text;
  v_existing_op   public.counter_customer_ops%ROWTYPE;
  v_cfg           public.tally_config%ROWTYPE;
  v_dup_count     int := 0;
  v_new_id        uuid;
  v_cust          public.customers%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  IF v_op IS NULL THEN RAISE EXCEPTION 'Operation ID is required'; END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Business or customer name is required'; END IF;
  IF v_reg NOT IN ('REGISTERED', 'UNREGISTERED') THEN
    RAISE EXCEPTION 'GST registration type must be REGISTERED or UNREGISTERED';
  END IF;

  IF v_reg = 'REGISTERED' THEN
    IF v_gstin IS NULL THEN RAISE EXCEPTION 'GSTIN is required for GST-registered buyers'; END IF;
    IF v_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' THEN
      RAISE EXCEPTION 'Enter a valid 15-character GSTIN';
    END IF;
    v_gstin_prefix := SUBSTRING(v_gstin, 1, 2);
    IF NOT (v_gstin_prefix = ANY(v_valid_states)) THEN
      RAISE EXCEPTION 'GSTIN starts with an invalid Indian state code (%)', v_gstin_prefix;
    END IF;
    IF v_state_code IS NOT NULL AND v_state_code <> v_gstin_prefix THEN
      RAISE EXCEPTION 'State code (%) conflicts with GSTIN prefix (%)', v_state_code, v_gstin_prefix;
    END IF;
    v_state_code := v_gstin_prefix;
  ELSE
    IF v_gstin IS NOT NULL THEN RAISE EXCEPTION 'GSTIN must be blank for unregistered buyers'; END IF;
    IF v_state_code IS NULL OR NOT (v_state_code = ANY(v_valid_states)) THEN
      RAISE EXCEPTION 'Select a valid place-of-supply state code';
    END IF;
  END IF;

  IF (v_ledger IS NOT NULL OR v_guid IS NOT NULL) THEN
    IF v_ledger IS NULL OR v_guid IS NULL THEN
      RAISE EXCEPTION 'Both Tally ledger name and GUID are required when linking an existing ledger';
    END IF;
    IF p_expected_config_version IS NULL OR v_comp IS NULL THEN
      RAISE EXCEPTION 'Verified Tally company and config version are required for ledger linking';
    END IF;
  END IF;

  v_norm_name := LOWER(REGEXP_REPLACE(v_name, '[[:space:]]+', ' ', 'g'));
  v_phone_digits := REGEXP_REPLACE(COALESCE(v_phone, ''), '[^0-9]', '', 'g');

  v_fingerprint := encode(sha256(convert_to(
    jsonb_build_object(
      'name', v_name, 'reg', v_reg, 'gstin', v_gstin, 'state', v_state_code,
      'phone', v_phone, 'email', v_email, 'address', v_address,
      'ledger', v_ledger, 'guid', v_guid, 'company', v_comp
    )::text,
    'UTF8'
  )), 'hex');

  PERFORM pg_advisory_xact_lock(hashtext('tally_cust_lock'));

  SELECT * INTO v_existing_op
  FROM public.counter_customer_ops
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing_op.fingerprint IS DISTINCT FROM v_fingerprint THEN
      RAISE EXCEPTION 'Operation ID already used with different customer details';
    END IF;
    SELECT * INTO STRICT v_cust FROM public.customers WHERE id = v_existing_op.customer_id;
    RETURN jsonb_build_object(
      'id', v_cust.id, 'name', v_cust.name, 'phone', v_cust.phone, 'email', v_cust.email,
      'address', v_cust.address, 'gstin', v_cust.gstin, 'state_code', v_cust.state_code,
      'gst_registration_type', v_cust.gst_registration_type,
      'tally_ledger_name', v_cust.tally_ledger_name, 'tally_guid', v_cust.tally_guid,
      'credit_limit', v_cust.credit_limit, 'is_unlimited_credit', v_cust.is_unlimited_credit,
      'is_active', v_cust.is_active, 'lifecycle_state', v_cust.lifecycle_state, 'replayed', TRUE
    );
  END IF;

  IF v_gstin IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.customers WHERE UPPER(TRIM(COALESCE(gstin, ''))) = v_gstin
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_GSTIN: A customer with GSTIN % already exists. Select that existing customer instead.', v_gstin;
  END IF;

  IF v_ledger IS NOT NULL THEN
    SELECT * INTO STRICT v_cfg FROM public.tally_config LIMIT 1 FOR SHARE;
    IF v_cfg.is_enabled IS NOT TRUE
       OR v_cfg.issuer_mode IS DISTINCT FROM 'TALLY'
       OR v_cfg.config_version IS DISTINCT FROM p_expected_config_version
       OR NULLIF(TRIM(v_cfg.company_name), '') IS NULL
       OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
      RAISE EXCEPTION 'Tally configuration changed or wrong company selected';
    END IF;
    IF EXISTS (SELECT 1 FROM public.customers WHERE LOWER(TRIM(COALESCE(tally_guid, ''))) = LOWER(v_guid)) THEN
      RAISE EXCEPTION 'DUPLICATE_TALLY_GUID: This Tally ledger is already linked to an app customer. Select that customer instead.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.customers WHERE LOWER(TRIM(COALESCE(tally_ledger_name, ''))) = LOWER(v_ledger)) THEN
      RAISE EXCEPTION 'DUPLICATE_TALLY_LEDGER: Tally ledger "%" is already linked to an app customer.', v_ledger;
    END IF;
  END IF;

  IF NOT COALESCE(p_confirm_duplicate_ack, FALSE) THEN
    SELECT COUNT(*)::int INTO v_dup_count
    FROM public.customers c
    WHERE (LENGTH(v_phone_digits) >= 7 AND REGEXP_REPLACE(COALESCE(c.phone, ''), '[^0-9]', '', 'g') = v_phone_digits)
       OR LOWER(REGEXP_REPLACE(TRIM(COALESCE(c.name, '')), '[[:space:]]+', ' ', 'g')) = v_norm_name;
    IF v_dup_count > 0 THEN
      RAISE EXCEPTION 'DUPLICATE_REVIEW: % possible matching customer(s) found by name or phone. Review and confirm before creating.', v_dup_count;
    END IF;
  END IF;

  INSERT INTO public.customers (
    name, phone, email, address, gstin, state_code, gst_registration_type,
    tally_ledger_name, tally_guid,
    credit_limit, is_unlimited_credit,
    is_active, lifecycle_state, created_by_employee_id, client_operation_id
  )
  VALUES (
    v_name, v_phone, v_email, v_address, v_gstin, v_state_code, v_reg,
    v_ledger, v_guid,
    0.00, FALSE,
    TRUE, 'ACTIVE', v_uid, 'counter:' || v_op
  )
  RETURNING id INTO v_new_id;

  INSERT INTO public.counter_customer_ops (actor, operation_id, fingerprint, customer_id)
  VALUES (v_uid, v_op, v_fingerprint, v_new_id);

  IF v_ledger IS NOT NULL THEN
    INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by)
    VALUES (v_new_id, v_cfg.company_name, v_ledger, 'VERIFIED', 'Linked from verified Tally company', v_uid)
    ON CONFLICT (customer_id) DO UPDATE
      SET company_name = EXCLUDED.company_name, ledger_name = EXCLUDED.ledger_name,
          status = 'VERIFIED', detail = EXCLUDED.detail, updated_by = EXCLUDED.updated_by, updated_at = NOW();
  END IF;

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid, 'COUNTER_CUSTOMER_CREATED', 'customer', v_new_id::text,
    jsonb_build_object('name', v_name, 'gst_registration_type', v_reg, 'state_code', v_state_code,
      'has_gstin', v_gstin IS NOT NULL, 'tally_linked', v_ledger IS NOT NULL, 'operation_id', v_op)
  );

  SELECT * INTO STRICT v_cust FROM public.customers WHERE id = v_new_id;
  RETURN jsonb_build_object(
    'id', v_cust.id, 'name', v_cust.name, 'phone', v_cust.phone, 'email', v_cust.email,
    'address', v_cust.address, 'gstin', v_cust.gstin, 'state_code', v_cust.state_code,
    'gst_registration_type', v_cust.gst_registration_type,
    'tally_ledger_name', v_cust.tally_ledger_name, 'tally_guid', v_cust.tally_guid,
    'credit_limit', v_cust.credit_limit, 'is_unlimited_credit', v_cust.is_unlimited_credit,
    'is_active', v_cust.is_active, 'lifecycle_state', v_cust.lifecycle_state, 'replayed', FALSE
  );
END;
$$;

-- ── Fix 4: Mandatory Fresh Checkout Approval for Counter Orders ──

CREATE OR REPLACE FUNCTION public.submit_counter_order(
  p_customer_id              uuid,
  p_items                    jsonb,
  p_local_draft_id           text,
  p_notes                    text DEFAULT NULL,
  p_client_created_at        timestamptz DEFAULT NULL,
  p_expected_payable_paise   bigint DEFAULT NULL,
  p_expected_taxable_paise   bigint DEFAULT NULL,
  p_expected_total_tax_paise bigint DEFAULT NULL,
  p_expected_round_off_paise bigint DEFAULT NULL,
  p_expected_tax_regime      text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean_draft     text := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_existing_origin text;
  v_approval        public.checkout_approvals%ROWTYPE;
  v_current_quote   jsonb;
  v_result          jsonb;
  v_order_id        uuid;
  v_warning         text;
BEGIN
  PERFORM require_accounts();

  IF v_clean_draft IS NULL THEN
    RAISE EXCEPTION 'Counter draft ID is required';
  END IF;

  -- Serialize competing submissions for this draft ID before checking approval.
  PERFORM pg_advisory_xact_lock(hashtext(v_clean_draft));
  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR SHARE;

  SELECT order_origin INTO v_existing_origin
  FROM public.orders
  WHERE local_draft_id = v_clean_draft
  LIMIT 1;

  IF FOUND THEN
    IF v_existing_origin IS DISTINCT FROM 'COUNTER' THEN
      RAISE EXCEPTION 'Conflicting draft %: belongs to standard order workflow', v_clean_draft;
    END IF;
    -- Replay path: submit_order_with_quote validates exact actor, buyer, items, notes, and hash.
  ELSE
    -- NEW counter order MUST have a fresh checkout_approvals record bound to actor, draft, dealer, and quote fingerprint.
    SELECT * INTO v_approval
    FROM public.checkout_approvals
    WHERE actor = auth.uid() AND draft = v_clean_draft
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'CHECKOUT_APPROVAL_REQUIRED: Review and confirm the live quote before submitting this counter order.';
    END IF;
    IF v_approval.dealer IS DISTINCT FROM p_customer_id THEN
      RAISE EXCEPTION 'CHECKOUT_APPROVAL_MISMATCH: Approval was issued for a different buyer.';
    END IF;

    v_current_quote := public.preview_order_quote(p_customer_id, p_items);
    IF v_approval.fingerprint IS DISTINCT FROM (v_current_quote ->> 'quote_version') THEN
      RAISE EXCEPTION 'QUOTE_CHANGED: Order contents, prices, or tax changed since approval.';
    END IF;
  END IF;

  v_result := public.submit_order_with_quote(
    p_customer_id,
    p_items,
    v_clean_draft,
    p_notes,
    p_client_created_at,
    p_expected_payable_paise,
    p_expected_taxable_paise,
    p_expected_total_tax_paise,
    p_expected_round_off_paise,
    p_expected_tax_regime
  );

  v_order_id := (v_result ->> 'order_id')::uuid;

  IF COALESCE((v_result ->> 'deduplicated')::boolean, FALSE) IS NOT TRUE THEN
    PERFORM set_config('app.trusted_order_write', '1', TRUE);
    UPDATE public.orders
       SET order_origin = 'COUNTER'
     WHERE id = v_order_id
       AND order_origin = 'STANDARD';
    PERFORM set_config('app.trusted_order_write', '0', TRUE);

    INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, new_value)
    VALUES (
      auth.uid(),
      'COUNTER_ORDER_CREATED',
      'order',
      v_order_id::text,
      jsonb_build_object(
        'customer_id', p_customer_id,
        'local_draft_id', v_clean_draft,
        'payable_paise', v_result -> 'payable_paise'
      )
    );
  END IF;

  SELECT CASE
    WHEN BOOL_OR(stock_notice = 'SHORT') THEN 'SHORT'
    WHEN BOOL_OR(stock_notice IS NOT NULL) THEN 'UNKNOWN'
  END
  INTO v_warning
  FROM public.order_line_items
  WHERE order_id = v_order_id;

  RETURN v_result || jsonb_build_object(
    'stock_notice', v_warning,
    'order_origin', 'COUNTER'
  );
END;
$$;

-- Safe cleanup of an actor's unsubmitted approval when switching buyers (Fix 6).
CREATE OR REPLACE FUNCTION public.cancel_counter_draft_approval(p_draft_id text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean text := NULLIF(TRIM(COALESCE(p_draft_id, '')), '');
  v_cnt   int := 0;
BEGIN
  PERFORM require_accounts();
  IF v_clean IS NULL THEN RETURN FALSE; END IF;

  PERFORM pg_advisory_xact_lock(hashtext(v_clean));
  IF EXISTS (SELECT 1 FROM public.orders WHERE local_draft_id = v_clean) THEN
    RAISE EXCEPTION 'Draft % already has a submitted order; cannot cancel approval.', v_clean;
  END IF;

  DELETE FROM public.checkout_approvals
   WHERE actor = auth.uid() AND draft = v_clean;
  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  RETURN v_cnt > 0;
END;
$$;

-- ── Fix 7: Truthful Server-Backed Stock Availability RPC ──────

CREATE OR REPLACE FUNCTION public.get_counter_stock_availability(p_variant_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_vid      uuid;
  v_v        public.variants%ROWTYPE;
  v_obs      public.tally_stock_observations%ROWTYPE;
  v_committed numeric;
  v_uncertain boolean;
  v_status   text;
  v_avail    numeric;
  v_out      jsonb := '[]'::jsonb;
BEGIN
  PERFORM require_accounts();
  IF p_variant_ids IS NULL OR cardinality(p_variant_ids) = 0 THEN
    RETURN '[]'::jsonb;
  END IF;

  FOR v_vid IN SELECT DISTINCT unnest(p_variant_ids) LOOP
    SELECT * INTO v_v FROM public.variants WHERE id = v_vid;
    IF NOT FOUND THEN CONTINUE; END IF;

    v_committed := 0;
    v_uncertain := FALSE;
    v_avail := NULL;

    IF NULLIF(TRIM(COALESCE(v_v.tally_stock_item_name, '')), '') IS NULL
       OR NULLIF(TRIM(COALESCE(v_v.tally_guid, '')), '') IS NULL THEN
      v_status := 'UNMAPPED';
      v_obs := NULL;
    ELSE
      v_obs := public.recent_stock(v_vid);
      IF v_obs.id IS NULL THEN
        -- Check whether any observation exists at all to distinguish STALE vs MISSING.
        IF EXISTS (SELECT 1 FROM public.tally_stock_observations WHERE variant_id = v_vid) THEN
          v_status := 'STALE';
        ELSE
          v_status := 'MISSING';
        END IF;
      ELSE
        SELECT COALESCE(SUM(l.qty), 0),
               COALESCE(BOOL_OR(o.tally_sync_status IN ('POSTED', 'UNCERTAIN')
                 OR o.dispatched_at IS NOT NULL
                 OR LOWER(TRIM(COALESCE(l.unit_snapshot, v_obs.target_unit))) <> LOWER(TRIM(v_obs.target_unit))), FALSE)
          INTO v_committed, v_uncertain
          FROM public.order_line_items l
          JOIN public.orders o ON o.id = l.order_id
          LEFT JOIN public.stock_matches m ON m.line_id = l.id
         WHERE l.variant_id = v_vid
           AND o.status IN ('SUBMITTED', 'CHIT_GENERATED', 'DISCOUNTED', 'INVOICED', 'SENT_TO_CUSTOMER')
           AND m.line_id IS NULL;

        v_avail := v_obs.converted_qty - v_committed;
        IF v_obs.converted_qty < 0 THEN
          v_status := 'NEGATIVE';
        ELSIF v_obs.converted_qty = 0 THEN
          v_status := 'ZERO';
        ELSIF v_uncertain THEN
          v_status := 'UNRECONCILED';
        ELSE
          v_status := 'VERIFIED';
        END IF;
      END IF;
    END IF;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'variant_id', v_v.id,
      'tally_stock_item_name', NULLIF(TRIM(COALESCE(v_v.tally_stock_item_name, '')), ''),
      'tally_guid', NULLIF(TRIM(COALESCE(v_v.tally_guid, '')), ''),
      'tally_unit', v_v.tally_unit,
      'status', v_status,
      'observed_qty', v_obs.converted_qty,
      'committed_qty', v_committed,
      'available_qty', v_avail,
      'uncertain_committed', v_uncertain,
      'source_observed_at', v_obs.source_observed_at
    ));
  END LOOP;

  RETURN v_out;
END;
$$;

-- ── Fix 9: Immutable Server-Stored Bulk Copy Preview Token ────

CREATE TABLE IF NOT EXISTS public.catalog_copy_previews (
  token        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor        uuid NOT NULL REFERENCES auth.users(id),
  revision     bigint NOT NULL,
  fingerprint  text NOT NULL,
  request_json jsonb NOT NULL,
  summary_json jsonb NOT NULL,
  expires_at   timestamptz NOT NULL DEFAULT (clock_timestamp() + interval '30 minutes'),
  committed_at timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.catalog_copy_previews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.catalog_copy_previews FROM PUBLIC, anon, authenticated;

-- Upgrade preview_copy_variants to persist an immutable server-issued preview token.
CREATE OR REPLACE FUNCTION public.preview_copy_variants(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_src_series_id uuid;
  v_tgt_brand_id  uuid;
  v_tgt_series_id uuid;
  v_src_series    public.series%ROWTYPE;
  v_tgt_brand     public.brands%ROWTYPE;
  v_tgt_series    public.series%ROWTYPE;
  v_rev           bigint;
  v_rows_in       jsonb;
  v_seen_src      uuid[] := ARRAY[]::uuid[];
  v_batch_skus    text[] := ARRAY[]::text[];
  v_r             jsonb;
  v_src_vid       uuid;
  v_src_var       public.variants%ROWTYPE;
  v_src_specs     jsonb;
  v_skip          boolean;
  v_sku           text;
  v_sku_key       text;
  v_mrp_txt       text;
  v_mrp           numeric;
  v_copy_img      boolean;
  v_errors        text[];
  v_dup_warning   text;
  v_action        text;
  v_out           jsonb := '[]'::jsonb;
  v_create_cnt    int := 0;
  v_skip_cnt      int := 0;
  v_conflict_cnt  int := 0;
  v_dup_warn_cnt  int := 0;
  v_norm_name     text;
  v_fp            text;
  v_token         uuid;
  v_expires       timestamptz;
  v_summary       jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF jsonb_typeof(p_request) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'Invalid copy request';
  END IF;

  v_src_series_id := (p_request ->> 'source_series_id')::uuid;
  v_tgt_brand_id  := (p_request ->> 'target_brand_id')::uuid;
  v_tgt_series_id := (p_request ->> 'target_series_id')::uuid;

  IF v_src_series_id IS NULL OR v_tgt_brand_id IS NULL OR v_tgt_series_id IS NULL THEN
    RAISE EXCEPTION 'Source series, destination brand, and destination series are required';
  END IF;
  IF v_src_series_id = v_tgt_series_id THEN
    RAISE EXCEPTION 'Destination series must be different from source series';
  END IF;

  SELECT * INTO v_src_series FROM public.series WHERE id = v_src_series_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Source series not found'; END IF;

  SELECT * INTO v_tgt_brand FROM public.brands WHERE id = v_tgt_brand_id;
  IF NOT FOUND OR v_tgt_brand.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Destination brand is missing or archived';
  END IF;

  SELECT * INTO v_tgt_series FROM public.series WHERE id = v_tgt_series_id;
  IF NOT FOUND OR v_tgt_series.archived_at IS NOT NULL OR v_tgt_series.brand_id <> v_tgt_brand_id THEN
    RAISE EXCEPTION 'Destination series is invalid, archived, or belongs to a different brand';
  END IF;

  v_rows_in := p_request -> 'rows';
  IF jsonb_typeof(v_rows_in) IS DISTINCT FROM 'array' OR jsonb_array_length(v_rows_in) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Select between 1 and 500 products to copy';
  END IF;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR SHARE;

  FOR v_r IN SELECT * FROM jsonb_array_elements(v_rows_in) LOOP
    v_skip := COALESCE((v_r ->> 'skip')::boolean, FALSE);
    v_src_vid := (v_r ->> 'source_variant_id')::uuid;
    IF v_src_vid = ANY(v_seen_src) THEN
      RAISE EXCEPTION 'Duplicate source variant % in request', v_src_vid;
    END IF;
    v_seen_src := array_append(v_seen_src, v_src_vid);
    IF NOT v_skip THEN
      v_sku_key := LOWER(TRIM(COALESCE(v_r ->> 'target_sku', '')));
      IF v_sku_key <> '' THEN v_batch_skus := array_append(v_batch_skus, v_sku_key); END IF;
    END IF;
  END LOOP;

  FOR v_r IN SELECT * FROM jsonb_array_elements(v_rows_in) LOOP
    v_src_vid := (v_r ->> 'source_variant_id')::uuid;
    v_skip := COALESCE((v_r ->> 'skip')::boolean, FALSE);
    v_sku := TRIM(COALESCE(v_r ->> 'target_sku', ''));
    v_sku_key := LOWER(v_sku);
    v_mrp_txt := TRIM(COALESCE(v_r ->> 'target_mrp', ''));
    v_copy_img := COALESCE((v_r ->> 'copy_image')::boolean, FALSE);
    v_errors := ARRAY[]::text[];
    v_dup_warning := NULL;

    SELECT * INTO v_src_var
    FROM public.variants
    WHERE id = v_src_vid AND series_id = v_src_series_id AND archived_at IS NULL;

    IF NOT FOUND THEN
      v_conflict_cnt := v_conflict_cnt + 1;
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'source_variant_id', v_src_vid, 'action', 'CONFLICT',
        'errors', jsonb_build_array('Source variant not found or archived in selected series'),
        'duplicate_warning', NULL
      ));
      CONTINUE;
    END IF;

    SELECT COALESCE(jsonb_agg(
      jsonb_build_object('key', a.key, 'value', a.value, 'sort_order', a.sort_order)
      ORDER BY a.sort_order, a.id
    ), '[]'::jsonb)
    INTO v_src_specs FROM public.variant_spec_attributes a WHERE a.variant_id = v_src_var.id;

    IF v_skip THEN
      v_skip_cnt := v_skip_cnt + 1;
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'source_variant_id', v_src_var.id, 'source_version', v_src_var.catalog_version,
        'source_sku', v_src_var.sku, 'source_name', v_src_var.name, 'source_mrp', v_src_var.mrp,
        'target_sku', NULLIF(v_sku, ''), 'target_mrp', v_mrp_txt,
        'unit', v_src_var.tally_unit, 'std_pkg_qty', v_src_var.std_pkg_qty, 'box_pkg_qty', v_src_var.box_pkg_qty,
        'hsn_code', v_src_var.hsn_code, 'gst_rate_pct', v_src_var.gst_rate_pct,
        'specs', v_src_specs, 'copy_image', v_copy_img, 'image_url', v_src_var.image_url,
        'action', 'SKIP', 'errors', '[]'::jsonb, 'duplicate_warning', NULL
      ));
      CONTINUE;
    END IF;

    IF (v_r ->> 'source_version') IS NOT NULL
       AND (v_r ->> 'source_version')::bigint IS DISTINCT FROM v_src_var.catalog_version THEN
      v_errors := array_append(v_errors, 'Source product changed since loaded; refresh preview');
    END IF;

    IF v_sku = '' THEN
      v_errors := array_append(v_errors, 'Destination SKU is required');
    ELSE
      IF (SELECT COUNT(*) FROM unnest(v_batch_skus) s WHERE s = v_sku_key) > 1 THEN
        v_errors := array_append(v_errors, 'Duplicate SKU inside this copy batch');
      END IF;
      IF EXISTS (SELECT 1 FROM public.variants WHERE LOWER(TRIM(COALESCE(sku, ''))) = v_sku_key) THEN
        v_errors := array_append(v_errors, 'SKU already exists in catalog');
      END IF;
    END IF;

    IF v_mrp_txt !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' THEN
      v_errors := array_append(v_errors, 'Target MRP must be a positive amount with up to 2 decimals');
    ELSE
      v_mrp := v_mrp_txt::numeric;
      IF v_mrp <= 0 THEN
        v_errors := array_append(v_errors, 'Target MRP must be greater than zero (no automatic free items)');
      END IF;
    END IF;

    IF NULLIF(TRIM(COALESCE(v_src_var.tally_unit, '')), '') IS NULL THEN
      v_errors := array_append(v_errors, 'Source unit is missing');
    END IF;
    IF COALESCE(v_src_var.std_pkg_qty, 0) <= 0 OR COALESCE(v_src_var.box_pkg_qty, 0) <= 0 THEN
      v_errors := array_append(v_errors, 'Source package quantities must be positive');
    END IF;
    IF v_src_var.gst_rate_pct IS NULL OR v_src_var.gst_rate_pct < 0 OR v_src_var.gst_rate_pct > 28 THEN
      v_errors := array_append(v_errors, 'Source GST rate must be between 0 and 28%');
    END IF;

    v_norm_name := LOWER(REGEXP_REPLACE(TRIM(v_src_var.name), '[[:space:]]+', ' ', 'g'));
    IF EXISTS (
      SELECT 1 FROM public.variants dv
      WHERE dv.series_id = v_tgt_series_id
        AND dv.archived_at IS NULL
        AND LOWER(REGEXP_REPLACE(TRIM(dv.name), '[[:space:]]+', ' ', 'g')) = v_norm_name
        AND LOWER(TRIM(COALESCE(dv.tally_unit, ''))) = LOWER(TRIM(COALESCE(v_src_var.tally_unit, '')))
    ) THEN
      v_dup_warning := 'A product with the same name and unit already exists in the destination series';
      v_dup_warn_cnt := v_dup_warn_cnt + 1;
    END IF;

    IF cardinality(v_errors) > 0 THEN
      v_action := 'CONFLICT';
      v_conflict_cnt := v_conflict_cnt + 1;
    ELSE
      v_action := 'COPY';
      v_create_cnt := v_create_cnt + 1;
    END IF;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'source_variant_id', v_src_var.id, 'source_version', v_src_var.catalog_version,
      'source_sku', v_src_var.sku, 'source_name', v_src_var.name, 'source_mrp', v_src_var.mrp,
      'target_sku', NULLIF(v_sku, ''), 'target_mrp', v_mrp_txt,
      'unit', v_src_var.tally_unit, 'std_pkg_qty', v_src_var.std_pkg_qty, 'box_pkg_qty', v_src_var.box_pkg_qty,
      'hsn_code', v_src_var.hsn_code, 'gst_rate_pct', v_src_var.gst_rate_pct,
      'specs', v_src_specs, 'copy_image', v_copy_img, 'image_url', v_src_var.image_url,
      'action', v_action, 'errors', to_jsonb(v_errors), 'duplicate_warning', v_dup_warning
    ));
  END LOOP;

  v_fp := public._copy_request_fingerprint(p_request);
  v_summary := jsonb_build_object(
    'revision', v_rev,
    'source_series_id', v_src_series_id,
    'target_brand_id', v_tgt_brand_id,
    'target_series_id', v_tgt_series_id,
    'create_count', v_create_cnt,
    'skip_count', v_skip_cnt,
    'conflict_count', v_conflict_cnt,
    'duplicate_warning_count', v_dup_warn_cnt,
    'fingerprint', v_fp,
    'rows', v_out
  );

  INSERT INTO public.catalog_copy_previews (actor, revision, fingerprint, request_json, summary_json)
  VALUES (auth.uid(), v_rev, v_fp, p_request, v_summary)
  RETURNING token, expires_at INTO v_token, v_expires;

  RETURN v_summary || jsonb_build_object('preview_token', v_token, 'expires_at', v_expires);
END;
$$;

-- New immutable-preview commit RPC.
CREATE OR REPLACE FUNCTION public.commit_copy_variants_from_preview(
  p_operation_id   text,
  p_preview_token  uuid,
  p_ack_duplicates boolean DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_op            text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_prev          public.catalog_copy_previews%ROWTYPE;
  v_existing_op   public.catalog_copy_operations%ROWTYPE;
  v_req           jsonb;
  v_rev           bigint;
  v_src_series_id uuid;
  v_tgt_brand_id  uuid;
  v_tgt_series_id uuid;
  v_tgt_brand     public.brands%ROWTYPE;
  v_tgt_series    public.series%ROWTYPE;
  v_seen_src      uuid[] := ARRAY[]::uuid[];
  v_seen_skus     text[] := ARRAY[]::text[];
  v_r             jsonb;
  v_src_vid       uuid;
  v_src_ver       bigint;
  v_src_var       public.variants%ROWTYPE;
  v_skip          boolean;
  v_sku           text;
  v_sku_key       text;
  v_mrp_txt       text;
  v_mrp           numeric;
  v_copy_img      boolean;
  v_new_vid       uuid;
  v_created       jsonb := '[]'::jsonb;
  v_skipped_cnt   int := 0;
  v_result        jsonb;
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF v_op IS NULL OR p_preview_token IS NULL THEN
    RAISE EXCEPTION 'Operation ID and preview token are required';
  END IF;

  -- Check true replay FIRST before inspecting preview expiry or catalog revision.
  PERFORM pg_advisory_xact_lock(hashtext('catalog_copy_op:' || v_uid::text || ':' || v_op));

  SELECT * INTO v_prev FROM public.catalog_copy_previews WHERE token = p_preview_token FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PREVIEW_NOT_FOUND: Preview token does not exist';
  END IF;
  IF v_prev.actor IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Forbidden: preview token belongs to another administrator' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing_op
  FROM public.catalog_copy_operations
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing_op.fingerprint IS DISTINCT FROM v_prev.fingerprint THEN
      RAISE EXCEPTION 'COPY_CONFLICT: operation ID already used with a different preview payload';
    END IF;
    RETURN v_existing_op.result_json || jsonb_build_object('replayed', TRUE);
  END IF;

  IF v_prev.committed_at IS NOT NULL THEN
    RAISE EXCEPTION 'PREVIEW_ALREADY_USED: Generate a fresh preview before copying again';
  END IF;
  IF v_prev.expires_at <= clock_timestamp() THEN
    RAISE EXCEPTION 'PREVIEW_EXPIRED: Preview expired; run Preview again before copying';
  END IF;
  IF COALESCE((v_prev.summary_json ->> 'conflict_count')::int, 0) > 0 THEN
    RAISE EXCEPTION 'PREVIEW_HAS_CONFLICTS: Resolve or skip all conflicts and preview again';
  END IF;
  IF COALESCE((v_prev.summary_json ->> 'duplicate_warning_count')::int, 0) > 0
     AND p_ack_duplicates IS NOT TRUE THEN
    RAISE EXCEPTION 'DUPLICATE_ACK_REQUIRED: Confirm destination duplicate warning(s) before committing';
  END IF;

  v_req := v_prev.request_json;
  v_src_series_id := (v_req ->> 'source_series_id')::uuid;
  v_tgt_brand_id  := (v_req ->> 'target_brand_id')::uuid;
  v_tgt_series_id := (v_req ->> 'target_series_id')::uuid;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF v_rev IS DISTINCT FROM v_prev.revision THEN
    RAISE EXCEPTION 'STALE_PREVIEW: catalog changed since preview. Refresh preview before copying.';
  END IF;

  SELECT * INTO v_tgt_brand FROM public.brands WHERE id = v_tgt_brand_id;
  IF NOT FOUND OR v_tgt_brand.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Destination brand is missing or archived';
  END IF;
  SELECT * INTO v_tgt_series FROM public.series WHERE id = v_tgt_series_id;
  IF NOT FOUND OR v_tgt_series.archived_at IS NOT NULL OR v_tgt_series.brand_id <> v_tgt_brand_id THEN
    RAISE EXCEPTION 'Destination series is invalid, archived, or belongs to a different brand';
  END IF;

  FOR v_r IN SELECT * FROM jsonb_array_elements(v_req -> 'rows') LOOP
    v_src_vid := (v_r ->> 'source_variant_id')::uuid;
    IF v_src_vid = ANY(v_seen_src) THEN
      RAISE EXCEPTION 'Duplicate source variant % in copy batch', v_src_vid;
    END IF;
    v_seen_src := array_append(v_seen_src, v_src_vid);

    v_skip := COALESCE((v_r ->> 'skip')::boolean, FALSE);
    IF v_skip THEN
      v_skipped_cnt := v_skipped_cnt + 1;
      CONTINUE;
    END IF;

    v_src_ver := (v_r ->> 'source_version')::bigint;
    v_sku := NULLIF(TRIM(COALESCE(v_r ->> 'target_sku', '')), '');
    v_sku_key := LOWER(COALESCE(v_sku, ''));
    v_mrp_txt := TRIM(COALESCE(v_r ->> 'target_mrp', ''));
    v_copy_img := COALESCE((v_r ->> 'copy_image')::boolean, FALSE);

    SELECT * INTO v_src_var FROM public.variants
    WHERE id = v_src_vid AND series_id = v_src_series_id AND archived_at IS NULL FOR SHARE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source variant % not found or archived', v_src_vid;
    END IF;
    IF v_src_ver IS NULL OR v_src_var.catalog_version IS DISTINCT FROM v_src_ver THEN
      RAISE EXCEPTION 'STALE_SOURCE: source variant "%" changed since preview', v_src_var.name;
    END IF;
    IF v_sku IS NULL OR v_sku_key = ANY(v_seen_skus)
       OR EXISTS (SELECT 1 FROM public.variants WHERE LOWER(TRIM(COALESCE(sku, ''))) = v_sku_key) THEN
      RAISE EXCEPTION 'SKU "%" is missing, duplicate, or already exists', COALESCE(v_sku, '');
    END IF;
    v_seen_skus := array_append(v_seen_skus, v_sku_key);

    IF v_mrp_txt !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' THEN
      RAISE EXCEPTION 'Invalid target MRP "%" for "%"', v_mrp_txt, v_src_var.name;
    END IF;
    v_mrp := v_mrp_txt::numeric;
    IF v_mrp <= 0 THEN
      RAISE EXCEPTION 'Target MRP must be greater than zero for "%"', v_src_var.name;
    END IF;

    INSERT INTO public.variants (
      series_id, name, sku, mrp,
      std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit,
      image_url, is_active,
      tally_stock_item_name, tally_guid, stock_qty,
      free_reason, free_approved_by
    )
    VALUES (
      v_tgt_series_id, TRIM(v_src_var.name), v_sku, v_mrp,
      v_src_var.std_pkg_qty, v_src_var.box_pkg_qty, v_src_var.hsn_code,
      v_src_var.gst_rate_pct, v_src_var.tally_unit,
      CASE WHEN v_copy_img THEN NULLIF(TRIM(COALESCE(v_src_var.image_url, '')), '') ELSE NULL END,
      TRUE, NULL, NULL, 0, NULL, NULL
    )
    RETURNING id INTO v_new_vid;

    INSERT INTO public.variant_spec_attributes (variant_id, key, value, sort_order)
    SELECT v_new_vid, a.key, a.value, a.sort_order
    FROM public.variant_spec_attributes a
    WHERE a.variant_id = v_src_var.id
    ORDER BY a.sort_order, a.id;

    INSERT INTO public.catalog_audit (actor, entity, entity_id, previous, replacement, preview_id)
    VALUES (
      v_uid, 'variant_copy', v_new_vid,
      jsonb_build_object('operation_id', v_op, 'preview_token', p_preview_token,
        'source_variant_id', v_src_var.id, 'source_series_id', v_src_series_id,
        'source_sku', v_src_var.sku, 'source_mrp', v_src_var.mrp),
      jsonb_build_object('operation_id', v_op, 'preview_token', p_preview_token,
        'target_brand_id', v_tgt_brand_id, 'target_series_id', v_tgt_series_id,
        'target_sku', v_sku, 'target_mrp', v_mrp, 'copy_image', v_copy_img),
      NULL
    );

    v_created := v_created || jsonb_build_array(jsonb_build_object(
      'source_variant_id', v_src_var.id, 'new_variant_id', v_new_vid,
      'name', TRIM(v_src_var.name), 'sku', v_sku, 'mrp', v_mrp
    ));
  END LOOP;

  IF jsonb_array_length(v_created) = 0 THEN
    RAISE EXCEPTION 'No products selected to copy (all skipped)';
  END IF;

  v_result := jsonb_build_object(
    'operation_id', v_op,
    'preview_token', p_preview_token,
    'target_brand_id', v_tgt_brand_id,
    'target_series_id', v_tgt_series_id,
    'created_count', jsonb_array_length(v_created),
    'skipped_count', v_skipped_cnt,
    'created', v_created,
    'replayed', FALSE
  );

  UPDATE public.catalog_copy_previews SET committed_at = NOW() WHERE token = p_preview_token;

  INSERT INTO public.catalog_copy_operations (
    actor, operation_id, fingerprint, source_series_id,
    target_brand_id, target_series_id, preview_revision, result_json
  )
  VALUES (
    v_uid, v_op, v_prev.fingerprint, v_src_series_id,
    v_tgt_brand_id, v_tgt_series_id, v_prev.revision, v_result
  );

  RETURN v_result;
END;
$$;

-- Lock down obsolete tokenless commit_copy_variants(text, bigint, jsonb) so it cannot bypass preview tokens.
CREATE OR REPLACE FUNCTION public.commit_copy_variants(
  p_operation_id     text,
  p_preview_revision bigint,
  p_request          jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Preview token required: use commit_copy_variants_from_preview.';
END;
$$;
REVOKE ALL ON FUNCTION public.commit_copy_variants(text, bigint, jsonb) FROM PUBLIC, anon, authenticated;

-- Explicit grants for all active 051 RPCs.
REVOKE ALL ON FUNCTION public.tally_customer_mapping_conflicts() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.find_customer_by_tally_identity(text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.claim_counter_ledger_create(uuid, text, text, bigint, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.authorize_counter_ledger_send(uuid, uuid, bigint, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_counter_ledger_uncertain(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fail_counter_ledger_unsent(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.complete_counter_ledger_from_readback(uuid, bigint, text, text, text, boolean, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_counter_draft_approval(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_counter_stock_availability(uuid[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_copy_variants(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.commit_copy_variants_from_preview(text, uuid, boolean) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.tally_customer_mapping_conflicts() TO authenticated;
GRANT EXECUTE ON FUNCTION public.find_customer_by_tally_identity(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.claim_counter_ledger_create(uuid, text, text, bigint, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_counter_ledger_send(uuid, uuid, bigint, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_counter_ledger_uncertain(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fail_counter_ledger_unsent(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_counter_ledger_from_readback(uuid, bigint, text, text, text, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_counter_draft_approval(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_counter_stock_availability(uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_copy_variants(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commit_copy_variants_from_preview(text, uuid, boolean) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
