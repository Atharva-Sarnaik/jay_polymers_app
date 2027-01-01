-- ============================================================
-- 054_category_discount_resolution.sql
-- Category-Level Discounts & LATEST UPDATE WINS Pricing Engine
-- (forward-only migration preserving 001-053):
--   1. Shared monotonic public.pricing_revision_seq so individual
--      product and category discount events share one deterministic
--      server-authoritative ordering independent of device clocks.
--   2. Extend public.discount_rate_history with pricing_revision,
--      is_active, removed_at, removed_by, operation_id, source_kind
--      (backfilled deterministically preserving exact current rates).
--   3. Create public.category_discount_schedule for brand/category
--      standard discounts (history preserved, 0% != removed).
--   4. Single authoritative resolver:
--      resolve_variant_standard_discount(variant_id, as_of)
--      resolve_variant_discount_rate(variant_id, as_of)
--      resolve_discount_preview_for_categories(...)
--   5. Update variants_with_current_discount, discount_schedule,
--      and compute_order_quote_internal to use the shared resolver.
-- ============================================================

BEGIN;

-- ── 1. Shared Monotonic Server-Authoritative Pricing Sequence ─

CREATE SEQUENCE IF NOT EXISTS public.pricing_revision_seq
  AS bigint
  START WITH 1
  INCREMENT BY 1
  NO MAXVALUE
  CACHE 1;

-- ── 2. Extend discount_rate_history Without Losing History ────

ALTER TABLE public.discount_rate_history
  ADD COLUMN IF NOT EXISTS pricing_revision bigint,
  ADD COLUMN IF NOT EXISTS is_active        boolean NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS removed_at       timestamptz,
  ADD COLUMN IF NOT EXISTS removed_by       uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS operation_id     text,
  ADD COLUMN IF NOT EXISTS source_kind      text NOT NULL DEFAULT 'PRODUCT';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'discount_rate_history_source_kind_chk'
      AND conrelid = 'public.discount_rate_history'::regclass
  ) THEN
    ALTER TABLE public.discount_rate_history
      ADD CONSTRAINT discount_rate_history_source_kind_chk
      CHECK (source_kind IN ('PRODUCT', 'BULK'));
  END IF;
END $$;

-- Backfill existing rows deterministically so pre-migration effective prices match 100%.
ALTER TABLE public.discount_rate_history DISABLE TRIGGER catalog_log_write;
ALTER TABLE public.discount_rate_history DISABLE TRIGGER catalog_revision_write;

WITH ordered AS (
  SELECT id,
         ROW_NUMBER() OVER (ORDER BY effective_from ASC, created_at ASC, id ASC) AS seq_pos
  FROM public.discount_rate_history
  WHERE pricing_revision IS NULL
),
offset_base AS (
  SELECT COALESCE(MAX(pricing_revision), 0) AS base_rev
  FROM public.discount_rate_history
)
UPDATE public.discount_rate_history d
SET pricing_revision = o.seq_pos + b.base_rev
FROM ordered o CROSS JOIN offset_base b
WHERE d.id = o.id;

SELECT setval(
  'public.pricing_revision_seq',
  GREATEST(COALESCE((SELECT MAX(pricing_revision) FROM public.discount_rate_history), 0), 1),
  COALESCE((SELECT MAX(pricing_revision) FROM public.discount_rate_history), 0) > 0
);

ALTER TABLE public.discount_rate_history ENABLE TRIGGER catalog_log_write;
ALTER TABLE public.discount_rate_history ENABLE TRIGGER catalog_revision_write;

ALTER TABLE public.discount_rate_history
  ALTER COLUMN pricing_revision SET NOT NULL,
  ALTER COLUMN pricing_revision SET DEFAULT nextval('public.pricing_revision_seq');

CREATE INDEX IF NOT EXISTS idx_discount_rate_variant_rev
  ON public.discount_rate_history (variant_id, is_active, pricing_revision DESC, effective_from DESC, id DESC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_discount_rate_op_id
  ON public.discount_rate_history (set_by, operation_id)
  WHERE operation_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.assign_discount_pricing_revision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- Always assign monotonic server revision on insert; never trust caller value.
    NEW.pricing_revision := nextval('public.pricing_revision_seq');
    RETURN NEW;
  END IF;
  -- Allow soft-deactivation (removal) only through trusted RPCs; keep history immutable.
  IF current_setting('app.trusted_discount_write', TRUE) IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Discount history is immutable; use authorized pricing RPCs';
  END IF;
  IF NEW.rate_pct IS DISTINCT FROM OLD.rate_pct
     OR NEW.pricing_revision IS DISTINCT FROM OLD.pricing_revision
     OR NEW.effective_from IS DISTINCT FROM OLD.effective_from THEN
    RAISE EXCEPTION 'Discount event rate, timestamp, and revision are immutable';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_assign_discount_pricing_revision ON public.discount_rate_history;
CREATE TRIGGER trg_assign_discount_pricing_revision
  BEFORE INSERT OR UPDATE ON public.discount_rate_history
  FOR EACH ROW EXECUTE FUNCTION public.assign_discount_pricing_revision();

-- ── 3. Category Discount Schedule Table ──────────────────────

CREATE TABLE IF NOT EXISTS public.category_discount_schedule (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id      uuid NOT NULL REFERENCES public.catalog_categories(id),
  rate_pct         numeric(5,2) NOT NULL
                   CHECK (rate_pct >= 0 AND rate_pct <= 100 AND rate_pct = ROUND(rate_pct, 2)),
  pricing_revision bigint NOT NULL DEFAULT nextval('public.pricing_revision_seq'),
  effective_from   timestamptz NOT NULL DEFAULT clock_timestamp(),
  expires_at       timestamptz,
  is_active        boolean NOT NULL DEFAULT TRUE,
  removed_at       timestamptz,
  removed_by       uuid REFERENCES auth.users(id),
  operation_id     text,
  set_by           uuid REFERENCES auth.users(id),
  created_at       timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT category_discount_expires_chk
    CHECK (expires_at IS NULL OR expires_at > effective_from)
);

CREATE INDEX IF NOT EXISTS idx_cat_discount_cat_rev
  ON public.category_discount_schedule (category_id, is_active, pricing_revision DESC, effective_from DESC, id DESC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_cat_discount_op_id
  ON public.category_discount_schedule (set_by, operation_id)
  WHERE operation_id IS NOT NULL;

DROP TRIGGER IF EXISTS trg_assign_cat_discount_pricing_revision ON public.category_discount_schedule;
CREATE TRIGGER trg_assign_cat_discount_pricing_revision
  BEFORE INSERT OR UPDATE ON public.category_discount_schedule
  FOR EACH ROW EXECUTE FUNCTION public.assign_discount_pricing_revision();

DROP TRIGGER IF EXISTS catalog_revision_write ON public.category_discount_schedule;
CREATE TRIGGER catalog_revision_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.category_discount_schedule
  FOR EACH STATEMENT EXECUTE FUNCTION public.catalog_bump();

DROP TRIGGER IF EXISTS catalog_log_write ON public.category_discount_schedule;
CREATE TRIGGER catalog_log_write
  AFTER INSERT OR UPDATE OR DELETE ON public.category_discount_schedule
  FOR EACH ROW EXECUTE FUNCTION public.catalog_log();

ALTER TABLE public.category_discount_schedule ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.category_discount_schedule FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.category_discount_schedule TO authenticated;

DROP POLICY IF EXISTS category_discount_select_staff ON public.category_discount_schedule;
CREATE POLICY category_discount_select_staff ON public.category_discount_schedule
  FOR SELECT TO authenticated
  USING (public.is_active_user() AND (public.is_admin() OR public.is_accountant()));

-- ── 4. Single Authoritative Standard Discount Resolver ───────
-- Policy: LATEST APPLICABLE UPDATE WINS (highest pricing_revision).
-- Note: Visibility (is_published) is kept separate from pricing activation.
--       Archived categories (archived_at IS NOT NULL) are excluded.
-- Internal functions carry NO customer UI masking (for authoritative quotes
-- and server RPCs). Public wrappers mask discount % and internal source metadata
-- according to caller role and app_settings.customer_show_discounts.

CREATE OR REPLACE FUNCTION public._resolve_variant_standard_discount_internal(
  p_variant_id uuid,
  p_as_of      timestamptz DEFAULT statement_timestamp()
)
RETURNS TABLE(
  rate_pct         numeric(5,2),
  source_type      text,
  source_id        uuid,
  source_name      text,
  pricing_revision bigint,
  effective_from   timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH var_brand AS (
    SELECT s.brand_id
    FROM public.variants v
    JOIN public.series s ON s.id = v.series_id
    WHERE v.id = p_variant_id
  ),
  candidates AS (
    SELECT
      d.rate_pct::numeric(5,2) AS rate_pct,
      d.source_kind::text AS source_type,
      d.id AS source_id,
      CASE WHEN d.source_kind = 'BULK' THEN 'Bulk Product Discount' ELSE 'Individual Product' END AS source_name,
      d.pricing_revision,
      d.effective_from
    FROM public.discount_rate_history d
    WHERE d.variant_id = p_variant_id
      AND d.is_active IS TRUE
      AND d.effective_from <= p_as_of

    UNION ALL

    SELECT
      cd.rate_pct::numeric(5,2) AS rate_pct,
      CASE WHEN c.system_key = 'ALL' THEN 'BRAND_ALL' ELSE 'CATEGORY' END AS source_type,
      c.id AS source_id,
      c.name AS source_name,
      cd.pricing_revision,
      cd.effective_from
    FROM var_brand vb
    JOIN public.catalog_categories c
      ON c.brand_id = vb.brand_id
     AND c.archived_at IS NULL
    JOIN public.category_discount_schedule cd
      ON cd.category_id = c.id
     AND cd.is_active IS TRUE
     AND cd.effective_from <= p_as_of
     AND (cd.expires_at IS NULL OR cd.expires_at > p_as_of)
    WHERE c.system_key = 'ALL'
       OR EXISTS (
         SELECT 1 FROM public.catalog_category_products cp
         WHERE cp.category_id = c.id
           AND cp.variant_id = p_variant_id
       )
  )
  SELECT c.rate_pct, c.source_type, c.source_id, c.source_name, c.pricing_revision, c.effective_from
  FROM candidates c
  ORDER BY c.pricing_revision DESC, c.effective_from DESC, c.source_id DESC
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public._resolve_variant_standard_discount_internal(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._resolve_variant_discount_rate_internal(
  p_variant_id uuid,
  p_as_of      timestamptz DEFAULT statement_timestamp()
)
RETURNS numeric(5,2)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT r.rate_pct FROM public._resolve_variant_standard_discount_internal(p_variant_id, p_as_of) r),
    0::numeric(5,2)
  );
$$;

REVOKE ALL ON FUNCTION public._resolve_variant_discount_rate_internal(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.resolve_variant_standard_discount(
  p_variant_id uuid,
  p_as_of      timestamptz DEFAULT statement_timestamp()
)
RETURNS TABLE(
  rate_pct         numeric(5,2),
  source_type      text,
  source_id        uuid,
  source_name      text,
  pricing_revision bigint,
  effective_from   timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    CASE
      WHEN public.get_my_role() = 'customer'
           AND NOT COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE)
        THEN 0::numeric(5,2)
      ELSE c.rate_pct
    END AS rate_pct,
    CASE
      WHEN public.is_admin() OR public.is_accountant() THEN c.source_type
      ELSE 'STANDARD'::text
    END AS source_type,
    CASE
      WHEN public.is_admin() OR public.is_accountant() THEN c.source_id
      ELSE NULL::uuid
    END AS source_id,
    CASE
      WHEN public.is_admin() OR public.is_accountant() THEN c.source_name
      ELSE 'Standard'::text
    END AS source_name,
    CASE
      WHEN public.is_admin() OR public.is_accountant() THEN c.pricing_revision
      ELSE 0::bigint
    END AS pricing_revision,
    c.effective_from
  FROM public._resolve_variant_standard_discount_internal(p_variant_id, p_as_of) c
  WHERE COALESCE(public.is_active_user(), FALSE);
$$;

REVOKE ALL ON FUNCTION public.resolve_variant_standard_discount(uuid, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_variant_standard_discount(uuid, timestamptz) TO authenticated;

CREATE OR REPLACE FUNCTION public.resolve_variant_discount_rate(
  p_variant_id uuid,
  p_as_of      timestamptz DEFAULT statement_timestamp()
)
RETURNS numeric(5,2)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN NOT COALESCE(public.is_active_user(), FALSE) THEN 0::numeric(5,2)
    WHEN public.get_my_role() = 'customer'
         AND NOT COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE)
      THEN 0::numeric(5,2)
    ELSE public._resolve_variant_discount_rate_internal(p_variant_id, p_as_of)
  END;
$$;

REVOKE ALL ON FUNCTION public.resolve_variant_discount_rate(uuid, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_variant_discount_rate(uuid, timestamptz) TO authenticated;

-- Preview helper for hypothetical brand + categories (+ optional existing variant / individual rate).
CREATE OR REPLACE FUNCTION public.resolve_discount_preview_for_categories(
  p_brand_id        uuid,
  p_category_ids    uuid[] DEFAULT '{}'::uuid[],
  p_variant_id      uuid DEFAULT NULL,
  p_individual_rate numeric DEFAULT NULL,
  p_as_of           timestamptz DEFAULT statement_timestamp()
)
RETURNS TABLE(
  rate_pct         numeric(5,2),
  source_type      text,
  source_id        uuid,
  source_name      text,
  pricing_revision bigint,
  effective_from   timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH candidates AS (
    -- Hypothetical brand-new individual discount (explicitly supplied, NOT blank)
    SELECT
      p_individual_rate::numeric(5,2) AS rate_pct,
      'PRODUCT'::text AS source_type,
      NULL::uuid AS source_id,
      'Individual Product (New)'::text AS source_name,
      9223372036854775807::bigint AS pricing_revision,
      p_as_of AS effective_from
    WHERE p_individual_rate IS NOT NULL

    UNION ALL

    -- Existing individual discount history (preserved across edits and moves)
    SELECT
      d.rate_pct::numeric(5,2),
      d.source_kind::text,
      d.id,
      CASE WHEN d.source_kind = 'BULK' THEN 'Bulk Product Discount' ELSE 'Individual Product' END,
      d.pricing_revision,
      d.effective_from
    FROM public.discount_rate_history d
    WHERE p_variant_id IS NOT NULL
      AND p_individual_rate IS NULL
      AND d.variant_id = p_variant_id
      AND d.is_active IS TRUE
      AND d.effective_from <= p_as_of

    UNION ALL

    -- Destination brand's ALL + selected categories (only active non-archived)
    SELECT
      cd.rate_pct::numeric(5,2),
      CASE WHEN c.system_key = 'ALL' THEN 'BRAND_ALL' ELSE 'CATEGORY' END,
      c.id,
      c.name,
      cd.pricing_revision,
      cd.effective_from
    FROM public.catalog_categories c
    JOIN public.category_discount_schedule cd
      ON cd.category_id = c.id
     AND cd.is_active IS TRUE
     AND cd.effective_from <= p_as_of
     AND (cd.expires_at IS NULL OR cd.expires_at > p_as_of)
    WHERE c.brand_id = p_brand_id
      AND c.archived_at IS NULL
      AND (c.system_key = 'ALL' OR c.id = ANY(COALESCE(p_category_ids, '{}'::uuid[])))
  )
  SELECT c.rate_pct, c.source_type, c.source_id, c.source_name, c.pricing_revision, c.effective_from
  FROM candidates c
  ORDER BY c.pricing_revision DESC, c.effective_from DESC, c.source_id DESC NULLS FIRST
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public.resolve_discount_preview_for_categories(uuid, uuid[], uuid, numeric, timestamptz) FROM PUBLIC, anon, authenticated;

-- ── 5. Update variants_with_current_discount View (preserving 045 columns) ──

CREATE OR REPLACE VIEW public.variants_with_current_discount AS
SELECT
  v.id,
  v.series_id,
  v.name,
  v.mrp,
  v.std_pkg_qty,
  v.box_pkg_qty,
  v.hsn_code,
  v.is_active,
  v.created_at,
  CASE
    WHEN NOT public.is_active_user() THEN 0::NUMERIC(5,2)
    WHEN public.get_my_role() = 'customer'
         AND NOT COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE)
      THEN 0::NUMERIC(5,2)
    ELSE public.resolve_variant_discount_rate(v.id, statement_timestamp())::NUMERIC(5,2)
  END AS current_discount_rate,
  v.gst_rate_pct,
  v.sku,
  COALESCE(NULLIF(TRIM(v.image_url), ''), NULLIF(TRIM(s.hero_image_url), '')) AS image_url,
  v.tally_unit
FROM public.variants v
LEFT JOIN public.series s ON s.id = v.series_id
WHERE public.is_active_user();

GRANT SELECT ON public.variants_with_current_discount TO authenticated;

-- ── 6. Update discount_schedule View (preserving existing columns + new metadata) ──

DROP VIEW IF EXISTS public.discount_schedule;
CREATE VIEW public.discount_schedule WITH (security_invoker = true) AS
SELECT
  d.id,
  d.variant_id,
  d.rate_pct,
  d.effective_from,
  d.set_by,
  d.created_at,
  CASE
    WHEN d.is_active IS NOT TRUE THEN 'Removed'
    WHEN d.effective_from > statement_timestamp() THEN 'Scheduled'
    WHEN EXISTS (
      SELECT 1 FROM public.resolve_variant_standard_discount(d.variant_id, statement_timestamp()) r
      WHERE r.source_type IN ('PRODUCT', 'BULK') AND r.source_id = d.id
    ) THEN 'Current'
    WHEN EXISTS (
      SELECT 1 FROM public.resolve_variant_standard_discount(d.variant_id, statement_timestamp()) r
      WHERE r.pricing_revision > d.pricing_revision
    ) THEN 'Superseded'
    ELSE 'Previous'
  END AS rate_state,
  d.pricing_revision,
  d.is_active,
  d.removed_at,
  d.removed_by,
  d.source_kind
FROM public.discount_rate_history d;

GRANT SELECT ON public.discount_schedule TO authenticated;

-- ── 7. Update compute_order_quote_internal to Use Shared Resolver ──

CREATE OR REPLACE FUNCTION public.compute_order_quote_internal(
  p_customer_id        UUID,
  p_items              JSONB,
  p_as_of              TIMESTAMPTZ DEFAULT NOW(),
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts     JSONB DEFAULT '{}'::JSONB,
  p_use_existing_snaps BOOLEAN DEFAULT FALSE,
  p_order_id           UUID DEFAULT NULL,
  p_require_known_tax  BOOLEAN DEFAULT FALSE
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
  v_raw_item          JSONB;
  v_raw_vid_txt       TEXT;
  v_raw_qty_txt       TEXT;
  v_raw_qty_num       NUMERIC;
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
    allow_discount_stacking,
    tax_rounding_mode
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.default_gst_rate_pct IS NULL
     OR v_settings.round_off_enabled IS NULL
     OR v_settings.enforce_pkg_multiples IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete.';
  END IF;

  IF COALESCE(v_settings.tax_rounding_mode, 'LINE_SUM') <> 'LINE_SUM' THEN
    RAISE EXCEPTION 'Unsupported tax_rounding_mode: %', v_settings.tax_rounding_mode;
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
    RAISE EXCEPTION 'AMBIGUOUS_SUPPLY_STATE: %', v_regime_info ->> 'reason';
  END IF;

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

      IF v_tax_regime = 'INTERSTATE' THEN
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
        v_line_igst_p := v_line_tax_p;
      ELSIF v_tax_regime = 'LOCAL' THEN
        v_line_cgst_p := v_line_tax_p / 2;
        v_line_sgst_p := v_line_tax_p - v_line_cgst_p;
        v_line_igst_p := 0;
      ELSE
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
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
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
      RAISE EXCEPTION 'Order must contain at least one item';
    END IF;

    FOR v_raw_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
      IF jsonb_typeof(v_raw_item) <> 'object' THEN
        RAISE EXCEPTION 'Invalid item shape';
      END IF;
      v_raw_vid_txt := NULLIF(TRIM(COALESCE(v_raw_item ->> 'variant_id', '')), '');
      v_raw_qty_txt := NULLIF(TRIM(COALESCE(v_raw_item ->> 'qty', '')), '');
      IF v_raw_vid_txt IS NULL OR v_raw_qty_txt IS NULL THEN
        RAISE EXCEPTION 'Invalid item: variant_id and qty are required';
      END IF;
      v_variant_id := v_raw_vid_txt::UUID;
      v_raw_qty_num := v_raw_qty_txt::NUMERIC;
      IF v_raw_qty_num <= 0 OR v_raw_qty_num <> TRUNC(v_raw_qty_num) OR v_raw_qty_num > 1000000 THEN
        RAISE EXCEPTION 'Invalid quantity % for variant %: must be a positive integer', v_raw_qty_txt, v_variant_id;
      END IF;
    END LOOP;

    SELECT jsonb_agg(
      jsonb_build_object('variant_id', agg.variant_id, 'qty', agg.total_qty)
      ORDER BY agg.variant_id
    )
    INTO v_agg_items
    FROM (
      SELECT
        (elem ->> 'variant_id')::UUID AS variant_id,
        SUM((elem ->> 'qty')::BIGINT)::BIGINT AS total_qty
      FROM jsonb_array_elements(p_items) AS elem
      GROUP BY (elem ->> 'variant_id')::UUID
    ) agg;

    FOR v_item IN SELECT * FROM jsonb_array_elements(v_agg_items) LOOP
      v_variant_id := (v_item ->> 'variant_id')::UUID;
      IF (v_item ->> 'qty')::BIGINT > 1000000 THEN
        RAISE EXCEPTION 'Aggregated quantity exceeds maximum limit for variant %', v_variant_id;
      END IF;
      v_qty := (v_item ->> 'qty')::INT;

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

      -- Single authoritative LATEST-UPDATE-WINS standard discount resolution (unmasked for real billing)
      v_std_disc := public._resolve_variant_discount_rate_internal(v_variant_id, p_as_of);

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

      IF v_tax_regime = 'INTERSTATE' THEN
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
        v_line_igst_p := v_line_tax_p;
      ELSIF v_tax_regime = 'LOCAL' THEN
        v_line_cgst_p := v_line_tax_p / 2;
        v_line_sgst_p := v_line_tax_p - v_line_cgst_p;
        v_line_igst_p := 0;
      ELSE
        v_line_cgst_p := 0;
        v_line_sgst_p := 0;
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

REVOKE ALL ON FUNCTION public.compute_order_quote_internal(UUID, JSONB, TIMESTAMPTZ, NUMERIC, JSONB, BOOLEAN, UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
