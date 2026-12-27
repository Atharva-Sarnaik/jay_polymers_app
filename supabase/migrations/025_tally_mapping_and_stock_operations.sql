-- ============================================================
-- 025_tally_mapping_and_stock_operations.sql
-- Jay Polymers — Phase 2: T06 (Scoped Tally Mapping & Stock Sync)
-- ============================================================

CREATE OR REPLACE FUNCTION map_customer_tally_ledger(
  p_customer_id UUID,
  p_ledger_name TEXT,
  p_guid        TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ledger TEXT := TRIM(COALESCE(p_ledger_name, ''));
  v_guid   TEXT := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cnt    INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;

  IF v_ledger = '' THEN
    RAISE EXCEPTION 'Tally ledger name cannot be empty';
  END IF;

  UPDATE customers
  SET
    tally_ledger_name = v_ledger,
    tally_guid        = COALESCE(v_guid, tally_guid),
    tally_synced_at   = NOW(),
    updated_at        = NOW()
  WHERE id = p_customer_id;

  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  IF v_cnt = 0 THEN
    RAISE EXCEPTION 'Customer % not found; 0 rows updated', p_customer_id;
  END IF;

  RETURN jsonb_build_object(
    'updated_count', v_cnt,
    'customer_id', p_customer_id,
    'tally_ledger_name', v_ledger
  );
END;
$$;

CREATE OR REPLACE FUNCTION map_variant_tally_stock_item(
  p_variant_id      UUID,
  p_stock_item_name TEXT,
  p_guid            TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_item TEXT := TRIM(COALESCE(p_stock_item_name, ''));
  v_guid TEXT := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cnt  INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;

  IF v_item = '' THEN
    RAISE EXCEPTION 'Tally stock item name cannot be empty';
  END IF;

  UPDATE variants
  SET
    tally_stock_item_name = v_item,
    tally_guid            = COALESCE(v_guid, tally_guid)
  WHERE id = p_variant_id;

  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  IF v_cnt = 0 THEN
    RAISE EXCEPTION 'Variant % not found; 0 rows updated', p_variant_id;
  END IF;

  RETURN jsonb_build_object(
    'updated_count', v_cnt,
    'variant_id', p_variant_id,
    'tally_stock_item_name', v_item
  );
END;
$$;

CREATE OR REPLACE FUNCTION sync_variant_stock_quantities(p_updates JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cfg_cnt    INT := 0;
  v_cfg        RECORD;
  v_entry      JSONB;
  v_vid        UUID;
  v_qty        NUMERIC;
  v_row_cnt    INT := 0;
  v_updated    INT := 0;
  v_missing    UUID[] := '{}';
  v_updated_ids UUID[] := '{}';
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cfg_cnt FROM tally_config;
  IF v_cfg_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration missing or ambiguous';
  END IF;

  SELECT issuer_mode, is_enabled INTO v_cfg FROM tally_config LIMIT 1;
  IF v_cfg.issuer_mode <> 'TALLY' OR NOT COALESCE(v_cfg.is_enabled, FALSE) THEN
    RAISE EXCEPTION 'Stock quantity synchronization is blocked when Tally mode is %', v_cfg.issuer_mode;
  END IF;

  IF p_updates IS NULL OR jsonb_typeof(p_updates) <> 'array' THEN
    RAISE EXCEPTION 'Updates payload must be a JSON array';
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(p_updates) LOOP
    v_vid := (v_entry ->> 'variant_id')::UUID;
    v_qty := (v_entry ->> 'stock_qty')::NUMERIC;

    IF v_qty IS NULL OR v_qty < 0 THEN
      RAISE EXCEPTION 'Invalid stock quantity for variant %', v_vid;
    END IF;

    UPDATE variants
    SET
      stock_qty       = v_qty,
      stock_synced_at = NOW()
    WHERE id = v_vid AND is_active = TRUE;

    GET DIAGNOSTICS v_row_cnt = ROW_COUNT;
    IF v_row_cnt = 1 THEN
      v_updated := v_updated + 1;
      v_updated_ids := array_append(v_updated_ids, v_vid);
    ELSE
      v_missing := array_append(v_missing, v_vid);
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'updated_count', v_updated,
    'updated_ids', to_jsonb(v_updated_ids),
    'missing_ids', to_jsonb(v_missing)
  );
END;
$$;
