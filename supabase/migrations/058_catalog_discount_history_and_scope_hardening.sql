-- ============================================================
-- 058_catalog_discount_history_and_scope_hardening.sql
-- Forward-only hardening migration preserving 001-057:
--   Issue 1: Historical bulk discount provenance recovery &
--            protection against destructive removal.
--            - Adds source_provenance, preview_id, and legacy
--              classification audit columns to discount_rate_history.
--            - Backfills VERIFIED_BULK strictly from deterministic
--              catalog_audit.preview_id -> catalog_previews
--              (kind='discount', published_at IS NOT NULL, target match).
--            - Backfills VERIFIED_PRODUCT strictly from rows with
--              operation_id IS NOT NULL (set_variant_individual_discount).
--            - Marks all remaining historical rows AMBIGUOUS_LEGACY
--              so remove_variant_individual_discount NEVER deactivates
--              an ambiguous legacy row or VERIFIED_BULK row.
--            - Tags all future publish_catalog / set_variant_individual_discount /
--              save_catalog_variant writes with explicit provenance.
--            - Adds read-only diagnose_legacy_discounts() and
--              admin-only audited classify_legacy_discount_row().
--   Issue 2: Fail-closed canonical bulk pricing scope validation.
--            - Rejects blank/whitespace/null/malformed category_id,
--              conflicting category + category_id, invalid/archived
--              brands/series/categories/variants, and cross-brand
--              series or category filters.
--            - Shared by catalog_scope, _validate_catalog_scope,
--              catalog_count, preview_catalog, and publish_catalog.
-- ============================================================

BEGIN;

-- ── ISSUE 1: Discount Provenance Schema & Safe Backfill ──────

ALTER TABLE public.discount_rate_history
  ADD COLUMN IF NOT EXISTS source_provenance          text,
  ADD COLUMN IF NOT EXISTS preview_id                 uuid REFERENCES public.catalog_previews(id),
  ADD COLUMN IF NOT EXISTS legacy_classified_at       timestamptz,
  ADD COLUMN IF NOT EXISTS legacy_classified_by       uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS legacy_classification_note text;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'discount_rate_history_provenance_chk'
      AND conrelid = 'public.discount_rate_history'::regclass
  ) THEN
    ALTER TABLE public.discount_rate_history
      ADD CONSTRAINT discount_rate_history_provenance_chk
      CHECK (source_provenance IN ('VERIFIED_BULK', 'VERIFIED_PRODUCT', 'AMBIGUOUS_LEGACY'));
  END IF;
END $$;

-- Update immutability trigger to protect preview_id and allow audited classification
-- only through trusted RPCs.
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
    IF TG_TABLE_NAME = 'discount_rate_history' THEN
      IF NEW.source_provenance IS NULL THEN
        NEW.source_provenance := CASE
          WHEN NEW.source_kind = 'BULK' THEN 'VERIFIED_BULK'
          ELSE 'AMBIGUOUS_LEGACY'
        END;
      END IF;
    END IF;
    RETURN NEW;
  END IF;
  -- Allow soft-deactivation / audited legacy classification only through trusted RPCs.
  IF current_setting('app.trusted_discount_write', TRUE) IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Discount history is immutable; use authorized pricing RPCs';
  END IF;
  IF NEW.rate_pct IS DISTINCT FROM OLD.rate_pct
     OR NEW.pricing_revision IS DISTINCT FROM OLD.pricing_revision
     OR NEW.effective_from IS DISTINCT FROM OLD.effective_from THEN
    RAISE EXCEPTION 'Discount event rate, timestamp, and revision are immutable';
  END IF;
  IF TG_TABLE_NAME = 'discount_rate_history' THEN
    IF OLD.preview_id IS NOT NULL AND NEW.preview_id IS DISTINCT FROM OLD.preview_id THEN
      RAISE EXCEPTION 'Discount event preview link is immutable';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- Deterministic historical provenance backfill without bumping catalog_revision
-- or altering effective prices, timestamps, or historical active states.
ALTER TABLE public.discount_rate_history DISABLE TRIGGER catalog_log_write;
ALTER TABLE public.discount_rate_history DISABLE TRIGGER catalog_revision_write;
SELECT set_config('app.trusted_discount_write', '1', TRUE);

-- 1) Recover deterministic BULK publications from catalog_audit -> catalog_previews.
--    Never guess from matching rates, timestamps, or actors.
WITH audit_bulk AS (
  SELECT DISTINCT ON (d.id)
         d.id AS discount_id,
         p.id AS preview_id
  FROM public.discount_rate_history d
  JOIN public.catalog_audit a
    ON a.entity = 'discount_rate_history'
   AND a.entity_id = d.id
   AND a.previous IS NULL
   AND a.preview_id IS NOT NULL
  JOIN public.catalog_previews p
    ON p.id = a.preview_id
   AND p.request ->> 'kind' = 'discount'
   AND p.published_at IS NOT NULL
   AND (p.targets IS NULL OR d.variant_id = ANY(p.targets))
  WHERE d.source_provenance IS NULL
  ORDER BY d.id, a.id ASC
)
UPDATE public.discount_rate_history d
   SET source_kind = 'BULK',
       source_provenance = 'VERIFIED_BULK',
       preview_id = ab.preview_id
  FROM audit_bulk ab
 WHERE d.id = ab.discount_id;

-- 2) Preserve rows already explicitly tagged BULK (e.g. written on 057).
UPDATE public.discount_rate_history
   SET source_provenance = 'VERIFIED_BULK'
 WHERE source_provenance IS NULL
   AND source_kind = 'BULK';

-- 3) Recover deterministic individual product updates (only set_variant_individual_discount sets operation_id).
UPDATE public.discount_rate_history
   SET source_provenance = 'VERIFIED_PRODUCT'
 WHERE source_provenance IS NULL
   AND source_kind = 'PRODUCT'
   AND operation_id IS NOT NULL;

-- 4) Fail closed: all remaining historical rows without deterministic provenance
--    are marked AMBIGUOUS_LEGACY so they are preserved and NEVER silently deactivated.
UPDATE public.discount_rate_history
   SET source_provenance = 'AMBIGUOUS_LEGACY'
 WHERE source_provenance IS NULL;

SELECT set_config('app.trusted_discount_write', '0', TRUE);
ALTER TABLE public.discount_rate_history ENABLE TRIGGER catalog_log_write;
ALTER TABLE public.discount_rate_history ENABLE TRIGGER catalog_revision_write;

ALTER TABLE public.discount_rate_history
  ALTER COLUMN source_provenance SET NOT NULL,
  ALTER COLUMN source_provenance SET DEFAULT 'AMBIGUOUS_LEGACY';

CREATE INDEX IF NOT EXISTS idx_discount_rate_provenance
  ON public.discount_rate_history (source_provenance, is_active, variant_id);

-- ── ISSUE 2: Fail-Closed Canonical Scope Validation ──────────

CREATE OR REPLACE FUNCTION public._parse_scope_uuid(
  p_scope      jsonb,
  p_key        text,
  p_allow_null boolean
)
RETURNS uuid
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_type text;
  v_raw  text;
BEGIN
  IF NOT (p_scope ? p_key) THEN
    RETURN NULL;
  END IF;
  v_type := jsonb_typeof(p_scope -> p_key);
  IF v_type = 'null' THEN
    IF p_allow_null THEN
      RETURN NULL;
    END IF;
    RAISE EXCEPTION 'INVALID_SCOPE: "%" cannot be null', p_key;
  END IF;
  IF v_type <> 'string' THEN
    RAISE EXCEPTION 'INVALID_SCOPE: "%" must be a UUID string', p_key;
  END IF;
  v_raw := TRIM(p_scope ->> p_key);
  IF v_raw = '' THEN
    RAISE EXCEPTION 'INVALID_SCOPE: "%" cannot be blank', p_key;
  END IF;
  IF v_raw !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RAISE EXCEPTION 'INVALID_SCOPE: "%" is not a valid UUID', p_key;
  END IF;
  RETURN v_raw::uuid;
END;
$$;
REVOKE ALL ON FUNCTION public._parse_scope_uuid(jsonb, text, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._validate_catalog_scope(p_scope jsonb)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_brand_id   uuid;
  v_series_id  uuid;
  v_variant_id uuid;
  v_cat_id     uuid;
  v_cat_text   text;
  v_cat_type   text;
  v_cat        public.catalog_categories%ROWTYPE;
  v_series     public.series%ROWTYPE;
  v_variant    public.variants%ROWTYPE;
BEGIN
  IF p_scope IS NULL OR jsonb_typeof(p_scope) IS DISTINCT FROM 'object' OR p_scope = '{}'::jsonb THEN
    RAISE EXCEPTION 'INVALID_SCOPE: Explicit catalog scope object required';
  END IF;

  IF p_scope - ARRAY['brand_id', 'series_id', 'variant_id', 'category', 'category_id'] <> '{}'::jsonb THEN
    RAISE EXCEPTION 'INVALID_SCOPE: Unsupported scope field(s)';
  END IF;

  IF (p_scope ? 'category_id') AND (p_scope ? 'category') THEN
    RAISE EXCEPTION 'INVALID_SCOPE: Specify either category_id or category, not both';
  END IF;

  -- Optional filters allow explicit JSON null, but NEVER blank, whitespace, or malformed UUID.
  v_brand_id   := public._parse_scope_uuid(p_scope, 'brand_id', TRUE);
  v_series_id  := public._parse_scope_uuid(p_scope, 'series_id', TRUE);
  v_variant_id := public._parse_scope_uuid(p_scope, 'variant_id', TRUE);
  -- category_id is strictly fail-closed: explicit null, blank, whitespace, or bad UUID are ALL rejected!
  v_cat_id     := public._parse_scope_uuid(p_scope, 'category_id', FALSE);

  IF p_scope ? 'category' THEN
    v_cat_type := jsonb_typeof(p_scope -> 'category');
    IF v_cat_type <> 'string' THEN
      RAISE EXCEPTION 'INVALID_SCOPE: "category" must be All, Pipes, or Fittings';
    END IF;
    v_cat_text := TRIM(p_scope ->> 'category');
    IF v_cat_text = '' OR v_cat_text NOT IN ('All', 'Pipes', 'Fittings') THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Invalid legacy category "%"', v_cat_text;
    END IF;
  END IF;

  IF v_brand_id IS NULL AND v_series_id IS NULL AND v_variant_id IS NULL
     AND v_cat_id IS NULL AND NOT (p_scope ? 'category') THEN
    RAISE EXCEPTION 'INVALID_SCOPE: At least one valid filter is required';
  END IF;

  IF v_brand_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.brands WHERE id = v_brand_id AND archived_at IS NULL) THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Brand not found or archived';
    END IF;
  END IF;

  IF v_series_id IS NOT NULL THEN
    SELECT * INTO v_series FROM public.series WHERE id = v_series_id;
    IF NOT FOUND OR v_series.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Series not found or archived';
    END IF;
    IF v_brand_id IS NOT NULL AND v_series.brand_id IS DISTINCT FROM v_brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_SERIES: Series does not belong to selected brand';
    END IF;
  END IF;

  IF v_variant_id IS NOT NULL THEN
    SELECT * INTO v_variant FROM public.variants WHERE id = v_variant_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Variant not found';
    END IF;
    -- Archived existing variants safely resolve to 0 matching active products in catalog_scope
    -- (preserving the Phase 8 contract: catalog_count returns 0; preview_catalog rejects 0 targets).
    IF v_series_id IS NOT NULL AND v_variant.series_id IS DISTINCT FROM v_series_id THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Variant does not belong to selected series';
    END IF;
    IF v_brand_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.series s WHERE s.id = v_variant.series_id AND s.brand_id = v_brand_id
    ) THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Variant does not belong to selected brand';
    END IF;
  END IF;

  IF v_cat_id IS NOT NULL THEN
    SELECT * INTO v_cat FROM public.catalog_categories WHERE id = v_cat_id;
    IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'INVALID_SCOPE: Category not found or archived';
    END IF;
    IF v_brand_id IS NOT NULL AND v_cat.brand_id IS DISTINCT FROM v_brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category does not belong to selected brand';
    END IF;
    IF v_series_id IS NOT NULL AND v_cat.brand_id IS DISTINCT FROM v_series.brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category does not belong to selected series brand';
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._validate_catalog_scope(jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.catalog_scope(p_scope jsonb)
RETURNS uuid[]
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_brand_id   uuid;
  v_series_id  uuid;
  v_variant_id uuid;
  v_cat_id     uuid;
  v_cat_text   text;
  v_ids        uuid[];
BEGIN
  PERFORM public._validate_catalog_scope(p_scope);

  v_brand_id   := public._parse_scope_uuid(p_scope, 'brand_id', TRUE);
  v_series_id  := public._parse_scope_uuid(p_scope, 'series_id', TRUE);
  v_variant_id := public._parse_scope_uuid(p_scope, 'variant_id', TRUE);
  v_cat_id     := public._parse_scope_uuid(p_scope, 'category_id', FALSE);
  v_cat_text   := CASE WHEN p_scope ? 'category' THEN TRIM(p_scope ->> 'category') ELSE NULL END;

  SELECT COALESCE(array_agg(DISTINCT v.id ORDER BY v.id), '{}'::uuid[])
    INTO v_ids
  FROM public.variants v
  JOIN public.series s ON v.series_id = s.id
  JOIN public.brands b ON b.id = s.brand_id
  WHERE v.is_active
    AND v.archived_at IS NULL
    AND s.archived_at IS NULL
    AND b.archived_at IS NULL
    AND (v_brand_id IS NULL OR s.brand_id = v_brand_id)
    AND (v_series_id IS NULL OR s.id = v_series_id)
    AND (v_variant_id IS NULL OR v.id = v_variant_id)
    AND (
      CASE
        WHEN v_cat_id IS NOT NULL THEN EXISTS (
          SELECT 1 FROM public.catalog_categories cc
          WHERE cc.id = v_cat_id
            AND cc.brand_id = s.brand_id
            AND cc.archived_at IS NULL
            AND (
              cc.system_key = 'ALL'
              OR EXISTS (
                SELECT 1 FROM public.catalog_category_products cp
                WHERE cp.category_id = cc.id AND cp.variant_id = v.id
              )
            )
        )
        WHEN v_cat_text IN ('Pipes', 'Fittings') THEN EXISTS (
          SELECT 1 FROM public.catalog_categories cc
          JOIN public.catalog_category_products cp
            ON cp.category_id = cc.id AND cp.variant_id = v.id
          WHERE cc.brand_id = s.brand_id
            AND cc.archived_at IS NULL
            AND cc.system_key = CASE WHEN v_cat_text = 'Pipes' THEN 'PIPES' ELSE 'FITTINGS' END
        )
        WHEN v_cat_text = 'All' THEN TRUE
        -- When neither category_id nor category key is present, match the validated
        -- brand/series/variant scope (already guaranteed non-empty by _validate_catalog_scope).
        WHEN NOT (p_scope ? 'category_id') AND NOT (p_scope ? 'category') THEN TRUE
        ELSE FALSE
      END
    );

  RETURN v_ids;
END;
$$;
REVOKE ALL ON FUNCTION public.catalog_scope(jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.catalog_count(p_scope jsonb)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_accounts();
  PERFORM public._validate_catalog_scope(p_scope);
  RETURN cardinality(public.catalog_scope(p_scope));
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_catalog(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  kind    text := p_request ->> 'kind';
  scope   jsonb := p_request -> 'scope';
  rev     bigint;
  ids     uuid[];
  token   uuid;
  summary jsonb;
  rate    numeric;
  gst     numeric;
  hsn     text;
BEGIN
  PERFORM public.require_accounts();
  SELECT revision INTO STRICT rev FROM public.catalog_revision FOR SHARE;
  IF kind = 'import' THEN
    IF NOT public.is_admin() OR NULLIF(TRIM(p_request ->> 'file'), '') IS NULL THEN
      RAISE EXCEPTION 'Admin and source required';
    END IF;
    summary := jsonb_build_object('changes', public.catalog_import_rows(p_request -> 'rows', FALSE));
  ELSIF kind IN ('discount', 'tax') THEN
    PERFORM public._validate_catalog_scope(scope);
    ids := public.catalog_scope(scope);
    IF cardinality(ids) = 0 THEN
      RAISE EXCEPTION 'No active variants in selection';
    END IF;
    IF kind = 'discount' THEN
      IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: active admin required for catalog discount changes'
          USING ERRCODE = '42501';
      END IF;
      rate := (p_request ->> 'rate')::numeric;
      IF rate IS NULL OR rate NOT BETWEEN 0 AND 100 OR rate <> ROUND(rate, 2) THEN
        RAISE EXCEPTION 'Invalid rate';
      END IF;
    ELSE
      gst := (p_request ->> 'gst')::numeric;
      hsn := NULLIF(TRIM(p_request ->> 'hsn'), '');
      IF (gst IS NULL AND hsn IS NULL)
         OR (gst IS NOT NULL AND (gst NOT BETWEEN 0 AND 28 OR gst <> ROUND(gst, 2))) THEN
        RAISE EXCEPTION 'Invalid GST or HSN';
      END IF;
    END IF;
    summary := jsonb_build_object('count', cardinality(ids));
  ELSE
    RAISE EXCEPTION 'Unknown change type';
  END IF;
  INSERT INTO public.catalog_previews(actor, revision, request, targets, summary)
  VALUES(auth.uid(), rev, p_request, ids, summary)
  RETURNING id INTO token;
  RETURN summary || jsonb_build_object('token', token, 'revision', rev);
END;
$$;

CREATE OR REPLACE FUNCTION public.publish_catalog(p_token uuid, p_request jsonb)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  plan      public.catalog_previews;
  rev       bigint;
  n         int;
  effective timestamptz;
  changes   jsonb;
BEGIN
  PERFORM public.require_accounts();
  SELECT * INTO STRICT plan FROM public.catalog_previews WHERE id = p_token AND actor = auth.uid() FOR UPDATE;
  IF plan.request IS DISTINCT FROM p_request THEN
    RAISE EXCEPTION 'Changed selection, preview again';
  END IF;
  IF plan.published_at IS NOT NULL THEN
    RETURN plan.affected;
  END IF;
  SELECT revision INTO STRICT rev FROM public.catalog_revision FOR UPDATE;
  IF plan.revision <> rev THEN
    RAISE EXCEPTION 'Stale catalog preview';
  END IF;
  PERFORM set_config('app.catalog_preview', p_token::text, TRUE);
  IF p_request ->> 'kind' = 'import' THEN
    IF NOT public.is_admin() THEN
      RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
    END IF;
    changes := public.catalog_import_rows(p_request -> 'rows', TRUE);
    IF changes IS DISTINCT FROM plan.summary -> 'changes' THEN
      RAISE EXCEPTION 'Changed import plan';
    END IF;
    SELECT COUNT(*) INTO n FROM jsonb_array_elements(changes) x WHERE x ->> 'action' <> 'UNCHANGED';
  ELSE
    PERFORM public._validate_catalog_scope(p_request -> 'scope');
    IF plan.targets IS DISTINCT FROM public.catalog_scope(p_request -> 'scope') THEN
      RAISE EXCEPTION 'Stale target set';
    END IF;
    IF p_request ->> 'kind' = 'discount' THEN
      IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: active admin required for catalog discount changes'
          USING ERRCODE = '42501';
      END IF;
      effective := clock_timestamp();
      INSERT INTO public.discount_rate_history (
        variant_id, rate_pct, effective_from, set_by, source_kind, source_provenance, preview_id
      )
      SELECT id, (p_request ->> 'rate')::numeric, effective, auth.uid(), 'BULK', 'VERIFIED_BULK', p_token
      FROM unnest(plan.targets) id;
      GET DIAGNOSTICS n = ROW_COUNT;
    ELSE
      UPDATE public.variants
         SET gst_rate_pct = COALESCE((p_request ->> 'gst')::numeric, gst_rate_pct),
             hsn_code = COALESCE(NULLIF(TRIM(p_request ->> 'hsn'), ''), hsn_code)
       WHERE id = ANY(plan.targets);
      GET DIAGNOSTICS n = ROW_COUNT;
    END IF;
    IF n <> cardinality(plan.targets) THEN
      RAISE EXCEPTION 'Target count changed';
    END IF;
  END IF;
  UPDATE public.catalog_previews SET affected = n, published_at = clock_timestamp() WHERE id = p_token;
  PERFORM set_config('app.catalog_preview', '', TRUE);
  RETURN n;
END;
$$;

-- ── ISSUE 1: Explicit Provenance on Individual Writes & Safe Removal ──

CREATE OR REPLACE FUNCTION public.set_variant_individual_discount(
  p_variant_id uuid,
  p_rate_pct   numeric,
  p_operation_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_op       text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_existing public.discount_rate_history%ROWTYPE;
  v_row      public.discount_rate_history%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF p_rate_pct IS NULL OR p_rate_pct < 0 OR p_rate_pct > 100 OR p_rate_pct <> ROUND(p_rate_pct, 2) THEN
    RAISE EXCEPTION 'Discount rate must be between 0 and 100 with at most 2 decimals';
  END IF;

  IF v_op IS NOT NULL THEN
    SELECT * INTO v_existing
    FROM public.discount_rate_history
    WHERE set_by = v_uid AND operation_id = v_op;
    IF FOUND THEN
      IF v_existing.variant_id IS DISTINCT FROM p_variant_id
         OR v_existing.rate_pct IS DISTINCT FROM p_rate_pct THEN
        RAISE EXCEPTION 'DISCOUNT_CONFLICT: operation ID already used with a different discount';
      END IF;
      RETURN jsonb_build_object(
        'discount_id', v_existing.id,
        'variant_id', v_existing.variant_id,
        'rate_pct', v_existing.rate_pct,
        'pricing_revision', v_existing.pricing_revision,
        'source_provenance', v_existing.source_provenance,
        'replayed', TRUE
      );
    END IF;
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF NOT EXISTS (SELECT 1 FROM public.variants WHERE id = p_variant_id AND archived_at IS NULL) THEN
    RAISE EXCEPTION 'Product not found or archived';
  END IF;

  INSERT INTO public.discount_rate_history (
    variant_id, rate_pct, effective_from, set_by, operation_id, source_kind, source_provenance
  )
  VALUES (
    p_variant_id, p_rate_pct, clock_timestamp(), v_uid, v_op, 'PRODUCT', 'VERIFIED_PRODUCT'
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'discount_id', v_row.id,
    'variant_id', v_row.variant_id,
    'rate_pct', v_row.rate_pct,
    'pricing_revision', v_row.pricing_revision,
    'source_provenance', v_row.source_provenance,
    'replayed', FALSE
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.save_catalog_variant(
  p_id                      uuid,
  p_version                 bigint,
  p_data                    jsonb,
  p_specs                   jsonb,
  p_category_ids            uuid[] DEFAULT NULL,
  p_individual_discount_pct numeric DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v              public.variants;
  item           uuid;
  sku_value      text := NULLIF(TRIM(p_data ->> 'sku'), '');
  reason         text := NULLIF(TRIM(p_data ->> 'free_reason'), '');
  price          numeric := (p_data ->> 'mrp')::numeric;
  v_series_id    uuid := (p_data ->> 'series_id')::uuid;
  v_series       public.series%ROWTYPE;
  v_def_cat_id   uuid;
  v_cid          uuid;
  v_clean_cats   uuid[] := ARRAY[]::uuid[];
  v_cat          public.catalog_categories%ROWTYPE;
  v_has_ind_rate boolean := (p_individual_discount_pct IS NOT NULL);
  v_is_admin     boolean := COALESCE(public.is_active_user() AND public.is_admin(), FALSE);
BEGIN
  PERFORM public.require_accounts();

  IF p_category_ids IS NOT NULL AND NOT v_is_admin THEN
    RAISE EXCEPTION 'Forbidden: active admin required to modify category memberships'
      USING ERRCODE = '42501';
  END IF;

  IF v_has_ind_rate AND NOT v_is_admin THEN
    RAISE EXCEPTION 'Forbidden: only admin can set individual discount during save'
      USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF NULLIF(TRIM(p_data ->> 'name'), '') IS NULL
     OR (p_id IS NULL AND sku_value IS NULL)
     OR price IS NULL OR price < 0 OR price >= 'Infinity'::numeric
     OR price <> ROUND(price, 2)
     OR (price = 0 AND (NOT v_is_admin OR reason IS NULL))
     OR jsonb_typeof(p_specs) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid name, SKU, price or specs';
  END IF;

  IF v_has_ind_rate THEN
    IF p_individual_discount_pct < 0 OR p_individual_discount_pct > 100
       OR p_individual_discount_pct <> ROUND(p_individual_discount_pct, 2) THEN
      RAISE EXCEPTION 'Individual discount rate must be between 0 and 100 with at most 2 decimals';
    END IF;
  END IF;

  SELECT * INTO STRICT v_series FROM public.series WHERE id = v_series_id;

  IF p_id IS NULL THEN
    INSERT INTO public.variants(
      series_id, name, sku, mrp, std_pkg_qty, box_pkg_qty,
      hsn_code, gst_rate_pct, tally_unit, image_url, free_reason, free_approved_by
    )
    VALUES(
      v_series_id,
      TRIM(p_data ->> 'name'),
      sku_value,
      price,
      (p_data ->> 'std_pkg_qty')::int,
      (p_data ->> 'box_pkg_qty')::int,
      p_data ->> 'hsn_code',
      COALESCE(NULLIF(TRIM(COALESCE(p_data ->> 'gst_rate_pct', '')), '')::numeric, 18.0),
      COALESCE(NULLIF(TRIM(COALESCE(p_data ->> 'tally_unit', '')), ''), 'Nos'),
      p_data ->> 'image_url',
      CASE WHEN price = 0 THEN reason END,
      CASE WHEN price = 0 THEN auth.uid() END
    )
    RETURNING id INTO item;
  ELSE
    SELECT * INTO STRICT v FROM public.variants WHERE id = p_id AND archived_at IS NULL FOR UPDATE;
    IF p_version IS DISTINCT FROM v.catalog_version OR v.series_id IS DISTINCT FROM v_series_id THEN
      RAISE EXCEPTION 'Stale variant, reopen the editor';
    END IF;
    IF sku_value IS NULL AND (v.sku IS NOT NULL OR NOT v_is_admin OR price <= 0) THEN
      RAISE EXCEPTION 'Verified SKU required';
    END IF;
    IF NOT v.is_active AND v.mrp = 0 AND price > 0 AND NOT v_is_admin THEN
      RAISE insufficient_privilege;
    END IF;
    UPDATE public.variants
       SET is_active = v.is_active OR (v.mrp = 0 AND price > 0),
           name = TRIM(p_data ->> 'name'),
           mrp = price,
           sku = sku_value,
           std_pkg_qty = (p_data ->> 'std_pkg_qty')::int,
           box_pkg_qty = (p_data ->> 'box_pkg_qty')::int,
           hsn_code = p_data ->> 'hsn_code',
           gst_rate_pct = COALESCE(NULLIF(TRIM(COALESCE(p_data ->> 'gst_rate_pct', '')), '')::numeric, gst_rate_pct),
           tally_unit = COALESCE(NULLIF(TRIM(COALESCE(p_data ->> 'tally_unit', '')), ''), tally_unit),
           image_url = p_data ->> 'image_url',
           free_reason = CASE WHEN price = 0 THEN reason END,
           free_approved_by = CASE WHEN price = 0 THEN auth.uid() END
     WHERE id = p_id
    RETURNING id INTO item;
    DELETE FROM public.variant_spec_attributes WHERE variant_id = item;
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_specs) x
    WHERE NULLIF(TRIM(x ->> 'key'), '') IS NULL OR NULLIF(TRIM(x ->> 'value'), '') IS NULL
  ) OR jsonb_array_length(p_specs) <> (
    SELECT COUNT(DISTINCT LOWER(TRIM(x ->> 'key'))) FROM jsonb_array_elements(p_specs) x
  ) THEN
    RAISE EXCEPTION 'Invalid or duplicate specification';
  END IF;

  INSERT INTO public.variant_spec_attributes(variant_id, key, value, sort_order)
  SELECT item, TRIM(x ->> 'key'), TRIM(x ->> 'value'), i
  FROM jsonb_array_elements(p_specs) WITH ordinality t(x, i);

  IF p_category_ids IS NOT NULL THEN
    FOREACH v_cid IN ARRAY (SELECT ARRAY(SELECT DISTINCT unnest(p_category_ids))) LOOP
      SELECT * INTO v_cat FROM public.catalog_categories WHERE id = v_cid;
      IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
        RAISE EXCEPTION 'Selected category is missing or archived';
      END IF;
      IF v_cat.brand_id IS DISTINCT FROM v_series.brand_id THEN
        RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category "%" belongs to another brand', v_cat.name;
      END IF;
      IF v_cat.system_key IS DISTINCT FROM 'ALL' THEN
        v_clean_cats := array_append(v_clean_cats, v_cid);
      END IF;
    END LOOP;

    DELETE FROM public.catalog_category_products
     WHERE variant_id = item
       AND NOT (category_id = ANY(v_clean_cats));

    INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
    SELECT cid, item, auth.uid()
    FROM unnest(v_clean_cats) cid
    ON CONFLICT DO NOTHING;
  ELSIF p_id IS NULL THEN
    PERFORM public.ensure_brand_default_categories(v_series.brand_id);
    SELECT id INTO v_def_cat_id
    FROM public.catalog_categories
    WHERE brand_id = v_series.brand_id
      AND system_key = CASE WHEN v_series.category = 'Pipes' THEN 'PIPES' ELSE 'FITTINGS' END;
    IF v_def_cat_id IS NOT NULL THEN
      INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
      VALUES (v_def_cat_id, item, auth.uid())
      ON CONFLICT DO NOTHING;
    END IF;
  END IF;

  IF v_has_ind_rate THEN
    INSERT INTO public.discount_rate_history (
      variant_id, rate_pct, effective_from, set_by, source_kind, source_provenance
    )
    VALUES (
      item, p_individual_discount_pct, clock_timestamp(), auth.uid(), 'PRODUCT', 'VERIFIED_PRODUCT'
    );
  END IF;

  RETURN item;
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_variant_individual_discount(
  p_variant_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_removed    int := 0;
  v_ambig      int := 0;
  v_bulk       int := 0;
  v_next       record;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF NOT EXISTS (SELECT 1 FROM public.variants WHERE id = p_variant_id) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  -- Deactivate ONLY verified individual PRODUCT rules.
  -- NEVER deactivate VERIFIED_BULK or AMBIGUOUS_LEGACY historical records!
  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.discount_rate_history
     SET is_active = FALSE,
         removed_at = clock_timestamp(),
         removed_by = auth.uid()
   WHERE variant_id = p_variant_id
     AND is_active IS TRUE
     AND source_kind = 'PRODUCT'
     AND source_provenance = 'VERIFIED_PRODUCT';
  GET DIAGNOSTICS v_removed = ROW_COUNT;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  SELECT COUNT(*) FILTER (WHERE source_provenance = 'AMBIGUOUS_LEGACY'),
         COUNT(*) FILTER (WHERE source_provenance = 'VERIFIED_BULK')
    INTO v_ambig, v_bulk
  FROM public.discount_rate_history
  WHERE variant_id = p_variant_id
    AND is_active IS TRUE;

  SELECT * INTO v_next
  FROM public._resolve_variant_standard_discount_internal(p_variant_id, statement_timestamp());

  RETURN jsonb_build_object(
    'variant_id', p_variant_id,
    'deactivated_count', v_removed,
    'protected_ambiguous_count', COALESCE(v_ambig, 0),
    'protected_bulk_count', COALESCE(v_bulk, 0),
    'effective_discount_pct', COALESCE(v_next.rate_pct, 0),
    'effective_source_type', COALESCE(v_next.source_type, 'NONE'),
    'effective_source', COALESCE(v_next.source_name, 'None')
  );
END;
$$;

-- Update discount context to distinguish VERIFIED_PRODUCT, VERIFIED_BULK, and AMBIGUOUS_LEGACY.
CREATE OR REPLACE FUNCTION public.get_variant_discount_context(p_variant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_v         record;
  v_eff       record;
  v_ind       record;
  v_bulk      record;
  v_ambig     record;
  v_ambig_cnt int := 0;
  v_cats      jsonb;
  v_hist      jsonb;
BEGIN
  PERFORM public.require_accounts();

  SELECT v.id, v.name, v.sku, v.mrp, s.id AS series_id, s.name AS series_name,
         b.id AS brand_id, b.name AS brand_name
    INTO v_v
  FROM public.variants v
  JOIN public.series s ON s.id = v.series_id
  JOIN public.brands b ON b.id = s.brand_id
  WHERE v.id = p_variant_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  SELECT * INTO v_eff FROM public._resolve_variant_standard_discount_internal(p_variant_id, statement_timestamp());

  SELECT d.id, d.rate_pct, d.pricing_revision, d.effective_from
    INTO v_ind
  FROM public.discount_rate_history d
  WHERE d.variant_id = p_variant_id
    AND d.is_active IS TRUE
    AND d.source_kind = 'PRODUCT'
    AND d.source_provenance = 'VERIFIED_PRODUCT'
    AND d.effective_from <= statement_timestamp()
  ORDER BY d.pricing_revision DESC, d.id DESC
  LIMIT 1;

  SELECT d.id, d.rate_pct, d.pricing_revision, d.effective_from
    INTO v_bulk
  FROM public.discount_rate_history d
  WHERE d.variant_id = p_variant_id
    AND d.is_active IS TRUE
    AND d.source_kind = 'BULK'
    AND d.effective_from <= statement_timestamp()
  ORDER BY d.pricing_revision DESC, d.id DESC
  LIMIT 1;

  SELECT COUNT(*)::int INTO v_ambig_cnt
  FROM public.discount_rate_history d
  WHERE d.variant_id = p_variant_id
    AND d.is_active IS TRUE
    AND d.source_provenance = 'AMBIGUOUS_LEGACY';

  SELECT d.id, d.rate_pct, d.pricing_revision, d.effective_from
    INTO v_ambig
  FROM public.discount_rate_history d
  WHERE d.variant_id = p_variant_id
    AND d.is_active IS TRUE
    AND d.source_provenance = 'AMBIGUOUS_LEGACY'
    AND d.effective_from <= statement_timestamp()
  ORDER BY d.pricing_revision DESC, d.id DESC
  LIMIT 1;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'category_id', c.id,
    'system_key', c.system_key,
    'name', c.name,
    'is_member', (c.system_key = 'ALL' OR cp.variant_id IS NOT NULL),
    'is_published', c.is_published,
    'current_discount_pct', cd.rate_pct,
    'pricing_revision', cd.pricing_revision,
    'effective_from', cd.effective_from,
    'is_winning_source', (v_eff.source_id = c.id AND v_eff.source_type IN ('CATEGORY', 'BRAND_ALL'))
  ) ORDER BY c.sort_order, c.name), '[]'::jsonb)
    INTO v_cats
  FROM public.catalog_categories c
  LEFT JOIN public.catalog_category_products cp
    ON cp.category_id = c.id AND cp.variant_id = p_variant_id
  LEFT JOIN LATERAL (
    SELECT rate_pct, pricing_revision, effective_from
    FROM public.category_discount_schedule s
    WHERE s.category_id = c.id
      AND s.is_active IS TRUE
      AND s.effective_from <= statement_timestamp()
      AND (s.expires_at IS NULL OR s.expires_at > statement_timestamp())
    ORDER BY s.pricing_revision DESC, s.id DESC
    LIMIT 1
  ) cd ON TRUE
  WHERE c.brand_id = v_v.brand_id
    AND c.archived_at IS NULL;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', d.id,
    'variant_id', d.variant_id,
    'rate_pct', d.rate_pct,
    'effective_from', d.effective_from,
    'pricing_revision', d.pricing_revision,
    'is_active', d.is_active,
    'removed_at', d.removed_at,
    'rate_state', d.rate_state,
    'source_kind', d.source_kind,
    'source_provenance', h.source_provenance,
    'preview_id', h.preview_id
  ) ORDER BY d.pricing_revision DESC, d.id DESC), '[]'::jsonb)
    INTO v_hist
  FROM public.discount_schedule d
  JOIN public.discount_rate_history h ON h.id = d.id
  WHERE d.variant_id = p_variant_id;

  RETURN jsonb_build_object(
    'variant_id', v_v.id,
    'name', v_v.name,
    'sku', v_v.sku,
    'mrp', v_v.mrp,
    'brand_id', v_v.brand_id,
    'brand_name', v_v.brand_name,
    'series_id', v_v.series_id,
    'series_name', v_v.series_name,
    'effective_discount_pct', COALESCE(v_eff.rate_pct, 0),
    'effective_selling_price', ROUND(v_v.mrp * (1 - COALESCE(v_eff.rate_pct, 0) / 100.0), 2),
    'effective_source_type', COALESCE(v_eff.source_type, 'NONE'),
    'effective_source_name', COALESCE(v_eff.source_name, 'None'),
    'effective_pricing_revision', v_eff.pricing_revision,
    'effective_from', v_eff.effective_from,
    'individual_rate_pct', v_ind.rate_pct,
    'individual_pricing_revision', v_ind.pricing_revision,
    'individual_superseded', (
      v_ind.id IS NOT NULL
      AND v_eff.pricing_revision IS NOT NULL
      AND v_eff.pricing_revision > v_ind.pricing_revision
    ),
    'bulk_rate_pct', v_bulk.rate_pct,
    'bulk_pricing_revision', v_bulk.pricing_revision,
    'bulk_superseded', (
      v_bulk.id IS NOT NULL
      AND v_eff.pricing_revision IS NOT NULL
      AND v_eff.pricing_revision > v_bulk.pricing_revision
    ),
    'ambiguous_legacy_count', COALESCE(v_ambig_cnt, 0),
    'ambiguous_legacy_rate_pct', v_ambig.rate_pct,
    'categories', v_cats,
    'history', v_hist
  );
END;
$$;

-- Read-only administrator diagnostic for legacy/ambiguous and deactivated BULK rows.
CREATE OR REPLACE FUNCTION public.diagnose_legacy_discounts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ambig jsonb;
  v_deact_bulk jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'discount_id', d.id,
    'variant_id', d.variant_id,
    'variant_name', v.name,
    'sku', v.sku,
    'rate_pct', d.rate_pct,
    'is_active', d.is_active,
    'source_kind', d.source_kind,
    'source_provenance', d.source_provenance,
    'pricing_revision', d.pricing_revision,
    'effective_from', d.effective_from,
    'set_by', d.set_by
  ) ORDER BY d.is_active DESC, d.pricing_revision DESC), '[]'::jsonb)
    INTO v_ambig
  FROM public.discount_rate_history d
  LEFT JOIN public.variants v ON v.id = d.variant_id
  WHERE d.source_provenance = 'AMBIGUOUS_LEGACY';

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'discount_id', d.id,
    'variant_id', d.variant_id,
    'variant_name', v.name,
    'sku', v.sku,
    'rate_pct', d.rate_pct,
    'preview_id', d.preview_id,
    'pricing_revision', d.pricing_revision,
    'removed_at', d.removed_at,
    'removed_by', d.removed_by
  ) ORDER BY d.removed_at DESC NULLS LAST, d.pricing_revision DESC), '[]'::jsonb)
    INTO v_deact_bulk
  FROM public.discount_rate_history d
  LEFT JOIN public.variants v ON v.id = d.variant_id
  WHERE d.source_kind = 'BULK'
    AND d.is_active IS FALSE;

  RETURN jsonb_build_object(
    'ambiguous_legacy_count', jsonb_array_length(v_ambig),
    'ambiguous_legacy_rows', v_ambig,
    'deactivated_bulk_count', jsonb_array_length(v_deact_bulk),
    'deactivated_bulk_rows', v_deact_bulk
  );
END;
$$;

-- Audited admin-only classification RPC for ambiguous legacy rows.
-- Never changes rate_pct, pricing_revision, effective_from, or is_active.
CREATE OR REPLACE FUNCTION public.classify_legacy_discount_row(
  p_discount_id    uuid,
  p_classification text,
  p_note           text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row  public.discount_rate_history%ROWTYPE;
  v_note text := NULLIF(TRIM(COALESCE(p_note, '')), '');
  v_kind text;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF p_classification NOT IN ('VERIFIED_BULK', 'VERIFIED_PRODUCT') THEN
    RAISE EXCEPTION 'Classification must be VERIFIED_BULK or VERIFIED_PRODUCT';
  END IF;
  IF v_note IS NULL THEN
    RAISE EXCEPTION 'Classification audit note is required';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  SELECT * INTO v_row FROM public.discount_rate_history WHERE id = p_discount_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Discount history record not found';
  END IF;
  IF v_row.source_provenance <> 'AMBIGUOUS_LEGACY' THEN
    RAISE EXCEPTION 'Only AMBIGUOUS_LEGACY rows can be manually classified';
  END IF;

  v_kind := CASE WHEN p_classification = 'VERIFIED_BULK' THEN 'BULK' ELSE 'PRODUCT' END;

  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.discount_rate_history
     SET source_kind = v_kind,
         source_provenance = p_classification,
         legacy_classified_at = clock_timestamp(),
         legacy_classified_by = auth.uid(),
         legacy_classification_note = v_note
   WHERE id = p_discount_id
  RETURNING * INTO v_row;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  RETURN jsonb_build_object(
    'discount_id', v_row.id,
    'variant_id', v_row.variant_id,
    'rate_pct', v_row.rate_pct,
    'source_kind', v_row.source_kind,
    'source_provenance', v_row.source_provenance,
    'is_active', v_row.is_active,
    'legacy_classification_note', v_row.legacy_classification_note
  );
END;
$$;

-- ── Explicit Grants & Revocations ────────────────────────────

REVOKE ALL ON FUNCTION public.catalog_count(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_catalog(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.publish_catalog(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_variant_individual_discount(uuid, numeric, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_variant_individual_discount(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_variant_discount_context(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.diagnose_legacy_discounts() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.classify_legacy_discount_row(uuid, text, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.catalog_count(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_catalog(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_catalog(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_variant_individual_discount(uuid, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_variant_individual_discount(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_variant_discount_context(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.diagnose_legacy_discounts() TO authenticated;
GRANT EXECUTE ON FUNCTION public.classify_legacy_discount_row(uuid, text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
