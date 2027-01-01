-- ============================================================
-- 056_catalog_categories_rpc_and_hardening.sql
-- Category Management, Discount Previews, Query RPCs, Product
-- Save/Import Integration, and Authorization Hardening
-- (forward-only migration preserving 001-055).
-- ============================================================

BEGIN;

-- ── 1. Discount Preview & Operation Tables ───────────────────

CREATE TABLE IF NOT EXISTS public.catalog_discount_previews (
  token        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor        uuid NOT NULL REFERENCES auth.users(id),
  revision     bigint NOT NULL,
  category_id  uuid NOT NULL REFERENCES public.catalog_categories(id),
  rate_pct     numeric(5,2) NOT NULL,
  expires_at   timestamptz,
  preview_exp  timestamptz NOT NULL DEFAULT (clock_timestamp() + interval '30 minutes'),
  summary_json jsonb NOT NULL,
  committed_at timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.catalog_discount_operations (
  actor        uuid NOT NULL REFERENCES auth.users(id),
  operation_id text NOT NULL,
  category_id  uuid NOT NULL,
  rate_pct     numeric(5,2) NOT NULL,
  result_json  jsonb NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (actor, operation_id)
);

ALTER TABLE public.catalog_discount_previews ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.catalog_discount_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.catalog_discount_previews FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.catalog_discount_operations FROM PUBLIC, anon, authenticated;

-- ── 2. Category Management RPCs (Active Admin Only) ──────────

CREATE OR REPLACE FUNCTION public.save_catalog_category(
  p_id                    uuid DEFAULT NULL,
  p_expected_version      bigint DEFAULT NULL,
  p_brand_id              uuid DEFAULT NULL,
  p_name                  text DEFAULT NULL,
  p_description           text DEFAULT NULL,
  p_image_url             text DEFAULT NULL,
  p_icon_key              text DEFAULT NULL,
  p_sort_order            int DEFAULT 100,
  p_is_published          boolean DEFAULT TRUE,
  p_variant_ids           uuid[] DEFAULT NULL,
  p_initial_discount_pct  numeric DEFAULT NULL,
  p_operation_id          text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_cat   public.catalog_categories%ROWTYPE;
  v_name  text := NULLIF(TRIM(COALESCE(p_name, '')), '');
  v_vid   uuid;
  v_cnt   int := 0;
  v_op    text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  IF p_initial_discount_pct IS NOT NULL THEN
    IF p_initial_discount_pct < 0 OR p_initial_discount_pct > 100
       OR p_initial_discount_pct <> ROUND(p_initial_discount_pct, 2) THEN
      RAISE EXCEPTION 'Discount rate must be between 0 and 100 with at most 2 decimals';
    END IF;
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF p_id IS NULL THEN
    IF p_brand_id IS NULL OR v_name IS NULL THEN
      RAISE EXCEPTION 'Brand and category name are required';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.brands WHERE id = p_brand_id AND archived_at IS NULL) THEN
      RAISE EXCEPTION 'Brand is missing or archived';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.catalog_categories
      WHERE brand_id = p_brand_id
        AND archived_at IS NULL
        AND normalized_name = LOWER(REGEXP_REPLACE(v_name, '[[:space:]]+', ' ', 'g'))
    ) THEN
      RAISE EXCEPTION 'DUPLICATE_CATEGORY: A category named "%" already exists in this brand', v_name;
    END IF;

    INSERT INTO public.catalog_categories (
      brand_id, name, description, image_url, icon_key,
      sort_order, is_published, created_by, updated_by
    )
    VALUES (
      p_brand_id, v_name, NULLIF(TRIM(p_description), ''), NULLIF(TRIM(p_image_url), ''),
      NULLIF(TRIM(p_icon_key), ''), COALESCE(p_sort_order, 100), COALESCE(p_is_published, TRUE),
      v_uid, v_uid
    )
    RETURNING * INTO v_cat;

    IF p_variant_ids IS NOT NULL AND cardinality(p_variant_ids) > 0 THEN
      FOREACH v_vid IN ARRAY (SELECT ARRAY(SELECT DISTINCT unnest(p_variant_ids))) LOOP
        IF NOT EXISTS (
          SELECT 1 FROM public.variants v
          JOIN public.series s ON s.id = v.series_id
          WHERE v.id = v_vid AND s.brand_id = p_brand_id AND v.archived_at IS NULL
        ) THEN
          RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Product % does not belong to this brand or is archived', v_vid;
        END IF;
        INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
        VALUES (v_cat.id, v_vid, v_uid)
        ON CONFLICT DO NOTHING;
        v_cnt := v_cnt + 1;
      END LOOP;
    END IF;

    IF p_initial_discount_pct IS NOT NULL THEN
      INSERT INTO public.category_discount_schedule (category_id, rate_pct, effective_from, set_by, operation_id)
      VALUES (v_cat.id, p_initial_discount_pct, clock_timestamp(), v_uid, v_op);
    END IF;
  ELSE
    SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_id FOR UPDATE;
    IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'Category not found or archived';
    END IF;
    IF p_expected_version IS NOT NULL AND v_cat.catalog_version IS DISTINCT FROM p_expected_version THEN
      RAISE EXCEPTION 'STALE_CATEGORY: Category was modified; refresh and retry';
    END IF;
    IF v_name IS NULL THEN
      v_name := v_cat.name;
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.catalog_categories
      WHERE brand_id = v_cat.brand_id
        AND id <> v_cat.id
        AND archived_at IS NULL
        AND normalized_name = LOWER(REGEXP_REPLACE(v_name, '[[:space:]]+', ' ', 'g'))
    ) THEN
      RAISE EXCEPTION 'DUPLICATE_CATEGORY: A category named "%" already exists in this brand', v_name;
    END IF;
    IF v_cat.system_key = 'ALL' AND p_is_published IS FALSE THEN
      RAISE EXCEPTION 'All Products category cannot be hidden';
    END IF;

    -- Note: Changing is_published NEVER touches category_discount_schedule.
    UPDATE public.catalog_categories
       SET name = v_name,
           description = CASE WHEN p_description IS NULL THEN description ELSE NULLIF(TRIM(p_description), '') END,
           image_url = CASE WHEN p_image_url IS NULL THEN image_url ELSE NULLIF(TRIM(p_image_url), '') END,
           icon_key = CASE WHEN p_icon_key IS NULL THEN icon_key ELSE NULLIF(TRIM(p_icon_key), '') END,
           sort_order = COALESCE(p_sort_order, sort_order),
           is_published = CASE WHEN v_cat.system_key = 'ALL' THEN TRUE ELSE COALESCE(p_is_published, is_published) END,
           updated_by = v_uid
     WHERE id = v_cat.id
    RETURNING * INTO v_cat;
  END IF;

  RETURN jsonb_build_object(
    'id', v_cat.id,
    'brand_id', v_cat.brand_id,
    'system_key', v_cat.system_key,
    'name', v_cat.name,
    'description', v_cat.description,
    'image_url', v_cat.image_url,
    'icon_key', v_cat.icon_key,
    'sort_order', v_cat.sort_order,
    'is_published', v_cat.is_published,
    'catalog_version', v_cat.catalog_version,
    'assigned_count', v_cnt
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.manage_category_products(
  p_category_id        uuid,
  p_add_variant_ids    uuid[] DEFAULT '{}'::uuid[],
  p_remove_variant_ids uuid[] DEFAULT '{}'::uuid[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_cat     public.catalog_categories%ROWTYPE;
  v_vid     uuid;
  v_added   int := 0;
  v_removed int := 0;
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id FOR UPDATE;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;
  IF v_cat.system_key = 'ALL' THEN
    RAISE EXCEPTION 'All Products membership is automatic and cannot be manually changed';
  END IF;

  IF p_add_variant_ids IS NOT NULL AND cardinality(p_add_variant_ids) > 0 THEN
    FOREACH v_vid IN ARRAY (SELECT ARRAY(SELECT DISTINCT unnest(p_add_variant_ids))) LOOP
      IF NOT EXISTS (
        SELECT 1 FROM public.variants v
        JOIN public.series s ON s.id = v.series_id
        WHERE v.id = v_vid AND s.brand_id = v_cat.brand_id AND v.archived_at IS NULL
      ) THEN
        RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Product % does not belong to brand or is archived', v_vid;
      END IF;
      INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
      VALUES (v_cat.id, v_vid, v_uid)
      ON CONFLICT DO NOTHING;
      IF FOUND THEN v_added := v_added + 1; END IF;
    END LOOP;
  END IF;

  IF p_remove_variant_ids IS NOT NULL AND cardinality(p_remove_variant_ids) > 0 THEN
    DELETE FROM public.catalog_category_products
     WHERE category_id = v_cat.id
       AND variant_id = ANY(p_remove_variant_ids);
    GET DIAGNOSTICS v_removed = ROW_COUNT;
  END IF;

  -- Note: Membership changes NEVER rewrite category_discount_schedule.pricing_revision.
  RETURN jsonb_build_object(
    'category_id', v_cat.id,
    'added_count', v_added,
    'removed_count', v_removed
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.set_category_visibility(
  p_category_id  uuid,
  p_is_published boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat public.catalog_categories%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id FOR UPDATE;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;
  IF v_cat.system_key = 'ALL' AND p_is_published IS NOT TRUE THEN
    RAISE EXCEPTION 'All Products category cannot be hidden';
  END IF;

  -- Visibility is explicitly decoupled from pricing activation.
  UPDATE public.catalog_categories
     SET is_published = COALESCE(p_is_published, TRUE),
         updated_by = auth.uid()
   WHERE id = v_cat.id
  RETURNING * INTO v_cat;

  RETURN jsonb_build_object(
    'id', v_cat.id,
    'is_published', v_cat.is_published,
    'catalog_version', v_cat.catalog_version,
    'pricing_unchanged', TRUE
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.reorder_catalog_categories(
  p_brand_id    uuid,
  p_ordered_ids uuid[]
)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cid uuid;
  v_idx int := 0;
  v_cnt int := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF p_brand_id IS NULL OR COALESCE(cardinality(p_ordered_ids), 0) = 0 THEN
    RAISE EXCEPTION 'Brand and ordered category IDs are required';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  FOREACH v_cid IN ARRAY p_ordered_ids LOOP
    v_idx := v_idx + 10;
    UPDATE public.catalog_categories
       SET sort_order = CASE WHEN system_key = 'ALL' THEN 0 ELSE v_idx END,
           updated_by = auth.uid()
     WHERE id = v_cid AND brand_id = p_brand_id AND archived_at IS NULL;
    IF FOUND THEN v_cnt := v_cnt + 1; END IF;
  END LOOP;

  RETURN v_cnt;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_archive_category(p_category_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat      public.catalog_categories%ROWTYPE;
  v_rows     jsonb := '[]'::jsonb;
  v_v        record;
  v_curr     record;
  v_after    record;
  v_chg_cnt  int := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or already archived';
  END IF;
  IF v_cat.system_key = 'ALL' THEN
    RAISE EXCEPTION 'All Products category cannot be archived';
  END IF;

  FOR v_v IN
    SELECT v.id, v.name, v.sku, v.mrp, s.brand_id
    FROM public.catalog_category_products cp
    JOIN public.variants v ON v.id = cp.variant_id
    JOIN public.series s ON s.id = v.series_id
    WHERE cp.category_id = v_cat.id AND v.archived_at IS NULL
    ORDER BY v.name, v.id
  LOOP
    SELECT * INTO v_curr FROM public.resolve_variant_standard_discount(v_v.id, statement_timestamp());
    -- Simulate removing this category's discount rule
    SELECT * INTO v_after
    FROM (
      WITH candidates AS (
        SELECT d.rate_pct::numeric(5,2) AS rate_pct, d.source_kind::text AS source_type,
               d.id AS source_id,
               CASE WHEN d.source_kind = 'BULK' THEN 'Bulk Product Discount' ELSE 'Individual Product' END AS source_name,
               d.pricing_revision, d.effective_from
        FROM public.discount_rate_history d
        WHERE d.variant_id = v_v.id AND d.is_active IS TRUE AND d.effective_from <= statement_timestamp()
        UNION ALL
        SELECT cd.rate_pct::numeric(5,2),
               CASE WHEN c.system_key = 'ALL' THEN 'BRAND_ALL' ELSE 'CATEGORY' END,
               c.id, c.name, cd.pricing_revision, cd.effective_from
        FROM public.catalog_categories c
        JOIN public.category_discount_schedule cd
          ON cd.category_id = c.id AND cd.is_active IS TRUE
         AND cd.effective_from <= statement_timestamp()
         AND (cd.expires_at IS NULL OR cd.expires_at > statement_timestamp())
        WHERE c.brand_id = v_v.brand_id
          AND c.archived_at IS NULL
          AND c.id <> v_cat.id
          AND (c.system_key = 'ALL' OR EXISTS (
            SELECT 1 FROM public.catalog_category_products cp2
            WHERE cp2.category_id = c.id AND cp2.variant_id = v_v.id
          ))
      )
      SELECT * FROM candidates ORDER BY pricing_revision DESC, effective_from DESC, source_id DESC LIMIT 1
    ) q;

    IF COALESCE(v_curr.rate_pct, 0) IS DISTINCT FROM COALESCE(v_after.rate_pct, 0) THEN
      v_chg_cnt := v_chg_cnt + 1;
    END IF;
    v_rows := v_rows || jsonb_build_array(jsonb_build_object(
      'variant_id', v_v.id,
      'name', v_v.name,
      'sku', v_v.sku,
      'mrp', v_v.mrp,
      'current_discount_pct', COALESCE(v_curr.rate_pct, 0),
      'after_discount_pct', COALESCE(v_after.rate_pct, 0),
      'after_source', COALESCE(v_after.source_name, 'None')
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'category_id', v_cat.id,
    'name', v_cat.name,
    'member_count', jsonb_array_length(v_rows),
    'price_change_count', v_chg_cnt,
    'rows', v_rows
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.archive_catalog_category(
  p_category_id      uuid,
  p_expected_version bigint DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat public.catalog_categories%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id FOR UPDATE;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or already archived';
  END IF;
  IF v_cat.system_key = 'ALL' THEN
    RAISE EXCEPTION 'All Products category cannot be archived';
  END IF;
  IF p_expected_version IS NOT NULL AND v_cat.catalog_version IS DISTINCT FROM p_expected_version THEN
    RAISE EXCEPTION 'STALE_CATEGORY: Category changed; refresh and retry';
  END IF;

  PERFORM set_config('app.catalog_archive', '1', TRUE);
  UPDATE public.catalog_categories
     SET archived_at = clock_timestamp(),
         updated_by = auth.uid()
   WHERE id = v_cat.id;
  PERFORM set_config('app.catalog_archive', '0', TRUE);

  -- Deactivate active discount rules so restoring months later never silently surprises pricing.
  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.category_discount_schedule
     SET is_active = FALSE,
         removed_at = clock_timestamp(),
         removed_by = auth.uid()
   WHERE category_id = v_cat.id AND is_active IS TRUE;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  RETURN jsonb_build_object('id', v_cat.id, 'archived', TRUE);
END;
$$;

CREATE OR REPLACE FUNCTION public.restore_catalog_category(p_category_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat public.catalog_categories%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id FOR UPDATE;
  IF NOT FOUND OR v_cat.archived_at IS NULL THEN
    RAISE EXCEPTION 'Archived category not found';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.catalog_categories
    WHERE brand_id = v_cat.brand_id
      AND id <> v_cat.id
      AND archived_at IS NULL
      AND normalized_name = v_cat.normalized_name
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_CATEGORY: An active category named "%" already exists in this brand', v_cat.name;
  END IF;

  PERFORM set_config('app.catalog_restore', '1', TRUE);
  UPDATE public.catalog_categories
     SET archived_at = NULL,
         updated_by = auth.uid()
   WHERE id = v_cat.id;
  PERFORM set_config('app.catalog_restore', '0', TRUE);

  RETURN jsonb_build_object('id', v_cat.id, 'restored', TRUE);
END;
$$;

-- ── 3. Category Discount Preview, Commit & Removal RPCs ──────

CREATE OR REPLACE FUNCTION public.preview_category_discount(
  p_category_id uuid,
  p_rate_pct    numeric,
  p_expires_at  timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat         public.catalog_categories%ROWTYPE;
  v_rev         bigint;
  v_curr_cat_r  numeric(5,2);
  v_v           record;
  v_curr        record;
  v_old_sell    numeric;
  v_new_sell    numeric;
  v_rows        jsonb := '[]'::jsonb;
  v_affected    int := 0;
  v_inc_cnt     int := 0;
  v_dec_cnt     int := 0;
  v_same_cnt    int := 0;
  v_ovr_cnt     int := 0;
  v_token       uuid;
  v_summary     jsonb;
  v_preview_exp timestamptz;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF p_rate_pct IS NULL OR p_rate_pct < 0 OR p_rate_pct > 100 OR p_rate_pct <> ROUND(p_rate_pct, 2) THEN
    RAISE EXCEPTION 'Discount rate must be between 0 and 100 with at most 2 decimals';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR SHARE;

  SELECT cd.rate_pct INTO v_curr_cat_r
  FROM public.category_discount_schedule cd
  WHERE cd.category_id = v_cat.id
    AND cd.is_active IS TRUE
    AND cd.effective_from <= statement_timestamp()
    AND (cd.expires_at IS NULL OR cd.expires_at > statement_timestamp())
  ORDER BY cd.pricing_revision DESC, cd.id DESC
  LIMIT 1;

  FOR v_v IN
    SELECT v.id, v.name, v.sku, v.mrp
    FROM public.variants v
    JOIN public.series s ON s.id = v.series_id
    WHERE s.brand_id = v_cat.brand_id
      AND v.archived_at IS NULL
      AND v.is_active IS TRUE
      AND (v_cat.system_key = 'ALL' OR EXISTS (
        SELECT 1 FROM public.catalog_category_products cp
        WHERE cp.category_id = v_cat.id AND cp.variant_id = v.id
      ))
    ORDER BY v.name, v.id
  LOOP
    SELECT * INTO v_curr FROM public.resolve_variant_standard_discount(v_v.id, statement_timestamp());
    v_old_sell := ROUND(v_v.mrp * (1 - COALESCE(v_curr.rate_pct, 0) / 100.0), 2);
    v_new_sell := ROUND(v_v.mrp * (1 - p_rate_pct / 100.0), 2);
    v_affected := v_affected + 1;

    IF v_new_sell > v_old_sell THEN
      v_inc_cnt := v_inc_cnt + 1;
    ELSIF v_new_sell < v_old_sell THEN
      v_dec_cnt := v_dec_cnt + 1;
    ELSE
      v_same_cnt := v_same_cnt + 1;
    END IF;

    IF COALESCE(v_curr.source_type, '') IN ('PRODUCT', 'BULK') THEN
      v_ovr_cnt := v_ovr_cnt + 1;
    END IF;

    v_rows := v_rows || jsonb_build_array(jsonb_build_object(
      'variant_id', v_v.id,
      'name', v_v.name,
      'sku', v_v.sku,
      'mrp', v_v.mrp,
      'current_discount_pct', COALESCE(v_curr.rate_pct, 0),
      'current_source', COALESCE(v_curr.source_name, 'None'),
      'current_selling_price', v_old_sell,
      'proposed_discount_pct', p_rate_pct,
      'proposed_source', v_cat.name,
      'proposed_selling_price', v_new_sell
    ));
  END LOOP;

  v_summary := jsonb_build_object(
    'revision', v_rev,
    'category_id', v_cat.id,
    'category_name', v_cat.name,
    'current_category_discount_pct', v_curr_cat_r,
    'new_discount_pct', p_rate_pct,
    'expires_at', p_expires_at,
    'affected_count', v_affected,
    'price_increase_count', v_inc_cnt,
    'price_decrease_count', v_dec_cnt,
    'unchanged_count', v_same_cnt,
    'override_affected_count', v_ovr_cnt,
    'rows', v_rows
  );

  INSERT INTO public.catalog_discount_previews (actor, revision, category_id, rate_pct, expires_at, summary_json)
  VALUES (auth.uid(), v_rev, v_cat.id, p_rate_pct, p_expires_at, v_summary)
  RETURNING token, preview_exp INTO v_token, v_preview_exp;

  RETURN v_summary || jsonb_build_object('preview_token', v_token, 'preview_expires_at', v_preview_exp);
END;
$$;

CREATE OR REPLACE FUNCTION public.commit_category_discount_from_preview(
  p_operation_id  text,
  p_preview_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_op       text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_prev     public.catalog_discount_previews%ROWTYPE;
  v_existing public.catalog_discount_operations%ROWTYPE;
  v_rev      bigint;
  v_cat      public.catalog_categories%ROWTYPE;
  v_row      public.category_discount_schedule%ROWTYPE;
  v_result   jsonb;
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF v_op IS NULL OR p_preview_token IS NULL THEN
    RAISE EXCEPTION 'Operation ID and preview token are required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('catalog_disc_op:' || v_uid::text || ':' || v_op));

  SELECT * INTO v_prev FROM public.catalog_discount_previews WHERE token = p_preview_token FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PREVIEW_NOT_FOUND: Discount preview token does not exist';
  END IF;
  IF v_prev.actor IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Forbidden: preview token belongs to another administrator' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing
  FROM public.catalog_discount_operations
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing.category_id IS DISTINCT FROM v_prev.category_id
       OR v_existing.rate_pct IS DISTINCT FROM v_prev.rate_pct THEN
      RAISE EXCEPTION 'DISCOUNT_CONFLICT: operation ID already used with a different discount change';
    END IF;
    RETURN v_existing.result_json || jsonb_build_object('replayed', TRUE);
  END IF;

  IF v_prev.committed_at IS NOT NULL THEN
    RAISE EXCEPTION 'PREVIEW_ALREADY_USED: Run a fresh preview before applying discount again';
  END IF;
  IF v_prev.preview_exp <= clock_timestamp() THEN
    RAISE EXCEPTION 'PREVIEW_EXPIRED: Discount preview expired; preview again';
  END IF;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF v_rev IS DISTINCT FROM v_prev.revision THEN
    RAISE EXCEPTION 'STALE_PREVIEW: Catalog or pricing changed since preview. Preview again.';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = v_prev.category_id FOR SHARE;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;

  INSERT INTO public.category_discount_schedule (
    category_id, rate_pct, effective_from, expires_at, set_by, operation_id
  )
  VALUES (
    v_cat.id, v_prev.rate_pct, clock_timestamp(), v_prev.expires_at, v_uid, v_op
  )
  RETURNING * INTO v_row;

  v_result := jsonb_build_object(
    'operation_id', v_op,
    'discount_id', v_row.id,
    'category_id', v_cat.id,
    'rate_pct', v_row.rate_pct,
    'pricing_revision', v_row.pricing_revision,
    'affected_count', v_prev.summary_json -> 'affected_count',
    'replayed', FALSE
  );

  UPDATE public.catalog_discount_previews SET committed_at = clock_timestamp() WHERE token = p_preview_token;

  INSERT INTO public.catalog_discount_operations (actor, operation_id, category_id, rate_pct, result_json)
  VALUES (v_uid, v_op, v_cat.id, v_row.rate_pct, v_result);

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_category_discount(
  p_category_id  uuid,
  p_operation_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat     public.catalog_categories%ROWTYPE;
  v_removed int := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Category not found';
  END IF;

  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.category_discount_schedule
     SET is_active = FALSE,
         removed_at = clock_timestamp(),
         removed_by = auth.uid()
   WHERE category_id = v_cat.id
     AND is_active IS TRUE;
  GET DIAGNOSTICS v_removed = ROW_COUNT;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  RETURN jsonb_build_object(
    'category_id', v_cat.id,
    'deactivated_count', v_removed
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_category_discount_history(p_category_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.require_accounts();

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', cd.id,
    'category_id', cd.category_id,
    'rate_pct', cd.rate_pct,
    'pricing_revision', cd.pricing_revision,
    'effective_from', cd.effective_from,
    'expires_at', cd.expires_at,
    'is_active', cd.is_active,
    'removed_at', cd.removed_at,
    'created_at', cd.created_at,
    'set_by', cd.set_by,
    'rate_state', CASE
      WHEN cd.is_active IS NOT TRUE THEN 'Removed'
      WHEN cd.effective_from > statement_timestamp() THEN 'Scheduled'
      WHEN cd.expires_at IS NOT NULL AND cd.expires_at <= statement_timestamp() THEN 'Expired'
      WHEN cd.id = (
        SELECT h.id FROM public.category_discount_schedule h
        WHERE h.category_id = cd.category_id
          AND h.is_active IS TRUE
          AND h.effective_from <= statement_timestamp()
          AND (h.expires_at IS NULL OR h.expires_at > statement_timestamp())
        ORDER BY h.pricing_revision DESC, h.id DESC LIMIT 1
      ) THEN 'Current'
      ELSE 'Previous'
    END
  ) ORDER BY cd.pricing_revision DESC, cd.id DESC), '[]'::jsonb)
  INTO v_out
  FROM public.category_discount_schedule cd
  WHERE cd.category_id = p_category_id;

  RETURN v_out;
END;
$$;

-- ── 4. Individual Product Discount RPCs ──────────────────────

CREATE OR REPLACE FUNCTION public.set_variant_individual_discount(
  p_variant_id   uuid,
  p_rate_pct     numeric,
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
        'replayed', TRUE
      );
    END IF;
  END IF;

  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF NOT EXISTS (SELECT 1 FROM public.variants WHERE id = p_variant_id AND archived_at IS NULL) THEN
    RAISE EXCEPTION 'Product not found or archived';
  END IF;

  INSERT INTO public.discount_rate_history (
    variant_id, rate_pct, effective_from, set_by, operation_id, source_kind
  )
  VALUES (
    p_variant_id, p_rate_pct, clock_timestamp(), v_uid, v_op, 'PRODUCT'
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'discount_id', v_row.id,
    'variant_id', v_row.variant_id,
    'rate_pct', v_row.rate_pct,
    'pricing_revision', v_row.pricing_revision,
    'replayed', FALSE
  );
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

  PERFORM set_config('app.trusted_discount_write', '1', TRUE);
  UPDATE public.discount_rate_history
     SET is_active = FALSE,
         removed_at = clock_timestamp(),
         removed_by = auth.uid()
   WHERE variant_id = p_variant_id
     AND is_active IS TRUE;
  GET DIAGNOSTICS v_removed = ROW_COUNT;
  PERFORM set_config('app.trusted_discount_write', '0', TRUE);

  SELECT * INTO v_next FROM public.resolve_variant_standard_discount(p_variant_id, statement_timestamp());

  RETURN jsonb_build_object(
    'variant_id', p_variant_id,
    'deactivated_count', v_removed,
    'effective_discount_pct', COALESCE(v_next.rate_pct, 0),
    'effective_source', COALESCE(v_next.source_name, 'None')
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_variant_discount_context(p_variant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_v        record;
  v_eff      record;
  v_ind      record;
  v_cats     jsonb;
  v_hist     jsonb;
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

  SELECT * INTO v_eff FROM public.resolve_variant_standard_discount(p_variant_id, statement_timestamp());

  SELECT d.id, d.rate_pct, d.pricing_revision, d.effective_from
    INTO v_ind
  FROM public.discount_rate_history d
  WHERE d.variant_id = p_variant_id
    AND d.is_active IS TRUE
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
    'categories', v_cats,
    'history', v_hist
  );
END;
$$;

-- ── 5. Catalog Browse & Query RPCs (All Roles, Indexed, Safe) ─

CREATE OR REPLACE FUNCTION public.get_brand_categories(p_brand_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin      boolean := COALESCE(public.is_admin(), FALSE);
  v_is_staff      boolean := COALESCE(public.is_admin() OR public.is_accountant(), FALSE);
  v_show_disc     boolean;
  v_out           jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user(), FALSE) THEN
    RAISE EXCEPTION 'Unauthorized: active user required' USING ERRCODE = '42501';
  END IF;

  v_show_disc := v_is_staff
    OR public.get_my_role() <> 'customer'
    OR COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE);

  WITH cats AS (
    SELECT c.*
    FROM public.catalog_categories c
    WHERE c.brand_id = p_brand_id
      AND c.archived_at IS NULL
      AND (v_is_admin OR c.is_published IS TRUE)
    ORDER BY
      CASE WHEN c.system_key = 'ALL' THEN 0 ELSE 1 END,
      c.sort_order,
      LOWER(c.name),
      c.id
  ),
  cat_stats AS (
    SELECT
      c.id AS category_id,
      COUNT(DISTINCT v.id)::int AS product_count,
      MIN(CASE WHEN v_show_disc THEN public.resolve_variant_discount_rate(v.id, statement_timestamp()) END) AS min_rate,
      MAX(CASE WHEN v_show_disc THEN public.resolve_variant_discount_rate(v.id, statement_timestamp()) END) AS max_rate
    FROM cats c
    LEFT JOIN public.series s
      ON s.brand_id = c.brand_id AND s.archived_at IS NULL
    LEFT JOIN public.variants v
      ON v.series_id = s.id
     AND v.archived_at IS NULL
     AND (v_is_admin OR v.is_active IS TRUE)
     AND (
       c.system_key = 'ALL'
       OR EXISTS (
         SELECT 1 FROM public.catalog_category_products cp
         WHERE cp.category_id = c.id AND cp.variant_id = v.id
       )
     )
    GROUP BY c.id
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', c.id,
    'brand_id', c.brand_id,
    'system_key', c.system_key,
    'name', c.name,
    'description', c.description,
    'image_url', c.image_url,
    'icon_key', c.icon_key,
    'sort_order', c.sort_order,
    'is_published', c.is_published,
    'catalog_version', c.catalog_version,
    'product_count', COALESCE(st.product_count, 0),
    'configured_discount_pct', CASE WHEN v_is_staff THEN cd.rate_pct ELSE NULL END,
    'configured_discount_revision', CASE WHEN v_is_staff THEN cd.pricing_revision ELSE NULL END,
    'discount_display_label', CASE
      WHEN NOT v_show_disc OR COALESCE(st.product_count, 0) = 0 THEN NULL
      WHEN COALESCE(st.max_rate, 0) <= 0 THEN NULL
      WHEN st.min_rate = st.max_rate THEN TRIM(TRAILING '.' FROM TRIM(TRAILING '0' FROM st.max_rate::text)) || '% OFF'
      ELSE 'Up to ' || TRIM(TRAILING '.' FROM TRIM(TRAILING '0' FROM st.max_rate::text)) || '% OFF'
    END
  ) ORDER BY
    CASE WHEN c.system_key = 'ALL' THEN 0 ELSE 1 END,
    c.sort_order,
    LOWER(c.name),
    c.id
  ), '[]'::jsonb)
  INTO v_out
  FROM cats c
  LEFT JOIN cat_stats st ON st.category_id = c.id
  LEFT JOIN LATERAL (
    SELECT rate_pct, pricing_revision
    FROM public.category_discount_schedule d
    WHERE d.category_id = c.id
      AND d.is_active IS TRUE
      AND d.effective_from <= statement_timestamp()
      AND (d.expires_at IS NULL OR d.expires_at > statement_timestamp())
    ORDER BY d.pricing_revision DESC, d.id DESC
    LIMIT 1
  ) cd ON TRUE;

  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_category_series(
  p_category_id uuid,
  p_brand_id    uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin boolean := COALESCE(public.is_admin(), FALSE);
  v_cat      public.catalog_categories%ROWTYPE;
  v_out      jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user(), FALSE) THEN
    RAISE EXCEPTION 'Unauthorized: active user required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = p_category_id;
  IF NOT FOUND OR v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Category not found or archived';
  END IF;
  IF p_brand_id IS NOT NULL AND v_cat.brand_id IS DISTINCT FROM p_brand_id THEN
    RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category does not belong to the requested brand';
  END IF;
  IF NOT v_is_admin AND v_cat.is_published IS NOT TRUE THEN
    RAISE EXCEPTION 'Category is not published';
  END IF;

  WITH series_counts AS (
    SELECT
      s.id,
      s.brand_id,
      s.name,
      s.hero_image_url,
      s.category,
      s.created_at,
      COUNT(DISTINCT v.id)::int AS product_count
    FROM public.series s
    LEFT JOIN public.variants v
      ON v.series_id = s.id
     AND v.archived_at IS NULL
     AND (v_is_admin OR v.is_active IS TRUE)
     AND (
       v_cat.system_key = 'ALL'
       OR EXISTS (
         SELECT 1 FROM public.catalog_category_products cp
         WHERE cp.category_id = v_cat.id AND cp.variant_id = v.id
       )
     )
    WHERE s.brand_id = v_cat.brand_id
      AND s.archived_at IS NULL
    GROUP BY s.id, s.brand_id, s.name, s.hero_image_url, s.category, s.created_at
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', sc.id,
    'brand_id', sc.brand_id,
    'name', sc.name,
    'hero_image_url', sc.hero_image_url,
    'category', sc.category,
    'created_at', sc.created_at,
    'product_count', sc.product_count
  ) ORDER BY LOWER(sc.name), sc.id), '[]'::jsonb)
  INTO v_out
  FROM series_counts sc
  WHERE v_is_admin OR sc.product_count > 0;

  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_category_series_products(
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
  v_limit     int  := GREATEST(1, LEAST(COALESCE(p_page_size, 50), 250));
  v_offset    int  := GREATEST(COALESCE(p_page, 0), 0) * v_limit;
  v_out       jsonb;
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

  v_show_disc := v_is_staff
    OR public.get_my_role() <> 'customer'
    OR COALESCE((SELECT customer_show_discounts FROM public.app_settings LIMIT 1), TRUE);

  SELECT COALESCE(jsonb_agg(item ORDER BY LOWER(item ->> 'name'), item ->> 'id'), '[]'::jsonb)
  INTO v_out
  FROM (
    SELECT jsonb_build_object(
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
        WHEN v_show_disc THEN public.resolve_variant_discount_rate(v.id, statement_timestamp())
        ELSE 0::numeric(5,2)
      END,
      'series', jsonb_build_object('name', v_series.name, 'hero_image_url', v_series.hero_image_url),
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
    LIMIT v_limit + 1 OFFSET v_offset
  ) sub;

  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_brand_products_for_picker(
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
  v_limit  int  := GREATEST(1, LEAST(COALESCE(p_page_size, 100), 250));
  v_offset int  := GREATEST(COALESCE(p_page, 0), 0) * v_limit;
  v_out    jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(item ORDER BY LOWER(item ->> 'series_name'), LOWER(item ->> 'name'), item ->> 'id'), '[]'::jsonb)
  INTO v_out
  FROM (
    SELECT jsonb_build_object(
      'id', v.id,
      'series_id', v.series_id,
      'series_name', s.name,
      'name', v.name,
      'sku', v.sku,
      'mrp', v.mrp,
      'current_discount_rate', public.resolve_variant_discount_rate(v.id, statement_timestamp()),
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
          SELECT 1 FROM public.catalog_category_products cp
          WHERE cp.category_id = p_category_id AND cp.variant_id = v.id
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

  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_product_categories_discount(
  p_brand_id        uuid,
  p_category_ids    uuid[] DEFAULT '{}'::uuid[],
  p_mrp             numeric DEFAULT NULL,
  p_individual_rate numeric DEFAULT NULL,
  p_variant_id      uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_res record;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_res
  FROM public.resolve_discount_preview_for_categories(
    p_brand_id, p_category_ids, p_variant_id, p_individual_rate, statement_timestamp()
  );

  RETURN jsonb_build_object(
    'rate_pct', COALESCE(v_res.rate_pct, 0),
    'source_type', COALESCE(v_res.source_type, 'NONE'),
    'source_id', v_res.source_id,
    'source_name', COALESCE(v_res.source_name, 'None'),
    'pricing_revision', v_res.pricing_revision,
    'effective_from', v_res.effective_from,
    'selling_price', CASE
      WHEN p_mrp IS NOT NULL AND p_mrp >= 0
        THEN ROUND(p_mrp * (1 - COALESCE(v_res.rate_pct, 0) / 100.0), 2)
      ELSE NULL
    END
  );
END;
$$;

-- ── 6. Update save_catalog_variant (Never auto-inserts 0%!) ─
-- Drop legacy 4-arg overload so 4-arg calls bind unambiguously to the 6-arg version with defaults.
DROP FUNCTION IF EXISTS public.save_catalog_variant(uuid, bigint, jsonb, jsonb);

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
BEGIN
  PERFORM public.require_accounts();
  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF NULLIF(TRIM(p_data ->> 'name'), '') IS NULL
     OR (p_id IS NULL AND sku_value IS NULL)
     OR price IS NULL OR price < 0 OR price >= 'Infinity'::numeric
     OR price <> ROUND(price, 2)
     OR (price = 0 AND (NOT public.is_admin() OR reason IS NULL))
     OR jsonb_typeof(p_specs) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid name, SKU, price or specs';
  END IF;

  IF v_has_ind_rate THEN
    IF NOT COALESCE(public.is_admin(), FALSE) THEN
      RAISE EXCEPTION 'Forbidden: only admin can set individual discount during save' USING ERRCODE = '42501';
    END IF;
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
    IF sku_value IS NULL AND (v.sku IS NOT NULL OR public.is_admin() IS NOT TRUE OR price <= 0) THEN
      RAISE EXCEPTION 'Verified SKU required';
    END IF;
    IF NOT v.is_active AND v.mrp = 0 AND price > 0 AND public.is_admin() IS NOT TRUE THEN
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

  -- Category membership handling (preserve unchanged rows on edit; default PIPES/FITTINGS on create).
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

  -- CRITICAL: Only insert an individual discount event when explicitly provided.
  -- Leaving blank MUST NOT insert a 0% override (which would defeat category discounts).
  IF v_has_ind_rate THEN
    INSERT INTO public.discount_rate_history (variant_id, rate_pct, effective_from, set_by, source_kind)
    VALUES (item, p_individual_discount_pct, clock_timestamp(), auth.uid(), 'PRODUCT');
  END IF;

  RETURN item;
END;
$$;

-- ── 7. Update catalog_import_rows (auto default category, no 0% override) ──

CREATE OR REPLACE FUNCTION public.catalog_import_rows(p_rows jsonb, p_publish boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r jsonb; bid uuid; sid uuid; vid uuid; v public.variants;
  brand_name text; series_name text; product text; code text; unit_name text;
  size_value text; prior_size text; price numeric; gst numeric; pkg int; box int; hsn text;
  disposition text; result jsonb := '[]'; default_gst numeric;
  v_series_cat text; v_def_cat_id uuid;
BEGIN
  IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) = 0
     OR jsonb_array_length(p_rows) <> (SELECT COUNT(DISTINCT LOWER(TRIM(x ->> 'sku'))) FROM jsonb_array_elements(p_rows) x) THEN
    RAISE EXCEPTION 'Empty batch or duplicate SKU';
  END IF;
  SELECT default_gst_rate_pct INTO STRICT default_gst FROM public.app_settings;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    brand_name := NULLIF(TRIM(r ->> 'brand'), '');
    series_name := NULLIF(TRIM(r ->> 'series'), '');
    product := NULLIF(TRIM(r ->> 'name'), '');
    code := NULLIF(TRIM(r ->> 'sku'), '');
    unit_name := NULLIF(TRIM(r ->> 'unit'), '');
    size_value := NULLIF(TRIM(r ->> 'size'), '');
    IF brand_name IS NULL OR brand_name ~* '^(generic|unspecified|unknown)([^a-z]|$)' OR series_name IS NULL
       OR code IS NULL OR product IS NULL OR unit_name IS NULL OR COALESCE((r ->> 'row')::int, 0) < 2
       OR COALESCE(r -> 'errors', '[]') <> '[]' OR COALESCE(r ->> 'mrp', '') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
       OR (r ->> 'mrp')::numeric <= 0 OR (r -> 'raw' ? 'brand' AND TRIM(r #>> '{raw,brand}') IS DISTINCT FROM brand_name) THEN
      RAISE EXCEPTION 'Invalid catalog row %', r ->> 'row';
    END IF;
    price := (r ->> 'mrp')::numeric;
    IF (SELECT COUNT(*) FROM public.brands WHERE LOWER(TRIM(name)) = LOWER(brand_name)) > 1 THEN
      RAISE EXCEPTION 'Ambiguous brand at row %', r ->> 'row';
    END IF;
    bid := (SELECT id FROM public.brands WHERE LOWER(TRIM(name)) = LOWER(brand_name));
    IF (SELECT COUNT(*) FROM public.series WHERE brand_id = bid AND LOWER(TRIM(name)) = LOWER(series_name)) > 1 THEN
      RAISE EXCEPTION 'Ambiguous series at row %', r ->> 'row';
    END IF;
    sid := (SELECT id FROM public.series WHERE brand_id = bid AND LOWER(TRIM(name)) = LOWER(series_name));
    IF EXISTS (SELECT 1 FROM public.brands WHERE id = bid AND archived_at IS NOT NULL)
       OR EXISTS (SELECT 1 FROM public.series WHERE id = sid AND archived_at IS NOT NULL) THEN
      RAISE EXCEPTION 'Retired hierarchy at row %', r ->> 'row';
    END IF;
    SELECT * INTO v FROM public.variants WHERE LOWER(TRIM(sku)) = LOWER(code);
    IF v.id IS NOT NULL AND (v.series_id IS DISTINCT FROM sid OR NOT v.is_active OR v.archived_at IS NOT NULL
       OR LOWER(TRIM(v.tally_unit)) <> LOWER(unit_name)) THEN
      RAISE EXCEPTION 'SKU % has a different series, unit or retired identity', code;
    END IF;
    IF v.id IS NULL AND EXISTS (SELECT 1 FROM public.variants WHERE series_id = sid AND NULLIF(TRIM(sku), '') IS NULL
       AND LOWER(TRIM(name)) = LOWER(product)) THEN
      RAISE EXCEPTION 'Assign a verified SKU to existing product % first', product;
    END IF;
    pkg := COALESCE(NULLIF(r ->> 'std_pkg_qty', '')::int, v.std_pkg_qty, 1);
    box := COALESCE(NULLIF(r ->> 'box_pkg_qty', '')::int, v.box_pkg_qty, 1);
    gst := COALESCE(NULLIF(r ->> 'gst_rate_pct', '')::numeric, v.gst_rate_pct, default_gst);
    hsn := COALESCE(NULLIF(TRIM(r ->> 'hsn_code'), ''), v.hsn_code);
    IF pkg <= 0 OR box <= 0 OR gst NOT BETWEEN 0 AND 28 OR gst <> ROUND(gst, 2) THEN
      RAISE EXCEPTION 'Invalid packaging or tax at row %', r ->> 'row';
    END IF;
    prior_size := (SELECT value FROM public.variant_spec_attributes WHERE variant_id = v.id AND LOWER(TRIM(key)) = 'size');
    disposition := CASE
      WHEN v.id IS NULL THEN 'ADD'
      WHEN (v.name, v.mrp, v.std_pkg_qty, v.box_pkg_qty, v.hsn_code, v.gst_rate_pct, prior_size)
        IS DISTINCT FROM (product, price, pkg, box, hsn, gst, COALESCE(size_value, prior_size)) THEN 'UPDATE'
      ELSE 'UNCHANGED'
    END;
    result := result || jsonb_build_array(jsonb_build_object(
      'row', r -> 'row', 'action', disposition, 'old_mrp', v.mrp,
      'id', v.id, 'gst', gst, 'pkg', pkg, 'box', box
    ));
    IF NOT p_publish OR disposition = 'UNCHANGED' THEN CONTINUE; END IF;
    IF bid IS NULL THEN
      INSERT INTO public.brands(name) VALUES(brand_name) RETURNING id INTO bid;
    END IF;
    IF sid IS NULL THEN
      INSERT INTO public.series(brand_id, name) VALUES(bid, series_name) RETURNING id INTO sid;
    END IF;
    IF v.id IS NULL THEN
      INSERT INTO public.variants(series_id, sku, name, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit)
      VALUES(sid, code, product, price, pkg, box, hsn, gst, unit_name) RETURNING id INTO vid;
      -- Automatically assign default PIPES / FITTINGS membership; never insert 0% individual discount.
      PERFORM public.ensure_brand_default_categories(bid);
      SELECT category INTO v_series_cat FROM public.series WHERE id = sid;
      SELECT id INTO v_def_cat_id
      FROM public.catalog_categories
      WHERE brand_id = bid
        AND system_key = CASE WHEN v_series_cat = 'Pipes' THEN 'PIPES' ELSE 'FITTINGS' END;
      IF v_def_cat_id IS NOT NULL THEN
        INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
        VALUES (v_def_cat_id, vid, auth.uid())
        ON CONFLICT DO NOTHING;
      END IF;
    ELSE
      vid := v.id;
      UPDATE public.variants
         SET name = product, mrp = price, std_pkg_qty = pkg, box_pkg_qty = box,
             hsn_code = hsn, gst_rate_pct = gst, free_reason = NULL, free_approved_by = NULL
       WHERE id = vid;
    END IF;
    IF size_value IS NOT NULL AND prior_size IS DISTINCT FROM size_value THEN
      UPDATE public.variant_spec_attributes SET value = size_value WHERE variant_id = vid AND LOWER(TRIM(key)) = 'size';
      IF NOT FOUND THEN
        INSERT INTO public.variant_spec_attributes(variant_id, key, value) VALUES(vid, 'Size', size_value);
      END IF;
    END IF;
  END LOOP;
  RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.catalog_import_rows(jsonb, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- ── 8. Update catalog_scope & search_catalog for Categories ──

CREATE OR REPLACE FUNCTION public.catalog_scope(p_scope jsonb)
RETURNS uuid[]
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(array_agg(v.id ORDER BY v.id), '{}'::uuid[])
  FROM public.variants v
  JOIN public.series s ON v.series_id = s.id
  JOIN public.brands b ON b.id = s.brand_id
  WHERE v.is_active
    AND v.archived_at IS NULL
    AND s.archived_at IS NULL
    AND b.archived_at IS NULL
    AND (p_scope ->> 'brand_id' IS NULL OR s.brand_id = (p_scope ->> 'brand_id')::uuid)
    AND (p_scope ->> 'series_id' IS NULL OR s.id = (p_scope ->> 'series_id')::uuid)
    AND (p_scope ->> 'variant_id' IS NULL OR v.id = (p_scope ->> 'variant_id')::uuid)
    AND (
      CASE
        WHEN p_scope ->> 'category_id' IS NOT NULL THEN EXISTS (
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
        ELSE (COALESCE(p_scope ->> 'category', 'All') = 'All' OR s.category = p_scope ->> 'category')
      END
    );
$$;
REVOKE ALL ON FUNCTION public.catalog_scope(jsonb) FROM PUBLIC, anon, authenticated;

-- Enforce admin-only for catalog discount publishing while preserving tax/import.
CREATE OR REPLACE FUNCTION public.publish_catalog(p_token uuid, p_request jsonb)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  plan public.catalog_previews; rev bigint; n int; effective timestamptz; changes jsonb;
BEGIN
  PERFORM public.require_accounts();
  SELECT * INTO STRICT plan FROM public.catalog_previews WHERE id = p_token AND actor = auth.uid() FOR UPDATE;
  IF plan.request IS DISTINCT FROM p_request THEN RAISE EXCEPTION 'Changed selection, preview again'; END IF;
  IF plan.published_at IS NOT NULL THEN RETURN plan.affected; END IF;
  SELECT revision INTO STRICT rev FROM public.catalog_revision FOR UPDATE;
  IF plan.revision <> rev THEN RAISE EXCEPTION 'Stale catalog preview'; END IF;
  PERFORM set_config('app.catalog_preview', p_token::text, TRUE);
  IF p_request ->> 'kind' = 'import' THEN
    IF NOT public.is_admin() THEN RAISE EXCEPTION 'Admin required'; END IF;
    changes := public.catalog_import_rows(p_request -> 'rows', TRUE);
    IF changes IS DISTINCT FROM plan.summary -> 'changes' THEN RAISE EXCEPTION 'Changed import plan'; END IF;
    SELECT COUNT(*) INTO n FROM jsonb_array_elements(changes) x WHERE x ->> 'action' <> 'UNCHANGED';
  ELSE
    IF plan.targets IS DISTINCT FROM public.catalog_scope(p_request -> 'scope') THEN RAISE EXCEPTION 'Stale target set'; END IF;
    IF p_request ->> 'kind' = 'discount' THEN
      IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: active admin required for catalog discount changes' USING ERRCODE = '42501';
      END IF;
      effective := clock_timestamp();
      INSERT INTO public.discount_rate_history(variant_id, rate_pct, effective_from, set_by, source_kind)
      SELECT id, (p_request ->> 'rate')::numeric, effective, auth.uid(),
             CASE WHEN (p_request -> 'scope' ->> 'variant_id') IS NOT NULL THEN 'PRODUCT' ELSE 'BULK' END
      FROM unnest(plan.targets) id;
      GET DIAGNOSTICS n = ROW_COUNT;
    ELSE
      UPDATE public.variants
         SET gst_rate_pct = COALESCE((p_request ->> 'gst')::numeric, gst_rate_pct),
             hsn_code = COALESCE(NULLIF(TRIM(p_request ->> 'hsn'), ''), hsn_code)
       WHERE id = ANY(plan.targets);
      GET DIAGNOSTICS n = ROW_COUNT;
    END IF;
    IF n <> cardinality(plan.targets) THEN RAISE EXCEPTION 'Target count changed'; END IF;
  END IF;
  UPDATE public.catalog_previews SET affected = n, published_at = clock_timestamp() WHERE id = p_token;
  PERFORM set_config('app.catalog_preview', '', TRUE);
  RETURN n;
END;
$$;

-- Extended search_catalog (drop legacy 2-arg overload so 2-arg calls bind unambiguously).
DROP FUNCTION IF EXISTS public.search_catalog(text, int);

CREATE OR REPLACE FUNCTION public.search_catalog(
  p_query       text,
  p_page        int DEFAULT 0,
  p_brand_id    uuid DEFAULT NULL,
  p_category_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  term text := LOWER(TRIM(p_query));
BEGIN
  IF NOT public.is_active_user() OR auth.uid() IS NULL OR term IS NULL OR term = '' OR p_page < 0 OR p_page IS NULL THEN
    RAISE EXCEPTION 'Invalid search';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(x.item ORDER BY x.brand, x.series_name, x.product, x.id)
    FROM (
      SELECT
        LOWER(b.name) brand,
        LOWER(s.name) series_name,
        LOWER(v.name) product,
        v.id,
        jsonb_build_object(
          'id', v.id, 'name', v.name, 'series_id', v.series_id, 'sku', v.sku, 'mrp', v.mrp,
          'created_at', v.created_at,
          'image_url', COALESCE(NULLIF(TRIM(v.image_url), ''), NULLIF(TRIM(s.hero_image_url), '')),
          'gst_rate_pct', v.gst_rate_pct,
          'std_pkg_qty', v.std_pkg_qty, 'box_pkg_qty', v.box_pkg_qty, 'hsn_code', v.hsn_code,
          'tally_unit', v.tally_unit,
          'catalog_version', v.catalog_version,
          'series', jsonb_build_object(
            'hero_image_url', s.hero_image_url, 'name', s.name,
            'brands', jsonb_build_object('name', b.name)
          ),
          'current_discount_rate', d.current_discount_rate,
          'variant_spec_attributes', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
              'id', a.id, 'variant_id', a.variant_id,
              'key', a.key, 'value', a.value, 'sort_order', a.sort_order
            ) ORDER BY a.sort_order, a.id)
            FROM public.variant_spec_attributes a WHERE a.variant_id = v.id
          ), '[]'::jsonb)
        ) item
      FROM public.variants v
      JOIN public.series s ON s.id = v.series_id
      JOIN public.brands b ON b.id = s.brand_id
      JOIN public.variants_with_current_discount d ON d.id = v.id
      WHERE v.is_active AND v.archived_at IS NULL AND s.archived_at IS NULL AND b.archived_at IS NULL
        AND (p_brand_id IS NULL OR b.id = p_brand_id)
        AND (
          p_category_id IS NULL
          OR EXISTS (
            SELECT 1 FROM public.catalog_categories cc
            WHERE cc.id = p_category_id
              AND cc.brand_id = b.id
              AND cc.archived_at IS NULL
              AND (public.is_admin() OR cc.is_published IS TRUE)
              AND (
                cc.system_key = 'ALL'
                OR EXISTS (
                  SELECT 1 FROM public.catalog_category_products cp
                  WHERE cp.category_id = cc.id AND cp.variant_id = v.id
                )
              )
          )
        )
        AND (
          STRPOS(LOWER(CONCAT_WS(' ', b.name, s.name, v.sku, v.name)), term) > 0
          OR EXISTS (
            SELECT 1 FROM public.variant_spec_attributes a
            WHERE a.variant_id = v.id AND STRPOS(LOWER(a.key || ' ' || a.value), term) > 0
          )
        )
      ORDER BY LOWER(b.name), LOWER(s.name), LOWER(v.name), v.id
      LIMIT 51 OFFSET p_page::bigint * 50
    ) x
  ), '[]'::jsonb);
END;
$$;

-- ── 9. Explicit Grants & Revocations ─────────────────────────

REVOKE ALL ON FUNCTION public.save_catalog_category(uuid, bigint, uuid, text, text, text, text, int, boolean, uuid[], numeric, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.manage_category_products(uuid, uuid[], uuid[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_category_visibility(uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reorder_catalog_categories(uuid, uuid[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_archive_category(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.archive_catalog_category(uuid, bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.restore_catalog_category(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_category_discount(uuid, numeric, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.commit_category_discount_from_preview(text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_category_discount(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_category_discount_history(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_variant_individual_discount(uuid, numeric, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_variant_individual_discount(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_variant_discount_context(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_brand_categories(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_category_series(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_category_series_products(uuid, uuid, uuid, text, int, int, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_brand_products_for_picker(uuid, uuid, uuid, text, int, int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.preview_product_categories_discount(uuid, uuid[], numeric, numeric, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.save_catalog_variant(uuid, bigint, jsonb, jsonb, uuid[], numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.search_catalog(text, int, uuid, uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.save_catalog_category(uuid, bigint, uuid, text, text, text, text, int, boolean, uuid[], numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.manage_category_products(uuid, uuid[], uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_category_visibility(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reorder_catalog_categories(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_archive_category(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.archive_catalog_category(uuid, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.restore_catalog_category(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_category_discount(uuid, numeric, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commit_category_discount_from_preview(text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_category_discount(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_category_discount_history(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_variant_individual_discount(uuid, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_variant_individual_discount(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_variant_discount_context(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_brand_categories(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_category_series(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_category_series_products(uuid, uuid, uuid, text, int, int, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_brand_products_for_picker(uuid, uuid, uuid, text, int, int) TO authenticated;
GRANT EXECUTE ON FUNCTION public.preview_product_categories_discount(uuid, uuid[], numeric, numeric, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_catalog_variant(uuid, bigint, jsonb, jsonb, uuid[], numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.search_catalog(text, int, uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
