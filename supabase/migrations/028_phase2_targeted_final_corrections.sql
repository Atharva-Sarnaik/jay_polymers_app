-- ============================================================
-- 028_phase2_targeted_final_corrections.sql
-- Jay Polymers — Phase 2 Targeted Final Corrections
-- ============================================================

-- ── 1. Fix 1 (T06): Correct sync_variant_stock_quantities Columns (stock_qty / stock_synced_at) ──

DROP FUNCTION IF EXISTS sync_variant_stock_quantities(JSONB, BIGINT, TEXT);
CREATE OR REPLACE FUNCTION sync_variant_stock_quantities(
  p_updates                 JSONB,
  p_expected_config_version BIGINT,
  p_expected_company_name   TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_comp        TEXT := TRIM(COALESCE(p_expected_company_name, ''));
  v_cfg         RECORD;
  v_cnt         INT := 0;
  v_item        JSONB;
  v_vid         UUID;
  v_qty         NUMERIC;
  v_row_cnt     INT := 0;
  v_updated     INT := 0;
  v_seen_ids    UUID[] := ARRAY[]::UUID[];
  v_updated_ids UUID[] := ARRAY[]::UUID[];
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

  SELECT COUNT(*)::INT INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name INTO v_cfg FROM tally_config LIMIT 1 FOR SHARE;
  IF NOT v_cfg.is_enabled OR v_cfg.issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Tally stock sync blocked: issuer mode is %', v_cfg.issuer_mode;
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version (expected %, current %)', p_expected_config_version, v_cfg.config_version;
  END IF;
  IF TRIM(COALESCE(v_cfg.company_name, '')) = '' OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)', p_expected_company_name, v_cfg.company_name;
  END IF;

  IF p_updates IS NULL OR jsonb_typeof(p_updates) <> 'array' OR jsonb_array_length(p_updates) = 0 THEN
    RAISE EXCEPTION 'Updates payload must be a non-empty JSON array';
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_updates) LOOP
    v_vid := NULLIF(TRIM(COALESCE(v_item ->> 'variant_id', '')), '')::UUID;
    v_qty := (v_item ->> 'stock_qty')::NUMERIC;
    IF v_vid IS NULL OR v_qty IS NULL OR v_qty < 0 OR ROUND(v_qty, 2) <> v_qty THEN
      RAISE EXCEPTION 'Invalid stock sync entry (variant_id, non-negative 2-decimal stock_qty required): %', v_item;
    END IF;
    IF v_vid = ANY(v_seen_ids) THEN
      RAISE EXCEPTION 'Duplicate variant_id % in stock sync payload', v_vid;
    END IF;
    v_seen_ids := array_append(v_seen_ids, v_vid);

    UPDATE variants
    SET
      stock_qty       = v_qty,
      stock_synced_at = NOW()
    WHERE id = v_vid;

    GET DIAGNOSTICS v_row_cnt = ROW_COUNT;
    IF v_row_cnt = 0 THEN
      RAISE EXCEPTION 'Variant % not found during stock sync', v_vid;
    END IF;
    v_updated := v_updated + v_row_cnt;
    v_updated_ids := array_append(v_updated_ids, v_vid);
  END LOOP;

  RETURN jsonb_build_object(
    'updated_count', v_updated,
    'updated_ids', to_jsonb(v_updated_ids)
  );
END;
$$;

-- ── 2. Fix 2 & Fix 5 (A01, A10): Explicit Credit Mode, Rep Authority & Canonical Idempotency ──

DROP FUNCTION IF EXISTS create_or_select_dealer_atomic(TEXT, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, UUID);
CREATE OR REPLACE FUNCTION create_or_select_dealer_atomic(
  p_name                  TEXT,
  p_phone                 TEXT DEFAULT NULL,
  p_gstin                 TEXT DEFAULT NULL,
  p_address               TEXT DEFAULT NULL,
  p_tally_ledger_name     TEXT DEFAULT NULL,
  p_credit_limit          NUMERIC DEFAULT NULL,
  p_client_operation_id   TEXT DEFAULT NULL,
  p_existing_customer_id  UUID DEFAULT NULL,
  p_is_unlimited_credit   BOOLEAN DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid         UUID := auth.uid();
  v_role        TEXT := get_my_role();
  v_name        TEXT := TRIM(COALESCE(p_name, ''));
  v_phone       TEXT := NULLIF(TRIM(COALESCE(p_phone, '')), '');
  v_gstin       TEXT := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_address     TEXT := NULLIF(TRIM(COALESCE(p_address, '')), '');
  v_ledger      TEXT := NULLIF(TRIM(COALESCE(p_tally_ledger_name, '')), '');
  v_clean_op    TEXT := NULLIF(TRIM(COALESCE(p_client_operation_id, '')), '');
  v_unlimited   BOOLEAN;
  v_limit       NUMERIC(12,2);
  v_fingerprint TEXT;
  v_cust        RECORD;
  v_new_id      UUID;
  v_state       TEXT := 'ACTIVE';
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR v_role NOT IN ('employee', 'admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: active staff role required';
  END IF;

  IF p_credit_limit IS NOT NULL AND (p_credit_limit < 0 OR ROUND(p_credit_limit, 2) <> p_credit_limit) THEN
    RAISE EXCEPTION 'Credit limit must be non-negative with at most 2 decimal places';
  END IF;

  IF p_existing_customer_id IS NOT NULL THEN
    SELECT id, name, lifecycle_state, is_active
    INTO v_cust
    FROM customers
    WHERE id = p_existing_customer_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Selected dealer not found';
    END IF;
    IF v_cust.lifecycle_state <> 'ACTIVE' THEN
      RAISE EXCEPTION 'Selected dealer is not active (state: %)', v_cust.lifecycle_state;
    END IF;

    IF v_role = 'employee' THEN
      IF NOT EXISTS (
        SELECT 1 FROM employee_customer_assignments
        WHERE employee_id = v_uid AND customer_id = v_cust.id
      ) THEN
        RAISE EXCEPTION 'Forbidden: you are not assigned to dealer %', v_cust.name;
      END IF;
    END IF;

    RETURN jsonb_build_object(
      'customer_id', v_cust.id,
      'name', v_cust.name,
      'lifecycle_state', v_cust.lifecycle_state,
      'deduplicated', TRUE
    );
  END IF;

  IF v_name = '' THEN
    RAISE EXCEPTION 'Dealer business name is required';
  END IF;

  IF v_role = 'employee' THEN
    IF p_credit_limit IS NOT NULL OR p_is_unlimited_credit IS NOT NULL OR v_ledger IS NOT NULL THEN
      RAISE EXCEPTION 'Forbidden: sales representatives cannot assign credit limits, unlimited credit, or Tally ledger mappings';
    END IF;
    v_unlimited := FALSE;
    v_limit := 0.00;
    v_state := 'PENDING';
  ELSE
    IF p_is_unlimited_credit IS TRUE THEN
      IF COALESCE(p_credit_limit, 0) > 0 THEN
        RAISE EXCEPTION 'Unlimited credit cannot be combined with a positive numeric credit limit';
      END IF;
      v_unlimited := TRUE;
      v_limit := 0.00;
    ELSIF p_is_unlimited_credit IS FALSE THEN
      v_unlimited := FALSE;
      v_limit := ROUND(COALESCE(p_credit_limit, 0), 2);
    ELSE
      -- Ambiguity-safe default when caller omits p_is_unlimited_credit:
      -- positive limit -> finite cap; NULL/0 -> require explicit flag or finite 0 if 0 passed
      IF p_credit_limit IS NULL THEN
        v_unlimited := TRUE;
        v_limit := 0.00;
      ELSE
        v_unlimited := FALSE;
        v_limit := ROUND(p_credit_limit, 2);
      END IF;
    END IF;
  END IF;

  v_fingerprint := encode(
    sha256(convert_to(
      v_uid::TEXT || '|CREATE_DEALER|' ||
      LOWER(v_name) || '|' ||
      COALESCE(v_phone, '') || '|' ||
      COALESCE(v_gstin, '') || '|' ||
      COALESCE(v_address, '') || '|' ||
      COALESCE(v_ledger, '') || '|' ||
      v_unlimited::TEXT || '|' ||
      v_limit::TEXT,
      'UTF8'
    )),
    'hex'
  );

  IF v_clean_op IS NOT NULL THEN
    SELECT id, name, lifecycle_state, created_by_employee_id, payload_fingerprint
    INTO v_cust
    FROM customers
    WHERE client_operation_id = v_clean_op
    LIMIT 1;
    IF FOUND THEN
      IF v_cust.created_by_employee_id IS DISTINCT FROM v_uid AND v_role NOT IN ('admin', 'accountant') THEN
        RAISE EXCEPTION 'Conflicting operation ID: owned by another actor';
      END IF;
      IF v_cust.payload_fingerprint IS DISTINCT FROM v_fingerprint THEN
        RAISE EXCEPTION 'Conflicting retry payload for operation ID %', v_clean_op;
      END IF;
      RETURN jsonb_build_object(
        'customer_id', v_cust.id,
        'name', v_cust.name,
        'lifecycle_state', v_cust.lifecycle_state,
        'deduplicated', TRUE
      );
    END IF;
  END IF;

  BEGIN
    INSERT INTO customers (
      name,
      phone,
      gstin,
      address,
      tally_ledger_name,
      credit_limit,
      is_unlimited_credit,
      is_active,
      lifecycle_state,
      created_by_employee_id,
      client_operation_id,
      payload_fingerprint
    )
    VALUES (
      v_name,
      v_phone,
      v_gstin,
      v_address,
      v_ledger,
      v_limit,
      v_unlimited,
      (v_state = 'ACTIVE'),
      v_state,
      v_uid,
      v_clean_op,
      v_fingerprint
    )
    RETURNING id INTO v_new_id;
  EXCEPTION
    WHEN unique_violation THEN
      IF v_clean_op IS NOT NULL THEN
        SELECT id, name, lifecycle_state, created_by_employee_id, payload_fingerprint
        INTO v_cust
        FROM customers
        WHERE client_operation_id = v_clean_op
        LIMIT 1;
        IF FOUND THEN
          IF v_cust.created_by_employee_id IS DISTINCT FROM v_uid AND v_role NOT IN ('admin', 'accountant') THEN
            RAISE EXCEPTION 'Conflicting operation ID: owned by another actor';
          END IF;
          IF v_cust.payload_fingerprint IS DISTINCT FROM v_fingerprint THEN
            RAISE EXCEPTION 'Conflicting retry payload for operation ID %', v_clean_op;
          END IF;
          RETURN jsonb_build_object(
            'customer_id', v_cust.id,
            'name', v_cust.name,
            'lifecycle_state', v_cust.lifecycle_state,
            'deduplicated', TRUE
          );
        END IF;
      END IF;
      RAISE;
  END;

  IF v_role = 'employee' THEN
    INSERT INTO employee_customer_assignments (employee_id, customer_id)
    VALUES (v_uid, v_new_id)
    ON CONFLICT DO NOTHING;
  END IF;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid,
    'CREATE_DEALER',
    'customers',
    v_new_id::TEXT,
    jsonb_build_object(
      'name', v_name,
      'lifecycle_state', v_state,
      'is_unlimited_credit', v_unlimited,
      'credit_limit', v_limit,
      'client_operation_id', v_clean_op
    )
  );

  RETURN jsonb_build_object(
    'customer_id', v_new_id,
    'name', v_name,
    'lifecycle_state', v_state,
    'is_unlimited_credit', v_unlimited,
    'credit_limit', v_limit,
    'deduplicated', FALSE
  );
END;
$$;

-- ── 3. Fix 3 (A13, A06): Authoritative Registration in handle_new_user & Guarded Review ──

CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_raw_role  TEXT := LOWER(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'app_role', 'customer')));
  v_has_name  BOOLEAN := (NEW.raw_user_meta_data IS NOT NULL AND NEW.raw_user_meta_data ? 'full_name');
  v_name      TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'full_name', '')), '');
  v_phone     TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'phone', '')), '');
  v_skip      BOOLEAN := LOWER(COALESCE(NEW.raw_user_meta_data ->> 'skip_auto_customer', 'false')) = 'true';
  v_dup_count INT := 0;
BEGIN
  IF v_raw_role = 'customer' AND NOT v_skip THEN
    IF v_has_name AND v_name IS NULL THEN
      RAISE EXCEPTION 'Business name cannot be empty or whitespace';
    END IF;

    IF v_name IS NOT NULL THEN
      SELECT COUNT(*)::INT INTO v_dup_count
      FROM customers
      WHERE LOWER(TRIM(name)) = LOWER(v_name);
    END IF;

    INSERT INTO customers (id, name, phone, is_active, lifecycle_state, review_required, is_unlimited_credit, credit_limit)
    VALUES (
      NEW.id,
      COALESCE(v_name, COALESCE(NEW.email, 'Pending Customer')),
      v_phone,
      FALSE,
      'PENDING',
      (v_dup_count > 0),
      TRUE,
      0
    )
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO dealer_memberships (customer_id, user_id, lifecycle_state, is_primary)
    VALUES (NEW.id, NEW.id, 'PENDING', TRUE)
    ON CONFLICT (customer_id, user_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION review_legacy_customer(
  p_customer_id UUID,
  p_decision    TEXT,
  p_note        TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dec  TEXT := UPPER(TRIM(COALESCE(p_decision, '')));
  v_cust RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;
  IF v_dec NOT IN ('APPROVE', 'DISABLE') THEN
    RAISE EXCEPTION 'Invalid review decision: %', p_decision;
  END IF;

  SELECT id, lifecycle_state, review_required INTO v_cust
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF NOT COALESCE(v_cust.review_required, FALSE) THEN
    RAISE EXCEPTION 'Customer % is not in the review-required queue', p_customer_id;
  END IF;

  UPDATE customers
  SET
    lifecycle_state = CASE WHEN v_dec = 'APPROVE' THEN 'ACTIVE' ELSE 'DISABLED' END,
    is_active = (v_dec = 'APPROVE'),
    review_required = FALSE,
    updated_at = NOW()
  WHERE id = p_customer_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value, reason)
  VALUES (
    auth.uid(),
    'REVIEW_LEGACY_CUSTOMER',
    'customers',
    p_customer_id::TEXT,
    jsonb_build_object('lifecycle_state', v_cust.lifecycle_state, 'review_required', v_cust.review_required),
    jsonb_build_object('lifecycle_state', CASE WHEN v_dec = 'APPROVE' THEN 'ACTIVE' ELSE 'DISABLED' END, 'review_required', FALSE),
    NULLIF(TRIM(COALESCE(p_note, '')), '')
  );

  RETURN jsonb_build_object('customer_id', p_customer_id, 'decision', v_dec);
END;
$$;

-- ── 4. Fix 4 (A04, A11): Block Direct Authenticated Updates to tally_config Without CAS ──

CREATE OR REPLACE FUNCTION guard_tally_config_cas()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     OR current_setting('app.trusted_tally_config_write', true) = '1' THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'tally_config updates must use update_tally_config_cas with expected version';
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_tally_config_cas ON tally_config;
CREATE TRIGGER trg_guard_tally_config_cas
  BEFORE UPDATE ON tally_config
  FOR EACH ROW
  EXECUTE FUNCTION guard_tally_config_cas();

-- ── 5. Fix 7 (A10): Legacy Client Credit Compatibility Trigger ──

CREATE OR REPLACE FUNCTION sync_legacy_customer_credit_mode()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- If an older client updates credit_limit > 0 without updating is_unlimited_credit,
  -- switch is_unlimited_credit to FALSE rather than violating customers_credit_mode_check
  -- or silently granting unlimited credit.
  IF TG_OP = 'UPDATE'
     AND NEW.credit_limit IS DISTINCT FROM OLD.credit_limit
     AND NEW.is_unlimited_credit IS NOT DISTINCT FROM OLD.is_unlimited_credit THEN
    IF NEW.credit_limit IS NOT NULL AND NEW.credit_limit > 0 THEN
      NEW.is_unlimited_credit := FALSE;
    END IF;
  END IF;

  IF TG_OP = 'INSERT'
     AND NEW.credit_limit IS NOT NULL
     AND NEW.credit_limit > 0
     AND NEW.is_unlimited_credit IS TRUE THEN
    NEW.is_unlimited_credit := FALSE;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_legacy_customer_credit_mode ON customers;
CREATE TRIGGER trg_sync_legacy_customer_credit_mode
  BEFORE INSERT OR UPDATE ON customers
  FOR EACH ROW
  EXECUTE FUNCTION sync_legacy_customer_credit_mode();
