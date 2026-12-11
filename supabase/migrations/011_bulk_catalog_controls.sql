-- ============================================================
-- 011_bulk_catalog_controls.sql
-- Jay Polymers — Atomic bulk discount, GST slab & HSN RPCs
-- ============================================================

-- Allow accountants to also insert standard discount rates
DROP POLICY IF EXISTS "discount_rate_insert_admin" ON discount_rate_history;
CREATE POLICY "discount_rate_insert_admin_acct" ON discount_rate_history FOR INSERT
  WITH CHECK (is_admin() OR is_accountant());

-- ── 1. Bulk Standard Discount RPC ────────────────────────────

CREATE OR REPLACE FUNCTION apply_bulk_discount_rate(
  p_brand_id  UUID DEFAULT NULL,
  p_series_id UUID DEFAULT NULL,
  p_category  TEXT DEFAULT NULL,
  p_rate_pct  NUMERIC DEFAULT 0
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INT := 0;
BEGIN
  IF NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: admin or accountant role required';
  END IF;

  IF p_rate_pct < 0 OR p_rate_pct > 100 THEN
    RAISE EXCEPTION 'Discount rate must be between 0 and 100';
  END IF;

  INSERT INTO discount_rate_history (variant_id, rate_pct, effective_from, set_by)
  SELECT v.id, p_rate_pct, NOW(), auth.uid()
  FROM variants v
  JOIN series s ON s.id = v.series_id
  WHERE v.is_active = TRUE
    AND (p_brand_id IS NULL OR s.brand_id = p_brand_id)
    AND (p_series_id IS NULL OR v.series_id = p_series_id)
    AND (p_category IS NULL OR p_category = 'All' OR s.category = p_category);

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- ── 2. Bulk GST Rate & HSN Code RPC ──────────────────────────

CREATE OR REPLACE FUNCTION apply_bulk_gst_hsn(
  p_brand_id     UUID DEFAULT NULL,
  p_series_id    UUID DEFAULT NULL,
  p_category     TEXT DEFAULT NULL,
  p_gst_rate_pct NUMERIC DEFAULT NULL,
  p_hsn_code     TEXT DEFAULT NULL
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INT := 0;
  v_hsn   TEXT := NULLIF(TRIM(COALESCE(p_hsn_code, '')), '');
BEGIN
  IF NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: admin or accountant role required';
  END IF;

  IF p_gst_rate_pct IS NOT NULL AND (p_gst_rate_pct < 0 OR p_gst_rate_pct > 28) THEN
    RAISE EXCEPTION 'GST rate must be between 0 and 28';
  END IF;

  IF p_gst_rate_pct IS NULL AND v_hsn IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE variants v
  SET
    gst_rate_pct = COALESCE(p_gst_rate_pct, v.gst_rate_pct),
    hsn_code     = COALESCE(v_hsn, v.hsn_code)
  FROM series s
  WHERE s.id = v.series_id
    AND v.is_active = TRUE
    AND (p_brand_id IS NULL OR s.brand_id = p_brand_id)
    AND (p_series_id IS NULL OR v.series_id = p_series_id)
    AND (p_category IS NULL OR p_category = 'All' OR s.category = p_category);

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
