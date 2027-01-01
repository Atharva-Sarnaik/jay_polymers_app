-- ============================================================
-- 057_catalog_permissions_pricing_and_paging.sql
-- Forward-only corrections preserving 001-056:
--   Fix #1: Enforce active admin authorization for ANY explicit
--           category membership change in save_catalog_variant.
--           NULL preserves existing memberships; explicit array
--           (including empty ARRAY[]::uuid[]) requires admin.
--   Fix #2: remove_variant_individual_discount deactivates ONLY
--           source_kind = 'PRODUCT' rows, preserving surviving
--           BULK discounts and category rules. Adds read-only
--           diagnostic RPC diagnose_deactivated_bulk_discounts().
--           Updates get_variant_discount_context() to expose
--           both individual (PRODUCT) and BULK active rates.
--   Fix #3: Deterministic paged RPCs returning exact pageSize
--           items (no lookahead overlap), has_more, total_count,
--           and catalog_revision, plus admin-only
--           get_category_series_product_ids() for Select All Filtered.
--   Fix #4: Update catalog_scope, catalog_count, preview_catalog,
--           and publish_catalog to support category_id (UUID) and
--           map legacy brand+category strings to actual membership
--           instead of stale series.category.
-- ============================================================

BEGIN;

-- ── FIX #1: Admin-only category memberships in save_catalog_variant ──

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

  -- Strictly reject ANY explicit category membership change from non-admin callers
  -- (including explicit empty array ARRAY[]::uuid[] and creation-time assignments).
  -- Omitted / NULL preserves existing memberships on edit and defaults to PIPES/FITTINGS on create.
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

  -- Admin-only explicit category replacement (including intentional clear via ARRAY[]::uuid[]).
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
    -- Default PIPES/FITTINGS membership for newly created products.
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

  -- Never auto-insert a 0% individual discount event when omitted/NULL.
  IF v_has_ind_rate THEN
    INSERT INTO public.discount_rate_history (variant_id, rate_pct, effective_from, set_by, source_kind)
    VALUES (item, p_individual_discount_pct, clock_timestamp(), auth.uid(), 'PRODUCT');
  END IF;

  RETURN item;
END;
$$;

-- ── FIX #2: Source-specific individual discount removal ───────

CREATE OR REPLACE FUNCTION public.remove_variant_individual_discount(
  p_variant_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_removed int := 0;
  v_next    record;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF NOT EXISTS (SELECT 1 FROM public.variants WHERE id = p_variant_id) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  -- Deactivate ONLY individual PRODUCT discount rules; NEVER deactivate BULK pricing!
  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.discount_rate_history
     SET is_active = FALSE,
         removed_at = clock_timestamp(),
         removed_by = auth.uid()
   WHERE variant_id = p_variant_id
     AND is_active IS TRUE
     AND source_kind = 'PRODUCT';
  GET DIAGNOSTICS v_removed = ROW_COUNT;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  SELECT * INTO v_next
  FROM public._resolve_variant_standard_discount_internal(p_variant_id, statement_timestamp());

  RETURN jsonb_build_object(
    'variant_id', p_variant_id,
    'deactivated_count', v_removed,
    'effective_discount_pct', COALESCE(v_next.rate_pct, 0),
    'effective_source_type', COALESCE(v_next.source_type, 'NONE'),
    'effective_source', COALESCE(v_next.source_name, 'None')
  );
END;
$$;

-- Read-only diagnostic for any BULK discount rows deactivated previously (never auto-reactivates).
CREATE OR REPLACE FUNCTION public.diagnose_deactivated_bulk_discounts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_out jsonb;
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
    'pricing_revision', d.pricing_revision,
    'effective_from', d.effective_from,
    'removed_at', d.removed_at,
    'removed_by', d.removed_by
  ) ORDER BY d.removed_at DESC NULLS LAST, d.pricing_revision DESC), '[]'::jsonb)
  INTO v_out
  FROM public.discount_rate_history d
  LEFT JOIN public.variants v ON v.id = d.variant_id
  WHERE d.source_kind = 'BULK'
    AND d.is_active IS FALSE;

  RETURN v_out;
END;
$$;

-- Update get_variant_discount_context to report active PRODUCT and BULK rates separately.
CREATE OR REPLACE FUNCTION public.get_variant_discount_context(p_variant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_v    record;
  v_eff  record;
  v_ind  record;
  v_bulk record;
  v_cats jsonb;
  v_hist jsonb;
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
    'source_kind', d.source_kind
  ) ORDER BY d.pricing_revision DESC, d.id DESC), '[]'::jsonb)
    INTO v_hist
  FROM public.discount_schedule d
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
    'categories', v_cats,
    'history', v_hist
  );
END;
$$;

-- ── FIX #3: Deterministic paged RPCs (exact page_size, zero overlap) ──

CREATE OR REPLACE FUNCTION public.get_category_series_products_page(
  p_category_id uuid,
  p_series_id   uuid,
  p_brand_id    uuid DEFAULT NULL,
  p_query       text DEFAULT NULL,
  p_page        int DEFAULT 0,
  p_page_size   int DEFAULT 50,
  p_active_only boolean DEFAULT TRUE
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin  boolean := COALESCE(public.is_admin(), FALSE);
  v_is_staff  boolean := COALESCE(public.is_admin() OR public.is_accountant(), FALSE);
  v_show_disc boolean;
  v_cat       public.catalog_categories%ROWTYPE;
  v_series    public.series%ROWTYPE;
  v_term      text := LOWER(TRIM(COALESCE(p_query, '')));
  v_page      int  := GREATEST(COALESCE(p_page, 0), 0);
  v_limit     int  := GREATEST(1, LEAST(COALESCE(p_page_size, 50), 250));
  v_offset    int  := v_page * v_limit;
  v_total     int  := 0;
  v_rev       bigint := 0;
  v_items     jsonb := '[]'::jsonb;
  v_has_more  boolean := FALSE;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user(), FALSE) THEN
    RAISE EXCEPTION 'Unauthorized: active user required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;
  IF NOT v_is_admin AND v_cat.is_published IS NOT TRUE THEN
    RAISE EXCEPTION 'Category is not published';
  END IF;

  SELECT * INTO v_series FROM public.series WHERE id = p_series_id;
  IF NOT FOUND OR v_series.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Series not found or archived';
  END IF;
  IF v_series.brand_id IS DISTINCT FROM v_cat.brand_id THEN
    RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Series does not belong to category brand';
  END IF;
  IF p_brand_id IS NOT NULL AND v_series.brand_id IS DISTINCT FROM p_brand_id THEN
    RAISE EXCEPTION 'Series does not belong to requested brand';
  END IF;

  SELECT revision INTO v_rev FROM public.catalog_revision WHERE singleton IS TRUE;

  v_show_disc := v_is_staff
    OR public.get_my_role() <> 'customer'
    OR COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE);

  SELECT COUNT(*)::int INTO v_total
  FROM public.variants v
  WHERE v.series_id = v_series.id
    AND v.archived_at IS NULL
    AND (NOT p_active_only OR v.is_active IS TRUE)
    AND (v_is_admin OR v.is_active IS TRUE)
    AND (
      v_cat.system_key = 'ALL'
      OR EXISTS (
        SELECT 1 FROM public.catalog_category_products cp
        WHERE cp.category_id = v_cat.id AND cp.variant_id = v.id
      )
    )
    AND (
      v_term = ''
      OR STRPOS(LOWER(v.name), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.hsn_code, '')), v_term) > 0
    );

  SELECT COALESCE(jsonb_agg(item ORDER BY sort_name, sort_id), '[]'::jsonb)
    INTO v_items
  FROM (
    SELECT
      LOWER(v.name) AS sort_name,
      v.id AS sort_id,
      jsonb_build_object(
        'id', v.id,
        'series_id', v.series_id,
        'name', v.name,
        'sku', v.sku,
        'mrp', v.mrp,
        'std_pkg_qty', v.std_pkg_qty,
        'box_pkg_qty', v.box_pkg_qty,
        'hsn_code', v.hsn_code,
        'gst_rate_pct', v.gst_rate_pct,
        'tally_unit', v.tally_unit,
        'tally_stock_item_name', CASE WHEN v_is_staff THEN v.tally_stock_item_name ELSE NULL END,
        'tally_guid', CASE WHEN v_is_staff THEN v.tally_guid ELSE NULL END,
        'stock_qty', CASE WHEN v_is_staff THEN v.stock_qty ELSE 0 END,
        'is_active', v.is_active,
        'catalog_version', v.catalog_version,
        'created_at', v.created_at,
        'image_url', COALESCE(NULLIF(TRIM(v.image_url), ''), NULLIF(TRIM(v_series.hero_image_url), '')),
        'current_discount_rate', CASE
          WHEN v_show_disc THEN public._resolve_variant_discount_rate_internal(v.id, statement_timestamp())
          ELSE 0::numeric(5,2)
        END,
        'series', jsonb_build_object(
          'name', v_series.name,
          'hero_image_url', v_series.hero_image_url,
          'brands', jsonb_build_object('name', (SELECT b.name FROM public.brands b WHERE b.id = v_series.brand_id))
        ),
        'variant_spec_attributes', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'id', a.id, 'variant_id', a.variant_id,
            'key', a.key, 'value', a.value, 'sort_order', a.sort_order
          ) ORDER BY a.sort_order, a.id)
          FROM public.variant_spec_attributes a WHERE a.variant_id = v.id
        ), '[]'::jsonb),
        'category_ids', CASE WHEN v_is_staff THEN COALESCE((
          SELECT jsonb_agg(cp.category_id ORDER BY cp.category_id)
          FROM public.catalog_category_products cp
          JOIN public.catalog_categories cc ON cc.id = cp.category_id AND cc.archived_at IS NULL
          WHERE cp.variant_id = v.id
        ), '[]'::jsonb) ELSE NULL END
      ) AS item
    FROM public.variants v
    WHERE v.series_id = v_series.id
      AND v.archived_at IS NULL
      AND (NOT p_active_only OR v.is_active IS TRUE)
      AND (v_is_admin OR v.is_active IS TRUE)
      AND (
        v_cat.system_key = 'ALL'
        OR EXISTS (
          SELECT 1 FROM public.catalog_category_products cp
          WHERE cp.category_id = v_cat.id AND cp.variant_id = v.id
        )
      )
      AND (
        v_term = ''
        OR STRPOS(LOWER(v.name), v_term) > 0
        OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
        OR STRPOS(LOWER(COALESCE(v.hsn_code, '')), v_term) > 0
      )
    ORDER BY LOWER(v.name), v.id
    LIMIT v_limit OFFSET v_offset
  ) sub;

  v_has_more := (v_offset + jsonb_array_length(v_items)) < v_total;

  RETURN jsonb_build_object(
    'items', v_items,
    'page', v_page,
    'page_size', v_limit,
    'has_more', v_has_more,
    'total_count', v_total,
    'catalog_revision', COALESCE(v_rev, 0)
  );
END;
$$;

-- Admin-only Select All Filtered ID resolver across ALL pages.
CREATE OR REPLACE FUNCTION public.get_category_series_product_ids(
  p_category_id uuid,
  p_series_id   uuid,
  p_brand_id    uuid DEFAULT NULL,
  p_query       text DEFAULT NULL,
  p_active_only boolean DEFAULT TRUE
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat    public.catalog_categories%ROWTYPE;
  v_series public.series%ROWTYPE;
  v_term   text := LOWER(TRIM(COALESCE(p_query, '')));
  v_ids    uuid[];
  v_rev    bigint := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;
  SELECT * INTO v_series FROM public.series WHERE id = p_series_id;
  IF NOT FOUND OR v_series.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Series not found or archived';
  END IF;
  IF v_series.brand_id IS DISTINCT FROM v_cat.brand_id THEN
    RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Series does not belong to category brand';
  END IF;
  IF p_brand_id IS NOT NULL AND v_series.brand_id IS DISTINCT FROM p_brand_id THEN
    RAISE EXCEPTION 'Series does not belong to requested brand';
  END IF;

  SELECT revision INTO v_rev FROM public.catalog_revision WHERE singleton IS TRUE;

  SELECT COALESCE(array_agg(v.id ORDER BY LOWER(v.name), v.id), '{}'::uuid[])
    INTO v_ids
  FROM public.variants v
  WHERE v.series_id = v_series.id
    AND v.archived_at IS NULL
    AND (NOT p_active_only OR v.is_active IS TRUE)
    AND (
      v_cat.system_key = 'ALL'
      OR EXISTS (
        SELECT 1 FROM public.catalog_category_products cp
        WHERE cp.category_id = v_cat.id AND cp.variant_id = v.id
      )
    )
    AND (
      v_term = ''
      OR STRPOS(LOWER(v.name), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.hsn_code, '')), v_term) > 0
    );

  RETURN jsonb_build_object(
    'ids', to_jsonb(v_ids),
    'total_count', cardinality(v_ids),
    'catalog_revision', COALESCE(v_rev, 0)
  );
END;
$$;

-- Paged brand product picker for category assignment / membership dialogs.
CREATE OR REPLACE FUNCTION public.get_brand_products_for_picker_page(
  p_brand_id    uuid,
  p_series_id   uuid DEFAULT NULL,
  p_category_id uuid DEFAULT NULL,
  p_query       text DEFAULT NULL,
  p_page        int DEFAULT 0,
  p_page_size   int DEFAULT 100
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_term   text := LOWER(TRIM(COALESCE(p_query, '')));
  v_page   int  := GREATEST(COALESCE(p_page, 0), 0);
  v_limit  int  := GREATEST(1, LEAST(COALESCE(p_page_size, 100), 250));
  v_offset int  := v_page * v_limit;
  v_total  int  := 0;
  v_rev    bigint := 0;
  v_items  jsonb := '[]'::jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT revision INTO v_rev FROM public.catalog_revision WHERE singleton IS TRUE;

  SELECT COUNT(*)::int INTO v_total
  FROM public.variants v
  JOIN public.series s ON s.id = v.series_id
  WHERE s.brand_id = p_brand_id
    AND s.archived_at IS NULL
    AND v.archived_at IS NULL
    AND (p_series_id IS NULL OR s.id = p_series_id)
    AND (
      p_category_id IS NULL
      OR EXISTS (
        SELECT 1 FROM public.catalog_categories cc
        WHERE cc.id = p_category_id
          AND cc.brand_id = p_brand_id
          AND cc.archived_at IS NULL
          AND (cc.system_key = 'ALL' OR EXISTS (
            SELECT 1 FROM public.catalog_category_products cp
            WHERE cp.category_id = cc.id AND cp.variant_id = v.id
          ))
      )
    )
    AND (
      v_term = ''
      OR STRPOS(LOWER(v.name), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
    );

  SELECT COALESCE(jsonb_agg(item ORDER BY sort_series, sort_name, sort_id), '[]'::jsonb)
    INTO v_items
  FROM (
    SELECT
      LOWER(s.name) AS sort_series,
      LOWER(v.name) AS sort_name,
      v.id AS sort_id,
      jsonb_build_object(
        'id', v.id,
        'series_id', v.series_id,
        'series_name', s.name,
        'name', v.name,
        'sku', v.sku,
        'mrp', v.mrp,
        'current_discount_rate', public._resolve_variant_discount_rate_internal(v.id, statement_timestamp()),
        'category_ids', COALESCE((
          SELECT jsonb_agg(cp.category_id)
          FROM public.catalog_category_products cp
          JOIN public.catalog_categories cc ON cc.id = cp.category_id AND cc.archived_at IS NULL
          WHERE cp.variant_id = v.id
        ), '[]'::jsonb)
      ) AS item
    FROM public.variants v
    JOIN public.series s ON s.id = v.series_id
    WHERE s.brand_id = p_brand_id
      AND s.archived_at IS NULL
      AND v.archived_at IS NULL
      AND (p_series_id IS NULL OR s.id = p_series_id)
      AND (
        p_category_id IS NULL
        OR EXISTS (
          SELECT 1 FROM public.catalog_categories cc
          WHERE cc.id = p_category_id
            AND cc.brand_id = p_brand_id
            AND cc.archived_at IS NULL
            AND (cc.system_key = 'ALL' OR EXISTS (
              SELECT 1 FROM public.catalog_category_products cp
              WHERE cp.category_id = cc.id AND cp.variant_id = v.id
            ))
        )
      )
      AND (
        v_term = ''
        OR STRPOS(LOWER(v.name), v_term) > 0
        OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
      )
    ORDER BY LOWER(s.name), LOWER(v.name), v.id
    LIMIT v_limit OFFSET v_offset
  ) sub;

  RETURN jsonb_build_object(
    'items', v_items,
    'page', v_page,
    'page_size', v_limit,
    'has_more', (v_offset + jsonb_array_length(v_items)) < v_total,
    'total_count', v_total,
    'catalog_revision', COALESCE(v_rev, 0)
  );
END;
$$;

-- Admin-only Select All Filtered IDs for brand product picker.
CREATE OR REPLACE FUNCTION public.get_brand_product_ids_for_picker(
  p_brand_id    uuid,
  p_series_id   uuid DEFAULT NULL,
  p_category_id uuid DEFAULT NULL,
  p_query       text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_term text := LOWER(TRIM(COALESCE(p_query, '')));
  v_ids  uuid[];
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(array_agg(v.id ORDER BY LOWER(s.name), LOWER(v.name), v.id), '{}'::uuid[])
    INTO v_ids
  FROM public.variants v
  JOIN public.series s ON s.id = v.series_id
  WHERE s.brand_id = p_brand_id
    AND s.archived_at IS NULL
    AND v.archived_at IS NULL
    AND (p_series_id IS NULL OR s.id = p_series_id)
    AND (
      p_category_id IS NULL
      OR EXISTS (
        SELECT 1 FROM public.catalog_categories cc
        WHERE cc.id = p_category_id
          AND cc.brand_id = p_brand_id
          AND cc.archived_at IS NULL
          AND (cc.system_key = 'ALL' OR EXISTS (
            SELECT 1 FROM public.catalog_category_products cp
            WHERE cp.category_id = cc.id AND cp.variant_id = v.id
          ))
      )
    )
    AND (
      v_term = ''
      OR STRPOS(LOWER(v.name), v_term) > 0
      OR STRPOS(LOWER(COALESCE(v.sku, '')), v_term) > 0
    );

  RETURN jsonb_build_object(
    'ids', to_jsonb(v_ids),
    'total_count', cardinality(v_ids)
  );
END;
$$;

-- ── FIX #4: Bulk Pricing strict category membership scope ────

CREATE OR REPLACE FUNCTION public.catalog_scope(p_scope jsonb)
RETURNS uuid[]
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(array_agg(DISTINCT v.id ORDER BY v.id), '{}'::uuid[])
  FROM public.variants v
  JOIN public.series s ON v.series_id = s.id
  JOIN public.brands b ON b.id = s.brand_id
  WHERE v.is_active
    AND v.archived_at IS NULL
    AND s.archived_at IS NULL
    AND b.archived_at IS NULL
    AND (NULLIF(TRIM(COALESCE(p_scope ->> 'brand_id', '')), '') IS NULL
         OR s.brand_id = (p_scope ->> 'brand_id')::uuid)
    AND (NULLIF(TRIM(COALESCE(p_scope ->> 'series_id', '')), '') IS NULL
         OR s.id = (p_scope ->> 'series_id')::uuid)
    AND (NULLIF(TRIM(COALESCE(p_scope ->> 'variant_id', '')), '') IS NULL
         OR v.id = (p_scope ->> 'variant_id')::uuid)
    AND (
      CASE
        -- Explicit category UUID: strict membership in that active category (NEVER falls back to All!)
        WHEN NULLIF(TRIM(COALESCE(p_scope ->> 'category_id', '')), '') IS NOT NULL THEN EXISTS (
          SELECT 1 FROM public.catalog_categories cc
          WHERE cc.id = (p_scope ->> 'category_id')::uuid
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
        -- Legacy category string ('Pipes' / 'Fittings'): resolve through ACTUAL brand category membership!
        WHEN COALESCE(NULLIF(TRIM(p_scope ->> 'category'), ''), 'All') IN ('Pipes', 'Fittings') THEN EXISTS (
          SELECT 1 FROM public.catalog_categories cc
          JOIN public.catalog_category_products cp
            ON cp.category_id = cc.id AND cp.variant_id = v.id
          WHERE cc.brand_id = s.brand_id
            AND cc.archived_at IS NULL
            AND cc.system_key = CASE WHEN (p_scope ->> 'category') = 'Pipes' THEN 'PIPES' ELSE 'FITTINGS' END
        )
        WHEN COALESCE(NULLIF(TRIM(p_scope ->> 'category'), ''), 'All') = 'All' THEN TRUE
        ELSE FALSE
      END
    );
$$;
REVOKE ALL ON FUNCTION public.catalog_scope(jsonb) FROM PUBLIC, anon, authenticated;

-- Helper validation for brand/category consistency in bulk pricing counts and previews.
CREATE OR REPLACE FUNCTION public._validate_catalog_scope(p_scope jsonb)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_brand_id uuid := NULLIF(TRIM(COALESCE(p_scope ->> 'brand_id', '')), '')::uuid;
  v_cat_id   uuid := NULLIF(TRIM(COALESCE(p_scope ->> 'category_id', '')), '')::uuid;
  v_cat      public.catalog_categories%ROWTYPE;
BEGIN
  IF v_cat_id IS NOT NULL THEN
    SELECT * INTO v_cat FROM public.catalog_categories WHERE id = v_cat_id;
    IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'Category not found or archived';
    END IF;
    IF v_brand_id IS NOT NULL AND v_cat.brand_id IS DISTINCT FROM v_brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category does not belong to selected brand';
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._validate_catalog_scope(jsonb) FROM PUBLIC, anon, authenticated;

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

-- Updated preview_catalog accepting category_id UUID alongside brand_id/series_id/variant_id/category.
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
    IF jsonb_typeof(scope) IS DISTINCT FROM 'object'
       OR scope - ARRAY['brand_id', 'series_id', 'variant_id', 'category', 'category_id'] <> '{}'
       OR scope = '{}' THEN
      RAISE EXCEPTION 'Explicit catalog scope required';
    END IF;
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

-- Updated publish_catalog: tag bulk discount writes with source_kind = 'BULK'
-- (so individual PRODUCT discount removal never deactivates bulk pricing!)
-- and enforce active admin authorization for kind = 'discount'.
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
      INSERT INTO public.discount_rate_history (variant_id, rate_pct, effective_from, set_by, source_kind)
      SELECT id, (p_request ->> 'rate')::numeric, effective, auth.uid(), 'BULK'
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

-- Helper for lightweight catalog revision checks (cross-device freshness).
CREATE OR REPLACE FUNCTION public.get_catalog_revision()
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN auth.uid() IS NOT NULL AND COALESCE(public.is_active_user(), FALSE)
      THEN (SELECT revision FROM public.catalog_revision WHERE singleton IS TRUE)
    ELSE NULL::bigint
  END;
$$;

-- ── Explicit Grants & Revocations ────────────────────────────

REVOKE ALL ON FUNCTION public.diagnose_deactivated_bulk_discounts() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_category_series_products_page(uuid, uuid, uuid, text, int, int, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_category_series_product_ids(uuid, uuid, uuid, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_brand_products_for_picker_page(uuid, uuid, uuid, text, int, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_brand_product_ids_for_picker(uuid, uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_catalog_revision() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.catalog_count(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_catalog(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.publish_catalog(uuid, jsonb) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.diagnose_deactivated_bulk_discounts() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_category_series_products_page(uuid, uuid, uuid, text, int, int, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_category_series_product_ids(uuid, uuid, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_brand_products_for_picker_page(uuid, uuid, uuid, text, int, int) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_brand_product_ids_for_picker(uuid, uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_catalog_revision() TO authenticated;
GRANT EXECUTE ON FUNCTION public.catalog_count(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_catalog(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_catalog(uuid, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
