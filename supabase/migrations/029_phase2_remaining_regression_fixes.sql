-- ============================================================
-- 029_phase2_remaining_regression_fixes.sql
-- Jay Polymers — Phase 2 Remaining Targeted Regression Fixes
-- ============================================================

-- ── 1. Strict Finite Numeric Validation on Stock Sync & Credit ──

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
  v_qty_type    TEXT;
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
    v_qty_type := jsonb_typeof(v_item -> 'stock_qty');
    IF v_qty_type IS DISTINCT FROM 'number' THEN
      RAISE EXCEPTION 'Invalid stock_qty JSON type (%): finite JSON number required in %', COALESCE(v_qty_type, 'null'), v_item;
    END IF;

    v_qty := (v_item ->> 'stock_qty')::NUMERIC;
    IF v_vid IS NULL
       OR v_qty IS NULL
       OR v_qty::TEXT ~* 'nan|inf'
       OR NOT (v_qty >= 0 AND v_qty <= 999999999.99)
       OR ROUND(v_qty, 2) <> v_qty THEN
      RAISE EXCEPTION 'Invalid stock sync entry (finite non-negative 2-decimal stock_qty required): %', v_item;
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

-- Guard NaN/Infinity at the table constraint level while preserving legacy negative closing stock
ALTER TABLE variants DROP CONSTRAINT IF EXISTS variants_stock_qty_finite;
ALTER TABLE variants ADD CONSTRAINT variants_stock_qty_finite
  CHECK (stock_qty::TEXT !~* 'nan|inf');

ALTER TABLE customers DROP CONSTRAINT IF EXISTS customers_credit_limit_finite;
ALTER TABLE customers ADD CONSTRAINT customers_credit_limit_finite
  CHECK (credit_limit IS NULL OR (credit_limit::TEXT !~* 'nan|inf' AND credit_limit >= 0));

-- ── 2. Strict Business Name Requirement in handle_new_user (Omitted, Null, or Whitespace Rejected) ──

CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_raw_role  TEXT := LOWER(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'app_role', 'customer')));
  v_name      TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'full_name', '')), '');
  v_phone     TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'phone', '')), '');
  v_skip      BOOLEAN := LOWER(COALESCE(NEW.raw_user_meta_data ->> 'skip_auto_customer', 'false')) = 'true';
  v_dup_count INT := 0;
BEGIN
  IF v_raw_role = 'customer' AND NOT v_skip THEN
    IF v_name IS NULL THEN
      RAISE EXCEPTION 'Business name is required and cannot be empty or whitespace';
    END IF;

    SELECT COUNT(*)::INT INTO v_dup_count
    FROM customers
    WHERE LOWER(TRIM(name)) = LOWER(v_name);

    INSERT INTO customers (id, name, phone, is_active, lifecycle_state, review_required, is_unlimited_credit, credit_limit)
    VALUES (
      NEW.id,
      v_name,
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
