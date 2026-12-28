-- ============================================================
-- 030_phase3_pricing_orders_credit.sql
-- Phase 3: Authoritative fixed-precision pricing, atomic quote/order
-- acceptance, serialized dealer credit exposure, revision-checked
-- discounts, supply-state tax regime validation, and sealed lines.
-- Additive forward-only migration preserving 001-029.
-- ============================================================

-- ── 1. Explicit Seller & Supply State + Business Timezone (F10, F13) ──

ALTER TABLE app_settings
  ADD COLUMN IF NOT EXISTS seller_state_code TEXT,
  ADD COLUMN IF NOT EXISTS business_timezone TEXT NOT NULL DEFAULT 'Asia/Kolkata',
  ADD COLUMN IF NOT EXISTS tax_rounding_mode TEXT NOT NULL DEFAULT 'LINE_SUM',
  ADD COLUMN IF NOT EXISTS pricing_rule_version INT NOT NULL DEFAULT 1;

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS state_code TEXT,
  ADD COLUMN IF NOT EXISTS gst_registration_type TEXT NOT NULL DEFAULT 'UNKNOWN';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'customers_gst_reg_type_chk'
  ) THEN
    ALTER TABLE customers
      ADD CONSTRAINT customers_gst_reg_type_chk
      CHECK (gst_registration_type IN ('REGISTERED', 'UNREGISTERED', 'UNKNOWN', 'CONFLICT'));
  END IF;
END $$;

-- ── 2. Authoritative Order & Line Snapshots + Price Revisions (B04, F01, F04, F05, O01) ──

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS current_price_revision INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS accepted_payable_paise BIGINT,
  ADD COLUMN IF NOT EXISTS payable_paise BIGINT,
  ADD COLUMN IF NOT EXISTS taxable_paise BIGINT,
  ADD COLUMN IF NOT EXISTS total_tax_paise BIGINT,
  ADD COLUMN IF NOT EXISTS cgst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS sgst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS igst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS round_off_paise BIGINT,
  ADD COLUMN IF NOT EXISTS tax_regime TEXT,
  ADD COLUMN IF NOT EXISTS business_date DATE,
  ADD COLUMN IF NOT EXISTS client_created_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS request_payload_hash TEXT,
  ADD COLUMN IF NOT EXISTS accepted_snapshot JSONB;

ALTER TABLE order_line_items
  ADD COLUMN IF NOT EXISTS line_taxable_paise BIGINT,
  ADD COLUMN IF NOT EXISTS line_tax_paise BIGINT,
  ADD COLUMN IF NOT EXISTS line_cgst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS line_sgst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS line_igst_paise BIGINT,
  ADD COLUMN IF NOT EXISTS line_total_paise BIGINT,
  ADD COLUMN IF NOT EXISTS gst_rate_pct_snapshot NUMERIC(5,2),
  ADD COLUMN IF NOT EXISTS hsn_code_snapshot TEXT,
  ADD COLUMN IF NOT EXISTS unit_snapshot TEXT,
  ADD COLUMN IF NOT EXISTS variant_name_snapshot TEXT,
  ADD COLUMN IF NOT EXISTS brand_name_snapshot TEXT,
  ADD COLUMN IF NOT EXISTS series_name_snapshot TEXT;

CREATE TABLE IF NOT EXISTS order_price_revisions (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id           UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  revision_no        INT NOT NULL,
  revision_type      TEXT NOT NULL CHECK (revision_type IN ('ACCEPTED', 'DISCOUNTED', 'INVOICED')),
  pricing_as_of      TIMESTAMPTZ NOT NULL,
  business_date      DATE NOT NULL,
  seller_state_code  TEXT,
  buyer_state_code   TEXT,
  tax_regime         TEXT NOT NULL CHECK (tax_regime IN ('LOCAL', 'INTERSTATE', 'EXEMPT', 'AMBIGUOUS')),
  round_off_enabled  BOOLEAN NOT NULL,
  order_discount_pct NUMERIC(5,2) NOT NULL DEFAULT 0,
  subtotal_paise     BIGINT NOT NULL,
  taxable_paise      BIGINT NOT NULL,
  cgst_paise         BIGINT NOT NULL DEFAULT 0,
  sgst_paise         BIGINT NOT NULL DEFAULT 0,
  igst_paise         BIGINT NOT NULL DEFAULT 0,
  total_tax_paise    BIGINT NOT NULL,
  round_off_paise    BIGINT NOT NULL DEFAULT 0,
  payable_paise      BIGINT NOT NULL,
  snapshot_json      JSONB NOT NULL,
  created_by         UUID,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (order_id, revision_no)
);

ALTER TABLE order_price_revisions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS order_price_revisions_select ON order_price_revisions;
CREATE POLICY order_price_revisions_select ON order_price_revisions
  FOR SELECT TO authenticated
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant() OR EXISTS (
        SELECT 1 FROM orders o
        WHERE o.id = order_price_revisions.order_id
          AND (
            (get_my_role() = 'customer' AND has_active_dealer_access(o.customer_id))
            OR (get_my_role() = 'employee' AND o.employee_id = auth.uid())
          )
      )
    )
  );

REVOKE ALL ON order_price_revisions FROM PUBLIC, anon;
GRANT SELECT ON order_price_revisions TO authenticated;

-- Seal order_line_items against direct client mutation outside trusted RPCs (B04, O01)
CREATE OR REPLACE FUNCTION guard_sealed_order_lines()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.trusted_order_write', TRUE) = '1' THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;
  -- Allow non-API superuser/migration/SQL-editor maintenance when no JWT role is active
  IF auth.uid() IS NULL AND current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Direct writes to order_line_items are forbidden; use authorized order/discount RPCs.';
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_sealed_order_lines ON order_line_items;
CREATE TRIGGER trg_guard_sealed_order_lines
  BEFORE INSERT OR UPDATE OR DELETE ON order_line_items
  FOR EACH ROW
  EXECUTE FUNCTION guard_sealed_order_lines();

-- ── 3. Deterministic Supply Tax Regime Helper (F10) ──

CREATE OR REPLACE FUNCTION resolve_supply_tax_regime(
  p_seller_state TEXT,
  p_seller_gstin TEXT,
  p_buyer_state  TEXT,
  p_buyer_gstin  TEXT,
  p_buyer_reg    TEXT DEFAULT 'UNKNOWN'
)
RETURNS JSONB
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_seller_gstin TEXT := UPPER(TRIM(COALESCE(p_seller_gstin, '')));
  v_buyer_gstin  TEXT := UPPER(TRIM(COALESCE(p_buyer_gstin, '')));
  v_seller_pfx   TEXT := CASE WHEN v_seller_gstin ~ '^[0-9]{2}' THEN SUBSTRING(v_seller_gstin, 1, 2) ELSE NULL END;
  v_buyer_pfx    TEXT := CASE WHEN v_buyer_gstin ~ '^[0-9]{2}' THEN SUBSTRING(v_buyer_gstin, 1, 2) ELSE NULL END;
  v_seller_st    TEXT := NULLIF(TRIM(COALESCE(p_seller_state, '')), '');
  v_buyer_st     TEXT := NULLIF(TRIM(COALESCE(p_buyer_state, '')), '');
  v_reg          TEXT := UPPER(COALESCE(NULLIF(TRIM(p_buyer_reg), ''), 'UNKNOWN'));
BEGIN
  IF v_seller_st IS NOT NULL AND v_seller_pfx IS NOT NULL AND v_seller_st <> v_seller_pfx THEN
    RETURN jsonb_build_object(
      'regime', 'AMBIGUOUS',
      'seller_state', v_seller_st,
      'buyer_state', COALESCE(v_buyer_st, v_buyer_pfx),
      'reason', 'Seller state_code conflicts with seller GSTIN prefix'
    );
  END IF;
  v_seller_st := COALESCE(v_seller_st, v_seller_pfx);

  IF v_buyer_st IS NOT NULL AND v_buyer_pfx IS NOT NULL AND v_buyer_st <> v_buyer_pfx THEN
    RETURN jsonb_build_object(
      'regime', 'AMBIGUOUS',
      'seller_state', v_seller_st,
      'buyer_state', v_buyer_st,
      'reason', 'Buyer state_code conflicts with buyer GSTIN prefix'
    );
  END IF;
  v_buyer_st := COALESCE(v_buyer_st, v_buyer_pfx);

  IF v_reg = 'CONFLICT' THEN
    RETURN jsonb_build_object(
      'regime', 'AMBIGUOUS',
      'seller_state', v_seller_st,
      'buyer_state', v_buyer_st,
      'reason', 'Buyer GST registration is marked CONFLICT'
    );
  END IF;

  IF v_seller_st IS NULL THEN
    -- Preserve compatibility when seller state is not yet configured, but flag missing explicitly
    IF v_buyer_st IS NULL THEN
      RETURN jsonb_build_object(
        'regime', 'AMBIGUOUS',
        'seller_state', NULL,
        'buyer_state', NULL,
        'reason', 'Both seller and buyer state codes are missing'
      );
    END IF;
    RETURN jsonb_build_object(
      'regime', 'AMBIGUOUS',
      'seller_state', NULL,
      'buyer_state', v_buyer_st,
      'reason', 'Seller state code is missing'
    );
  END IF;

  IF v_buyer_st IS NULL THEN
    IF v_reg = 'UNREGISTERED' THEN
      RETURN jsonb_build_object(
        'regime', 'AMBIGUOUS',
        'seller_state', v_seller_st,
        'buyer_state', NULL,
        'reason', 'Unregistered buyer requires explicit place-of-supply state_code'
      );
    END IF;
    RETURN jsonb_build_object(
      'regime', 'AMBIGUOUS',
      'seller_state', v_seller_st,
      'buyer_state', NULL,
      'reason', 'Buyer state_code and GSTIN are missing'
    );
  END IF;

  IF v_seller_st = v_buyer_st THEN
    RETURN jsonb_build_object(
      'regime', 'LOCAL',
      'seller_state', v_seller_st,
      'buyer_state', v_buyer_st,
      'reason', NULL
    );
  END IF;

  RETURN jsonb_build_object(
    'regime', 'INTERSTATE',
    'seller_state', v_seller_st,
    'buyer_state', v_buyer_st,
    'reason', NULL
  );
END;
$$;

-- ── 4. Single Authoritative Fixed-Precision Quote Engine (F05, F13, F14, A09) ──

CREATE OR REPLACE FUNCTION compute_order_quote_internal(
  p_customer_id       UUID,
  p_items             JSONB,
  p_as_of             TIMESTAMPTZ DEFAULT NOW(),
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts    JSONB DEFAULT '{}'::JSONB,
  p_use_existing_snaps BOOLEAN DEFAULT FALSE,
  p_order_id          UUID DEFAULT NULL,
  p_require_known_tax BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_settings          RECORD;
  v_settings_count    INT := 0;
  v_customer          RECORD;
  v_regime_info       JSONB;
  v_tax_regime        TEXT;
  v_business_date     DATE;
  v_agg_items         JSONB;
  v_item              JSONB;
  v_variant_id        UUID;
  v_qty               INT;
  v_variant           RECORD;
  v_std_disc          NUMERIC(5,2);
  v_addl_disc         NUMERIC(5,2);
  v_order_disc        NUMERIC(5,2) := COALESCE(p_order_discount_pct, 0);
  v_gst_pct           NUMERIC(5,2);
  v_eff_unit          NUMERIC(20,8);
  v_line_taxable_p    BIGINT;
  v_line_tax_p        BIGINT;
  v_line_cgst_p       BIGINT;
  v_line_sgst_p       BIGINT;
  v_line_igst_p       BIGINT;
  v_taxable_total_p   BIGINT := 0;
  v_tax_total_p       BIGINT := 0;
  v_cgst_total_p      BIGINT := 0;
  v_sgst_total_p      BIGINT := 0;
  v_igst_total_p      BIGINT := 0;
  v_raw_total_p       BIGINT := 0;
  v_payable_p         BIGINT := 0;
  v_round_off_p       BIGINT := 0;
  v_lines_out         JSONB := '[]'::JSONB;
  v_existing_line     RECORD;
  v_eff_tax_split     TEXT;
BEGIN
  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%).', v_settings_count;
  END IF;

  SELECT
    company_name,
    seller_gstin,
    seller_address,
    seller_state_code,
    business_timezone,
    default_gst_rate_pct,
    round_off_enabled,
    enforce_pkg_multiples,
    max_accountant_discount_pct,
    allow_discount_stacking
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.default_gst_rate_pct IS NULL
     OR v_settings.round_off_enabled IS NULL
     OR v_settings.enforce_pkg_multiples IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete.';
  END IF;

  SELECT id, name, gstin, state_code, gst_registration_type, lifecycle_state, credit_limit, is_unlimited_credit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

  v_business_date := (p_as_of AT TIME ZONE COALESCE(NULLIF(TRIM(v_settings.business_timezone), ''), 'Asia/Kolkata'))::DATE;

  v_regime_info := resolve_supply_tax_regime(
    v_settings.seller_state_code,
    v_settings.seller_gstin,
    v_customer.state_code,
    v_customer.gstin,
    v_customer.gst_registration_type
  );
  v_tax_regime := v_regime_info ->> 'regime';

  IF p_require_known_tax AND v_tax_regime = 'AMBIGUOUS' THEN
    RAISE EXCEPTION 'Ambiguous supply state/tax regime: %', v_regime_info ->> 'reason';
  END IF;

  -- For legacy/unconfigured state previews where p_require_known_tax = FALSE,
  -- keep tax_regime = 'AMBIGUOUS' in metadata while splitting CGST/SGST only if allowed.
  v_eff_tax_split := CASE
    WHEN v_tax_regime = 'INTERSTATE' THEN 'INTERSTATE'
    ELSE 'LOCAL'
  END;

  IF p_use_existing_snaps AND p_order_id IS NOT NULL THEN
    FOR v_existing_line IN
      SELECT
        oli.id,
        oli.variant_id,
        oli.qty,
        oli.mrp_snapshot,
        oli.std_discount_rate_snapshot,
        COALESCE((p_line_discounts ->> oli.id::TEXT)::NUMERIC, oli.additional_discount_rate, 0)::NUMERIC(5,2) AS addl_rate,
        COALESCE(oli.gst_rate_pct_snapshot, v.gst_rate_pct, v_settings.default_gst_rate_pct) AS gst_pct,
        COALESCE(oli.hsn_code_snapshot, v.hsn_code) AS hsn_code,
        COALESCE(oli.unit_snapshot, v.tally_unit, 'Nos') AS unit_name,
        COALESCE(oli.variant_name_snapshot, v.name) AS variant_name,
        COALESCE(oli.brand_name_snapshot, b.name, '') AS brand_name,
        COALESCE(oli.series_name_snapshot, s.name, '') AS series_name
      FROM order_line_items oli
      LEFT JOIN variants v ON v.id = oli.variant_id
      LEFT JOIN series s ON s.id = v.series_id
      LEFT JOIN brands b ON b.id = s.brand_id
      WHERE oli.order_id = p_order_id
      ORDER BY oli.id
    LOOP
      v_eff_unit := (
        v_existing_line.mrp_snapshot::NUMERIC(20,8)
        * (1 - v_existing_line.std_discount_rate_snapshot::NUMERIC(20,8) / 100.0)
        * (1 - v_existing_line.addl_rate::NUMERIC(20,8) / 100.0)
        * (1 - v_order_disc::NUMERIC(20,8) / 100.0)
      );
      v_line_taxable_p := ROUND(v_eff_unit * v_existing_line.qty * 100)::BIGINT;
      v_line_tax_p := ROUND(v_line_taxable_p::NUMERIC * v_existing_line.gst_pct / 100.0)::BIGINT;

      IF v_eff_tax_split = 'INTERSTATE' THEN
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
        v_line_igst_p := v_line_tax_p;
      ELSE
        v_line_cgst_p := v_line_tax_p / 2;
        v_line_sgst_p := v_line_tax_p - v_line_cgst_p;
        v_line_igst_p := 0;
      END IF;

      v_taxable_total_p := v_taxable_total_p + v_line_taxable_p;
      v_tax_total_p := v_tax_total_p + v_line_tax_p;
      v_cgst_total_p := v_cgst_total_p + v_line_cgst_p;
      v_sgst_total_p := v_sgst_total_p + v_line_sgst_p;
      v_igst_total_p := v_igst_total_p + v_line_igst_p;

      v_lines_out := v_lines_out || jsonb_build_object(
        'line_id', v_existing_line.id,
        'variant_id', v_existing_line.variant_id,
        'qty', v_existing_line.qty,
        'mrp_snapshot', v_existing_line.mrp_snapshot,
        'std_discount_rate_snapshot', v_existing_line.std_discount_rate_snapshot,
        'additional_discount_rate', v_existing_line.addl_rate,
        'gst_rate_pct', v_existing_line.gst_pct,
        'hsn_code', v_existing_line.hsn_code,
        'unit', v_existing_line.unit_name,
        'variant_name', v_existing_line.variant_name,
        'brand_name', v_existing_line.brand_name,
        'series_name', v_existing_line.series_name,
        'line_taxable_paise', v_line_taxable_p,
        'line_tax_paise', v_line_tax_p,
        'line_cgst_paise', v_line_cgst_p,
        'line_sgst_paise', v_line_sgst_p,
        'line_igst_paise', v_line_igst_p,
        'line_total_paise', v_line_taxable_p + v_line_tax_p
      );
    END LOOP;
  ELSE
    -- Aggregate duplicate variant lines so package-multiple checks cannot be bypassed by splitting lines
    SELECT jsonb_agg(
      jsonb_build_object('variant_id', agg.variant_id, 'qty', agg.total_qty)
      ORDER BY agg.variant_id
    )
    INTO v_agg_items
    FROM (
      SELECT
        (elem ->> 'variant_id')::UUID AS variant_id,
        SUM((elem ->> 'qty')::INT)::INT AS total_qty
      FROM jsonb_array_elements(p_items) AS elem
      GROUP BY (elem ->> 'variant_id')::UUID
    ) agg;

    IF v_agg_items IS NULL OR jsonb_array_length(v_agg_items) = 0 THEN
      RAISE EXCEPTION 'Order must contain at least one item';
    END IF;

    FOR v_item IN SELECT * FROM jsonb_array_elements(v_agg_items) LOOP
      v_variant_id := (v_item ->> 'variant_id')::UUID;
      v_qty := (v_item ->> 'qty')::INT;

      IF v_variant_id IS NULL OR v_qty IS NULL OR v_qty <= 0 THEN
        RAISE EXCEPTION 'Invalid item variant_id or quantity';
      END IF;

      SELECT v.id, v.name, v.mrp, v.std_pkg_qty, v.is_active, v.gst_rate_pct, v.hsn_code, v.tally_unit,
             s.name AS series_name, b.name AS brand_name
      INTO v_variant
      FROM variants v
      LEFT JOIN series s ON s.id = v.series_id
      LEFT JOIN brands b ON b.id = s.brand_id
      WHERE v.id = v_variant_id;

      IF NOT FOUND OR NOT v_variant.is_active THEN
        RAISE EXCEPTION 'Variant % is missing or inactive', v_variant_id;
      END IF;

      IF v_settings.enforce_pkg_multiples AND v_variant.std_pkg_qty > 0 AND (v_qty % v_variant.std_pkg_qty) <> 0 THEN
        RAISE EXCEPTION 'Quantity % for % must be a multiple of standard packing %', v_qty, v_variant.name, v_variant.std_pkg_qty;
      END IF;

      -- Authoritative as-of lookup: ignore future rates (effective_from > p_as_of), deterministic tie-break
      SELECT COALESCE(d.rate_pct, 0) INTO v_std_disc
      FROM discount_rate_history d
      WHERE d.variant_id = v_variant_id
        AND d.effective_from <= p_as_of
      ORDER BY d.effective_from DESC, d.created_at DESC, d.id DESC
      LIMIT 1;
      v_std_disc := COALESCE(v_std_disc, 0);

      v_addl_disc := COALESCE((p_line_discounts ->> v_variant_id::TEXT)::NUMERIC, 0)::NUMERIC(5,2);
      v_gst_pct := COALESCE(v_variant.gst_rate_pct, v_settings.default_gst_rate_pct);

      v_eff_unit := (
        v_variant.mrp::NUMERIC(20,8)
        * (1 - v_std_disc::NUMERIC(20,8) / 100.0)
        * (1 - v_addl_disc::NUMERIC(20,8) / 100.0)
        * (1 - v_order_disc::NUMERIC(20,8) / 100.0)
      );
      v_line_taxable_p := ROUND(v_eff_unit * v_qty * 100)::BIGINT;
      v_line_tax_p := ROUND(v_line_taxable_p::NUMERIC * v_gst_pct / 100.0)::BIGINT;

      IF v_eff_tax_split = 'INTERSTATE' THEN
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
        v_line_igst_p := v_line_tax_p;
      ELSE
        v_line_cgst_p := v_line_tax_p / 2;
        v_line_sgst_p := v_line_tax_p - v_line_cgst_p;
        v_line_igst_p := 0;
      END IF;

      v_taxable_total_p := v_taxable_total_p + v_line_taxable_p;
      v_tax_total_p := v_tax_total_p + v_line_tax_p;
      v_cgst_total_p := v_cgst_total_p + v_line_cgst_p;
      v_sgst_total_p := v_sgst_total_p + v_line_sgst_p;
      v_igst_total_p := v_igst_total_p + v_line_igst_p;

      v_lines_out := v_lines_out || jsonb_build_object(
        'variant_id', v_variant.id,
        'qty', v_qty,
        'mrp_snapshot', v_variant.mrp,
        'std_discount_rate_snapshot', v_std_disc,
        'additional_discount_rate', v_addl_disc,
        'gst_rate_pct', v_gst_pct,
        'hsn_code', v_variant.hsn_code,
        'unit', COALESCE(v_variant.tally_unit, 'Nos'),
        'variant_name', v_variant.name,
        'brand_name', COALESCE(v_variant.brand_name, ''),
        'series_name', COALESCE(v_variant.series_name, ''),
        'line_taxable_paise', v_line_taxable_p,
        'line_tax_paise', v_line_tax_p,
        'line_cgst_paise', v_line_cgst_p,
        'line_sgst_paise', v_line_sgst_p,
        'line_igst_paise', v_line_igst_p,
        'line_total_paise', v_line_taxable_p + v_line_tax_p
      );
    END LOOP;
  END IF;

  v_raw_total_p := v_taxable_total_p + v_tax_total_p;
  IF v_settings.round_off_enabled THEN
    -- Exact half-up rounding to nearest rupee (100 paise)
    v_payable_p := ((v_raw_total_p + 50) / 100) * 100;
    v_round_off_p := v_payable_p - v_raw_total_p;
  ELSE
    v_payable_p := v_raw_total_p;
    v_round_off_p := 0;
  END IF;

  RETURN jsonb_build_object(
    'pricing_as_of', p_as_of,
    'business_date', v_business_date,
    'seller_state_code', v_regime_info ->> 'seller_state',
    'buyer_state_code', v_regime_info ->> 'buyer_state',
    'tax_regime', v_tax_regime,
    'tax_reason', v_regime_info ->> 'reason',
    'round_off_enabled', v_settings.round_off_enabled,
    'order_discount_pct', v_order_disc,
    'taxable_paise', v_taxable_total_p,
    'cgst_paise', v_cgst_total_p,
    'sgst_paise', v_sgst_total_p,
    'igst_paise', v_igst_total_p,
    'total_tax_paise', v_tax_total_p,
    'round_off_paise', v_round_off_p,
    'payable_paise', v_payable_p,
    'lines', v_lines_out
  );
END;
$$;

REVOKE ALL ON FUNCTION compute_order_quote_internal(UUID, JSONB, TIMESTAMPTZ, NUMERIC, JSONB, BOOLEAN, UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;

-- ── 5. Public Server Quote Preview RPC (F08, F01) ──

CREATE OR REPLACE FUNCTION preview_order_quote(
  p_customer_id       UUID,
  p_items             JSONB DEFAULT '[]'::JSONB,
  p_order_id          UUID DEFAULT NULL,
  p_use_order_flat    BOOLEAN DEFAULT TRUE,
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts    JSONB DEFAULT '[]'::JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           UUID := auth.uid();
  v_role          TEXT := get_my_role();
  v_line_map      JSONB := '{}'::JSONB;
  v_entry         JSONB;
  v_order_disc    NUMERIC := COALESCE(p_order_discount_pct, 0);
  v_settings      RECORD;
  v_line_rate     NUMERIC;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF v_role = 'customer' THEN
    IF NOT has_active_dealer_access(p_customer_id) THEN
      RAISE EXCEPTION 'Forbidden: customer does not have access to this dealer';
    END IF;
  ELSIF v_role = 'employee' THEN
    IF NOT EXISTS (
      SELECT 1 FROM employee_customer_assignments
      WHERE employee_id = v_uid AND customer_id = p_customer_id
    ) THEN
      RAISE EXCEPTION 'Forbidden: employee is not assigned to this dealer';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot preview quotes', v_role;
  END IF;

  SELECT max_accountant_discount_pct, allow_discount_stacking
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF p_order_id IS NOT NULL THEN
    IF v_role NOT IN ('admin', 'accountant') THEN
      RAISE EXCEPTION 'Forbidden: only admin or accountant can preview order discount edits';
    END IF;
    IF p_use_order_flat THEN
      IF v_order_disc < 0 OR v_order_disc > COALESCE(v_settings.max_accountant_discount_pct, 100) THEN
        RAISE EXCEPTION 'Order discount exceeds configured limit';
      END IF;
      IF NOT COALESCE(v_settings.allow_discount_stacking, FALSE) THEN
        SELECT COALESCE(jsonb_object_agg(id::TEXT, 0), '{}'::JSONB)
        INTO v_line_map
        FROM order_line_items
        WHERE order_id = p_order_id;
      END IF;
    ELSE
      v_order_disc := 0;
      FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_discounts, '[]'::JSONB)) LOOP
        v_line_rate := COALESCE((v_entry ->> 'rate')::NUMERIC, 0);
        IF v_line_rate < 0 OR v_line_rate > COALESCE(v_settings.max_accountant_discount_pct, 100) THEN
          RAISE EXCEPTION 'Line discount exceeds configured limit';
        END IF;
        v_line_map := v_line_map || jsonb_build_object(v_entry ->> 'id', v_line_rate);
      END LOOP;
    END IF;
    RETURN compute_order_quote_internal(
      p_customer_id,
      '[]'::JSONB,
      NOW(),
      v_order_disc,
      v_line_map,
      TRUE,
      p_order_id,
      FALSE
    );
  END IF;

  RETURN compute_order_quote_internal(
    p_customer_id,
    p_items,
    NOW(),
    0,
    '{}'::JSONB,
    FALSE,
    NULL,
    FALSE
  );
END;
$$;

REVOKE ALL ON FUNCTION preview_order_quote(UUID, JSONB, UUID, BOOLEAN, NUMERIC, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION preview_order_quote(UUID, JSONB, UUID, BOOLEAN, NUMERIC, JSONB) TO authenticated;

-- ── 6. Protected Dealer Exposure Aggregate (F06, F07) ──

CREATE OR REPLACE FUNCTION compute_dealer_exposure_paise(p_customer_id UUID)
RETURNS BIGINT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_default_gst NUMERIC(5,2) := 18.0;
  v_exposure_p  BIGINT := 0;
BEGIN
  SELECT COALESCE(default_gst_rate_pct, 18.0) INTO v_default_gst FROM app_settings LIMIT 1;

  SELECT COALESCE(SUM(
    GREATEST(
      COALESCE(
        o.payable_paise,
        (
          SELECT COALESCE(ROUND(SUM(
            ROUND(
              oli.mrp_snapshot::NUMERIC(20,8)
              * (1 - oli.std_discount_rate_snapshot::NUMERIC(20,8) / 100.0)
              * (1 - COALESCE(oli.additional_discount_rate, 0)::NUMERIC(20,8) / 100.0)
              * (1 - COALESCE(o.order_discount_pct, 0)::NUMERIC(20,8) / 100.0)
              * oli.qty * 100
            ) * (1 + COALESCE(vv.gst_rate_pct, v_default_gst) / 100.0)
          ), 0)::BIGINT, 0)
          FROM order_line_items oli
          LEFT JOIN variants vv ON vv.id = oli.variant_id
          WHERE oli.order_id = o.id
        )
      ) - ROUND(COALESCE(o.paid_amount, 0) * 100)::BIGINT,
      0
    )
  ), 0)::BIGINT
  INTO v_exposure_p
  FROM orders o
  WHERE o.customer_id = p_customer_id
    AND o.status IN ('SUBMITTED', 'CHIT_GENERATED', 'DISCOUNTED', 'INVOICED', 'SENT_TO_CUSTOMER')
    AND o.payment_status <> 'PAID';

  RETURN v_exposure_p;
END;
$$;

REVOKE ALL ON FUNCTION compute_dealer_exposure_paise(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION compute_dealer_exposure_paise(UUID) TO authenticated;

-- ── 7. Atomic submit_order_atomic (B04, F05, F06, F07, F13, F14, A09, O01) ──

CREATE OR REPLACE FUNCTION submit_order_atomic(
  p_customer_id      UUID,
  p_items            JSONB,
  p_local_draft_id   TEXT DEFAULT NULL,
  p_notes            TEXT DEFAULT NULL,
  p_client_created_at TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid               UUID := auth.uid();
  v_role              TEXT := get_my_role();
  v_settings_count    INT := 0;
  v_settings          RECORD;
  v_customer          RECORD;
  v_existing          RECORD;
  v_existing_items    JSONB;
  v_requested_items   JSONB;
  v_request_hash      TEXT;
  v_clean_draft_id    TEXT := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_owner_matches     BOOLEAN := FALSE;
  v_as_of             TIMESTAMPTZ := NOW();
  v_quote             JSONB;
  v_payable_p         BIGINT;
  v_exposure_p        BIGINT;
  v_limit_p           BIGINT;
  v_order_id          UUID;
  v_line              JSONB;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one item';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  -- Lock business settings & validate
  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%). Order submission blocked.', v_settings_count;
  END IF;

  SELECT
    customer_self_order_enabled,
    enforce_credit_limit,
    enforce_pkg_multiples,
    default_gst_rate_pct
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.customer_self_order_enabled IS NULL
     OR v_settings.enforce_credit_limit IS NULL
     OR v_settings.enforce_pkg_multiples IS NULL
     OR v_settings.default_gst_rate_pct IS NULL
     OR v_settings.default_gst_rate_pct < 0
     OR v_settings.default_gst_rate_pct > 28 THEN
    RAISE EXCEPTION 'Business settings are incomplete or invalid. Order submission blocked.';
  END IF;

  IF v_role = 'customer' THEN
    IF NOT has_active_dealer_access(p_customer_id) THEN
      RAISE EXCEPTION 'Forbidden: customers can only place orders for their verified dealer account';
    END IF;
    IF NOT v_settings.customer_self_order_enabled THEN
      RAISE EXCEPTION 'Self-service ordering is currently disabled by administrator';
    END IF;
  ELSIF v_role = 'employee' THEN
    IF NOT EXISTS (
      SELECT 1 FROM employee_customer_assignments
      WHERE employee_id = v_uid AND customer_id = p_customer_id
    ) THEN
      RAISE EXCEPTION 'Forbidden: employee is not assigned to this dealer';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot submit orders', v_role;
  END IF;

  -- Serialize idempotent draft replay if local_draft_id is provided
  IF v_clean_draft_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext(v_clean_draft_id));
  END IF;

  -- Lock dealer row for serialized credit & lifecycle validation (F06, F07)
  SELECT id, name, is_active, lifecycle_state, credit_limit, is_unlimited_credit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF v_customer.lifecycle_state <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Customer % is not active (state: %)', v_customer.name, v_customer.lifecycle_state;
  END IF;

  -- Canonicalize aggregated requested items for deterministic fingerprint & duplicate check
  SELECT jsonb_agg(
    jsonb_build_object('variant_id', agg.variant_id, 'qty', agg.total_qty)
    ORDER BY agg.variant_id
  )
  INTO v_requested_items
  FROM (
    SELECT
      (elem ->> 'variant_id')::UUID AS variant_id,
      SUM((elem ->> 'qty')::INT)::INT AS total_qty
    FROM jsonb_array_elements(p_items) AS elem
    GROUP BY (elem ->> 'variant_id')::UUID
  ) agg;

  v_request_hash := encode(
    sha256(convert_to(
      jsonb_build_object(
        'customer_id', p_customer_id,
        'items', v_requested_items,
        'notes', NULLIF(TRIM(COALESCE(p_notes, '')), '')
      )::TEXT,
      'UTF8'
    )),
    'hex'
  );

  IF v_clean_draft_id IS NOT NULL THEN
    SELECT id, customer_id, employee_id, status::TEXT AS status,
           current_price_revision, payable_paise, taxable_paise,
           total_tax_paise, round_off_paise, tax_regime, business_date
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      v_owner_matches := CASE
        WHEN v_role = 'customer' THEN has_active_dealer_access(v_existing.customer_id) AND v_existing.employee_id IS NULL
        ELSE v_existing.employee_id IS NOT DISTINCT FROM v_uid
      END;

      IF NOT v_owner_matches THEN
        RAISE EXCEPTION 'Conflicting offline draft %: belongs to another user or dealer', v_clean_draft_id;
      END IF;
      IF v_existing.customer_id <> p_customer_id THEN
        RAISE EXCEPTION 'Conflicting offline draft %: was created for a different customer', v_clean_draft_id;
      END IF;

      SELECT jsonb_agg(
        jsonb_build_object('variant_id', oli.variant_id, 'qty', oli.qty)
        ORDER BY oli.variant_id
      )
      INTO v_existing_items
      FROM order_line_items oli
      WHERE oli.order_id = v_existing.id;

      IF v_existing_items IS DISTINCT FROM v_requested_items THEN
        RAISE EXCEPTION 'Conflicting offline draft %: already exists with different line items', v_clean_draft_id;
      END IF;

      RETURN jsonb_build_object(
        'order_id', v_existing.id,
        'status', v_existing.status,
        'deduplicated', TRUE,
        'current_price_revision', v_existing.current_price_revision,
        'payable_paise', v_existing.payable_paise,
        'taxable_paise', v_existing.taxable_paise,
        'total_tax_paise', v_existing.total_tax_paise,
        'round_off_paise', v_existing.round_off_paise,
        'tax_regime', v_existing.tax_regime,
        'business_date', v_existing.business_date
      );
    END IF;
  END IF;

  -- Compute authoritative server quote using server UTC instant (v_as_of)
  v_quote := compute_order_quote_internal(
    p_customer_id,
    v_requested_items,
    v_as_of,
    0,
    '{}'::JSONB,
    FALSE,
    NULL,
    FALSE
  );

  v_payable_p := (v_quote ->> 'payable_paise')::BIGINT;

  IF v_settings.enforce_credit_limit AND NOT COALESCE(v_customer.is_unlimited_credit, FALSE) THEN
    v_exposure_p := compute_dealer_exposure_paise(p_customer_id);
    v_limit_p := ROUND(COALESCE(v_customer.credit_limit, 0) * 100)::BIGINT;
    IF (v_exposure_p + v_payable_p) > v_limit_p THEN
      RAISE EXCEPTION 'Credit limit exceeded: outstanding (%) + order (%) > limit (%)',
        ROUND(v_exposure_p / 100.0, 2), ROUND(v_payable_p / 100.0, 2), COALESCE(v_customer.credit_limit, 0);
    END IF;
  END IF;

  INSERT INTO orders (
    customer_id,
    employee_id,
    status,
    local_draft_id,
    notes,
    client_created_at,
    request_payload_hash,
    current_price_revision,
    accepted_payable_paise,
    payable_paise,
    taxable_paise,
    total_tax_paise,
    cgst_paise,
    sgst_paise,
    igst_paise,
    round_off_paise,
    tax_regime,
    business_date,
    accepted_snapshot
  )
  VALUES (
    p_customer_id,
    CASE WHEN v_role = 'customer' THEN NULL ELSE v_uid END,
    'SUBMITTED',
    v_clean_draft_id,
    NULLIF(TRIM(COALESCE(p_notes, '')), ''),
    p_client_created_at,
    v_request_hash,
    1,
    v_payable_p,
    v_payable_p,
    (v_quote ->> 'taxable_paise')::BIGINT,
    (v_quote ->> 'total_tax_paise')::BIGINT,
    (v_quote ->> 'cgst_paise')::BIGINT,
    (v_quote ->> 'sgst_paise')::BIGINT,
    (v_quote ->> 'igst_paise')::BIGINT,
    (v_quote ->> 'round_off_paise')::BIGINT,
    v_quote ->> 'tax_regime',
    (v_quote ->> 'business_date')::DATE,
    v_quote
  )
  RETURNING id INTO v_order_id;

  FOR v_line IN SELECT * FROM jsonb_array_elements(v_quote -> 'lines') LOOP
    INSERT INTO order_line_items (
      order_id,
      variant_id,
      qty,
      mrp_snapshot,
      std_discount_rate_snapshot,
      additional_discount_rate,
      gst_rate_pct_snapshot,
      hsn_code_snapshot,
      unit_snapshot,
      variant_name_snapshot,
      brand_name_snapshot,
      series_name_snapshot,
      line_taxable_paise,
      line_tax_paise,
      line_cgst_paise,
      line_sgst_paise,
      line_igst_paise,
      line_total_paise
    )
    VALUES (
      v_order_id,
      (v_line ->> 'variant_id')::UUID,
      (v_line ->> 'qty')::INT,
      (v_line ->> 'mrp_snapshot')::NUMERIC,
      (v_line ->> 'std_discount_rate_snapshot')::NUMERIC,
      0,
      (v_line ->> 'gst_rate_pct')::NUMERIC,
      v_line ->> 'hsn_code',
      v_line ->> 'unit',
      v_line ->> 'variant_name',
      v_line ->> 'brand_name',
      v_line ->> 'series_name',
      (v_line ->> 'line_taxable_paise')::BIGINT,
      (v_line ->> 'line_tax_paise')::BIGINT,
      (v_line ->> 'line_cgst_paise')::BIGINT,
      (v_line ->> 'line_sgst_paise')::BIGINT,
      (v_line ->> 'line_igst_paise')::BIGINT,
      (v_line ->> 'line_total_paise')::BIGINT
    );
  END LOOP;

  INSERT INTO order_price_revisions (
    order_id,
    revision_no,
    revision_type,
    pricing_as_of,
    business_date,
    seller_state_code,
    buyer_state_code,
    tax_regime,
    round_off_enabled,
    order_discount_pct,
    subtotal_paise,
    taxable_paise,
    cgst_paise,
    sgst_paise,
    igst_paise,
    total_tax_paise,
    round_off_paise,
    payable_paise,
    snapshot_json,
    created_by
  )
  VALUES (
    v_order_id,
    1,
    'ACCEPTED',
    v_as_of,
    (v_quote ->> 'business_date')::DATE,
    v_quote ->> 'seller_state_code',
    v_quote ->> 'buyer_state_code',
    v_quote ->> 'tax_regime',
    (v_quote ->> 'round_off_enabled')::BOOLEAN,
    0,
    (v_quote ->> 'taxable_paise')::BIGINT,
    (v_quote ->> 'taxable_paise')::BIGINT,
    (v_quote ->> 'cgst_paise')::BIGINT,
    (v_quote ->> 'sgst_paise')::BIGINT,
    (v_quote ->> 'igst_paise')::BIGINT,
    (v_quote ->> 'total_tax_paise')::BIGINT,
    (v_quote ->> 'round_off_paise')::BIGINT,
    v_payable_p,
    v_quote,
    v_uid
  );

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid,
    'ORDER_ACCEPTED',
    'order',
    v_order_id::TEXT,
    jsonb_build_object(
      'customer_id', p_customer_id,
      'payable_paise', v_payable_p,
      'revision_no', 1,
      'local_draft_id', v_clean_draft_id
    )
  );

  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'status', 'SUBMITTED',
    'deduplicated', FALSE,
    'current_price_revision', 1,
    'payable_paise', v_payable_p,
    'taxable_paise', (v_quote ->> 'taxable_paise')::BIGINT,
    'total_tax_paise', (v_quote ->> 'total_tax_paise')::BIGINT,
    'round_off_paise', (v_quote ->> 'round_off_paise')::BIGINT,
    'tax_regime', v_quote ->> 'tax_regime',
    'business_date', v_quote ->> 'business_date'
  );
END;
$$;

-- Preserve 4-arg wrapper compatibility without ambiguous overloads
DROP FUNCTION IF EXISTS submit_order_atomic(UUID, JSONB, TEXT, TEXT);
REVOKE ALL ON FUNCTION submit_order_atomic(UUID, JSONB, TEXT, TEXT, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION submit_order_atomic(UUID, JSONB, TEXT, TEXT, TIMESTAMPTZ) TO authenticated;

-- ── 8. Atomic apply_discounts_atomic with Revision Check & Credit Recheck (F08, F09) ──

DROP FUNCTION IF EXISTS apply_discounts_atomic(UUID, BOOLEAN, NUMERIC, JSONB);
CREATE OR REPLACE FUNCTION apply_discounts_atomic(
  p_order_id           UUID,
  p_use_order_flat     BOOLEAN,
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts     JSONB DEFAULT '[]'::JSONB,
  p_expected_revision  INT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid              UUID := auth.uid();
  v_order            RECORD;
  v_customer         RECORD;
  v_settings_count   INT := 0;
  v_settings         RECORD;
  v_max_disc         NUMERIC(5,2);
  v_allow_stack      BOOLEAN;
  v_require_chit     BOOLEAN;
  v_enforce_credit   BOOLEAN;
  v_line_count       INT := 0;
  v_entry            JSONB;
  v_line_id          UUID;
  v_rate             NUMERIC(5,2);
  v_line_map         JSONB := '{}'::JSONB;
  v_updated_rows     INT := 0;
  v_old_payable_p    BIGINT;
  v_new_payable_p    BIGINT;
  v_exposure_p       BIGINT;
  v_limit_p          BIGINT;
  v_quote            JSONB;
  v_next_rev         INT;
  v_as_of            TIMESTAMPTZ := NOW();
  v_qline            JSONB;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%). Cannot apply discounts.', v_settings_count;
  END IF;

  SELECT
    max_accountant_discount_pct,
    allow_discount_stacking,
    require_chit_before_invoice,
    enforce_credit_limit
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.max_accountant_discount_pct IS NULL
     OR v_settings.max_accountant_discount_pct < 0
     OR v_settings.max_accountant_discount_pct > 100
     OR v_settings.allow_discount_stacking IS NULL
     OR v_settings.require_chit_before_invoice IS NULL
     OR v_settings.enforce_credit_limit IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete or invalid. Cannot apply discounts.';
  END IF;

  v_max_disc       := v_settings.max_accountant_discount_pct;
  v_allow_stack    := v_settings.allow_discount_stacking;
  v_require_chit   := v_settings.require_chit_before_invoice;
  v_enforce_credit := v_settings.enforce_credit_limit;

  SELECT id, customer_id, status::TEXT AS status, current_price_revision, payable_paise
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF p_expected_revision IS NOT NULL AND v_order.current_price_revision <> p_expected_revision THEN
    RAISE EXCEPTION 'Conflict: order was modified by another user (expected revision %, current %).',
      p_expected_revision, v_order.current_price_revision;
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER', 'DRAFT') THEN
    RAISE EXCEPTION 'Cannot apply discounts to order in status %', v_order.status;
  END IF;

  IF v_require_chit AND v_order.status = 'SUBMITTED' THEN
    RAISE EXCEPTION 'Warehouse chit is required before applying discounts';
  END IF;

  SELECT id, credit_limit, is_unlimited_credit
  INTO v_customer
  FROM customers
  WHERE id = v_order.customer_id
  FOR UPDATE;

  SELECT COUNT(*)::INT INTO v_line_count
  FROM order_line_items
  WHERE order_id = p_order_id;

  IF v_line_count = 0 THEN
    RAISE EXCEPTION 'Cannot discount an empty order';
  END IF;

  IF p_use_order_flat THEN
    IF p_order_discount_pct < 0 OR p_order_discount_pct > v_max_disc THEN
      RAISE EXCEPTION 'Order discount exceeds configured limit of % %%', v_max_disc;
    END IF;

    IF NOT v_allow_stack THEN
      UPDATE order_line_items
      SET additional_discount_rate = 0
      WHERE order_id = p_order_id;
    END IF;

    v_quote := compute_order_quote_internal(
      v_order.customer_id,
      '[]'::JSONB,
      v_as_of,
      p_order_discount_pct,
      '{}'::JSONB,
      TRUE,
      p_order_id,
      FALSE
    );

    UPDATE orders
    SET
      order_discount_pct = p_order_discount_pct,
      status = 'DISCOUNTED',
      discounted_at = v_as_of
    WHERE id = p_order_id;
  ELSE
    FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_discounts, '[]'::JSONB)) LOOP
      v_line_id := (v_entry ->> 'id')::UUID;
      v_rate := COALESCE((v_entry ->> 'rate')::NUMERIC, 0);
      IF v_line_id IS NULL THEN
        RAISE EXCEPTION 'Invalid line id in discount payload';
      END IF;
      IF v_rate < 0 OR v_rate > v_max_disc THEN
        RAISE EXCEPTION 'Line discount exceeds configured limit of % %%', v_max_disc;
      END IF;
      UPDATE order_line_items
      SET additional_discount_rate = v_rate
      WHERE id = v_line_id AND order_id = p_order_id;
      GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
      IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'Line item % does not belong to order %', v_line_id, p_order_id;
      END IF;
      v_line_map := v_line_map || jsonb_build_object(v_line_id::TEXT, v_rate);
    END LOOP;

    v_quote := compute_order_quote_internal(
      v_order.customer_id,
      '[]'::JSONB,
      v_as_of,
      0,
      v_line_map,
      TRUE,
      p_order_id,
      FALSE
    );

    UPDATE orders
    SET
      order_discount_pct = NULL,
      status = 'DISCOUNTED',
      discounted_at = v_as_of
    WHERE id = p_order_id;
  END IF;

  v_old_payable_p := COALESCE(v_order.payable_paise, 0);
  v_new_payable_p := (v_quote ->> 'payable_paise')::BIGINT;

  -- Recheck credit exposure if removing/lowering a discount increases payable amount (F07, F09)
  IF v_enforce_credit AND NOT COALESCE(v_customer.is_unlimited_credit, FALSE) AND v_new_payable_p > v_old_payable_p THEN
    v_exposure_p := compute_dealer_exposure_paise(v_order.customer_id) - v_old_payable_p;
    v_limit_p := ROUND(COALESCE(v_customer.credit_limit, 0) * 100)::BIGINT;
    IF (v_exposure_p + v_new_payable_p) > v_limit_p THEN
      RAISE EXCEPTION 'Credit limit exceeded after discount change: new exposure (%) > limit (%)',
        ROUND((v_exposure_p + v_new_payable_p) / 100.0, 2), COALESCE(v_customer.credit_limit, 0);
    END IF;
  END IF;

  v_next_rev := v_order.current_price_revision + 1;

  UPDATE orders
  SET
    current_price_revision = v_next_rev,
    payable_paise = v_new_payable_p,
    taxable_paise = (v_quote ->> 'taxable_paise')::BIGINT,
    total_tax_paise = (v_quote ->> 'total_tax_paise')::BIGINT,
    cgst_paise = (v_quote ->> 'cgst_paise')::BIGINT,
    sgst_paise = (v_quote ->> 'sgst_paise')::BIGINT,
    igst_paise = (v_quote ->> 'igst_paise')::BIGINT,
    round_off_paise = (v_quote ->> 'round_off_paise')::BIGINT,
    tax_regime = v_quote ->> 'tax_regime',
    business_date = (v_quote ->> 'business_date')::DATE
  WHERE id = p_order_id;

  FOR v_qline IN SELECT * FROM jsonb_array_elements(v_quote -> 'lines') LOOP
    UPDATE order_line_items
    SET
      line_taxable_paise = (v_qline ->> 'line_taxable_paise')::BIGINT,
      line_tax_paise = (v_qline ->> 'line_tax_paise')::BIGINT,
      line_cgst_paise = (v_qline ->> 'line_cgst_paise')::BIGINT,
      line_sgst_paise = (v_qline ->> 'line_sgst_paise')::BIGINT,
      line_igst_paise = (v_qline ->> 'line_igst_paise')::BIGINT,
      line_total_paise = (v_qline ->> 'line_total_paise')::BIGINT
    WHERE id = (v_qline ->> 'line_id')::UUID AND order_id = p_order_id;
  END LOOP;

  INSERT INTO order_price_revisions (
    order_id,
    revision_no,
    revision_type,
    pricing_as_of,
    business_date,
    seller_state_code,
    buyer_state_code,
    tax_regime,
    round_off_enabled,
    order_discount_pct,
    subtotal_paise,
    taxable_paise,
    cgst_paise,
    sgst_paise,
    igst_paise,
    total_tax_paise,
    round_off_paise,
    payable_paise,
    snapshot_json,
    created_by
  )
  VALUES (
    p_order_id,
    v_next_rev,
    'DISCOUNTED',
    v_as_of,
    (v_quote ->> 'business_date')::DATE,
    v_quote ->> 'seller_state_code',
    v_quote ->> 'buyer_state_code',
    v_quote ->> 'tax_regime',
    (v_quote ->> 'round_off_enabled')::BOOLEAN,
    CASE WHEN p_use_order_flat THEN p_order_discount_pct ELSE 0 END,
    (v_quote ->> 'taxable_paise')::BIGINT,
    (v_quote ->> 'taxable_paise')::BIGINT,
    (v_quote ->> 'cgst_paise')::BIGINT,
    (v_quote ->> 'sgst_paise')::BIGINT,
    (v_quote ->> 'igst_paise')::BIGINT,
    (v_quote ->> 'total_tax_paise')::BIGINT,
    (v_quote ->> 'round_off_paise')::BIGINT,
    v_new_payable_p,
    v_quote,
    v_uid
  );

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid,
    'ORDER_DISCOUNT_UPDATED',
    'order',
    p_order_id::TEXT,
    jsonb_build_object(
      'revision_no', v_next_rev,
      'payable_paise', v_new_payable_p,
      'use_order_flat', p_use_order_flat
    )
  );

  RETURN jsonb_build_object(
    'order_id', p_order_id,
    'current_price_revision', v_next_rev,
    'payable_paise', v_new_payable_p,
    'taxable_paise', (v_quote ->> 'taxable_paise')::BIGINT,
    'total_tax_paise', (v_quote ->> 'total_tax_paise')::BIGINT,
    'cgst_paise', (v_quote ->> 'cgst_paise')::BIGINT,
    'sgst_paise', (v_quote ->> 'sgst_paise')::BIGINT,
    'igst_paise', (v_quote ->> 'igst_paise')::BIGINT,
    'round_off_paise', (v_quote ->> 'round_off_paise')::BIGINT
  );
END;
$$;

REVOKE ALL ON FUNCTION apply_discounts_atomic(UUID, BOOLEAN, NUMERIC, JSONB, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION apply_discounts_atomic(UUID, BOOLEAN, NUMERIC, JSONB, INT) TO authenticated;

-- ── 9. Align get_dashboard_summary with Authoritative Payable Paise (F01, F04) ──

CREATE OR REPLACE FUNCTION get_dashboard_summary()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_submitted_count     INT := 0;
  v_chit_count          INT := 0;
  v_discounted_count    INT := 0;
  v_invoiced_orders     INT := 0;
  v_unpaid_invoices     INT := 0;
  v_total_revenue       NUMERIC(16,2) := 0;
  v_active_customers    INT := 0;
  v_pending_approvals   INT := 0;
  v_recent_orders       JSONB := '[]'::JSONB;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: admin or accountant access required';
  END IF;

  WITH order_totals AS (
    SELECT
      o.id,
      o.status::TEXT AS status,
      o.payment_status,
      o.created_at,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(
        (o.payable_paise / 100.0)::NUMERIC(14,2),
        COALESCE(SUM(
          li.mrp_snapshot
          * (1 - li.std_discount_rate_snapshot / 100.0)
          * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0)
          * li.qty
          * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
          * (1 + COALESCE(li.gst_rate_pct_snapshot, v.gst_rate_pct, 18.0) / 100.0)
        ), 0)::NUMERIC(14,2)
      ) AS approx_total
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    LEFT JOIN variants v ON v.id = li.variant_id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, o.status, o.payment_status, o.created_at, c.name, o.payable_paise
  )
  SELECT
    COUNT(*) FILTER (WHERE status = 'SUBMITTED')::INT,
    COUNT(*) FILTER (WHERE status = 'CHIT_GENERATED')::INT,
    COUNT(*) FILTER (WHERE status = 'DISCOUNTED')::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER'))::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER') AND payment_status <> 'PAID')::INT,
    COALESCE(SUM(approx_total) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER')), 0)::NUMERIC(16,2)
  INTO
    v_submitted_count,
    v_chit_count,
    v_discounted_count,
    v_invoiced_orders,
    v_unpaid_invoices,
    v_total_revenue
  FROM order_totals;

  SELECT
    COUNT(*) FILTER (WHERE lifecycle_state = 'ACTIVE')::INT,
    COUNT(*) FILTER (WHERE lifecycle_state = 'PENDING' AND COALESCE(review_required, FALSE) = FALSE)::INT
  INTO v_active_customers, v_pending_approvals
  FROM customers;

  IF is_admin() THEN
    v_pending_approvals := v_pending_approvals + (
      SELECT COUNT(*)::INT FROM profiles WHERE lifecycle_state = 'PENDING'
    );
  END IF;

  SELECT COALESCE(jsonb_agg(row_to_json(r)), '[]'::JSONB)
  INTO v_recent_orders
  FROM (
    SELECT
      o.id,
      o.status::TEXT AS status,
      o.created_at,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(
        (o.payable_paise / 100.0)::NUMERIC(14,2),
        0::NUMERIC(14,2)
      ) AS approx_total
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, o.status, o.created_at, c.name, o.payable_paise
    ORDER BY o.created_at DESC
    LIMIT 10
  ) r;

  RETURN jsonb_build_object(
    'submitted_count', v_submitted_count,
    'chit_count', v_chit_count,
    'discounted_count', v_discounted_count,
    'invoiced_orders', v_invoiced_orders,
    'unpaid_invoices', v_unpaid_invoices,
    'total_revenue', v_total_revenue,
    'active_customers', v_active_customers,
    'pending_approvals', v_pending_approvals,
    'recent_orders', v_recent_orders
  );
END;
$$;
