-- ============================================================
-- 050_admin_bulk_copy.sql
-- Admin Bulk Cross-Brand Product Copy + Strict Tally Duplicate-
-- Identity Protection (forward-only migration preserving 001-049):
--   1. catalog_copy_operations idempotency table (actor + op_id +
--      canonical SHA-256 fingerprint).
--   2. preview_copy_variants(p_request jsonb) — admin-only preview
--      with SKU collisions, target duplicate warnings, versions,
--      and exact create/skip/conflict counts.
--   3. commit_copy_variants(op_id, preview_revision, p_request) —
--      admin-only atomic copy with replay check BEFORE stale check,
--      catalog_revision lock, fresh variant/spec IDs, ZERO inherited
--      Tally identity/stock/discounts/orders, and catalog_audit log.
--   4. Hardened map_variant_tally_stock_item preventing two active
--      variants from sharing a Tally GUID or stock item name.
-- ============================================================

BEGIN;

-- ── 1. Copy Operation Idempotency Table ───────────────────────

CREATE TABLE IF NOT EXISTS public.catalog_copy_operations (
  actor            uuid NOT NULL REFERENCES auth.users(id),
  operation_id     text NOT NULL,
  fingerprint      text NOT NULL,
  source_series_id uuid NOT NULL,
  target_brand_id  uuid NOT NULL,
  target_series_id uuid NOT NULL,
  preview_revision bigint NOT NULL,
  result_json      jsonb NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (actor, operation_id)
);

ALTER TABLE public.catalog_copy_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.catalog_copy_operations FROM PUBLIC, anon, authenticated;

-- ── 2. Canonical Copy Fingerprint Helper ──────────────────────

CREATE OR REPLACE FUNCTION public._copy_request_fingerprint(p_request jsonb)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog
AS $$
  SELECT encode(sha256(convert_to(
    jsonb_build_object(
      'source_series_id', LOWER(TRIM(COALESCE(p_request ->> 'source_series_id', ''))),
      'target_brand_id',  LOWER(TRIM(COALESCE(p_request ->> 'target_brand_id', ''))),
      'target_series_id', LOWER(TRIM(COALESCE(p_request ->> 'target_series_id', ''))),
      'rows', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'source_variant_id', LOWER(TRIM(COALESCE(r ->> 'source_variant_id', ''))),
            'source_version',    (r ->> 'source_version')::bigint,
            'skip',              COALESCE((r ->> 'skip')::boolean, FALSE),
            'target_sku',        LOWER(TRIM(COALESCE(r ->> 'target_sku', ''))),
            'target_mrp',        TRIM(COALESCE(r ->> 'target_mrp', '')),
            'copy_image',        COALESCE((r ->> 'copy_image')::boolean, FALSE)
          )
          ORDER BY LOWER(TRIM(COALESCE(r ->> 'source_variant_id', '')))
        )
        FROM jsonb_array_elements(COALESCE(p_request -> 'rows', '[]'::jsonb)) r
      ), '[]'::jsonb)
    )::text,
    'UTF8'
  )), 'hex');
$$;

REVOKE ALL ON FUNCTION public._copy_request_fingerprint(jsonb) FROM PUBLIC, anon, authenticated;

-- ── 3. Admin-Only Preview Copy RPC ────────────────────────────

CREATE OR REPLACE FUNCTION public.preview_copy_variants(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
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
  v_norm_name     text;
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Source series not found';
  END IF;

  SELECT * INTO v_tgt_brand FROM public.brands WHERE id = v_tgt_brand_id;
  IF NOT FOUND OR v_tgt_brand.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Destination brand is missing or archived';
  END IF;

  SELECT * INTO v_tgt_series FROM public.series WHERE id = v_tgt_series_id;
  IF NOT FOUND OR v_tgt_series.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Destination series is missing or archived';
  END IF;
  IF v_tgt_series.brand_id <> v_tgt_brand_id THEN
    RAISE EXCEPTION 'Destination series does not belong to selected brand';
  END IF;

  v_rows_in := p_request -> 'rows';
  IF jsonb_typeof(v_rows_in) IS DISTINCT FROM 'array' OR jsonb_array_length(v_rows_in) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Select between 1 and 500 products to copy';
  END IF;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE;

  -- First pass: collect non-skipped SKU keys for batch collision detection.
  FOR v_r IN SELECT * FROM jsonb_array_elements(v_rows_in) LOOP
    v_skip := COALESCE((v_r ->> 'skip')::boolean, FALSE);
    v_src_vid := (v_r ->> 'source_variant_id')::uuid;
    IF v_src_vid = ANY(v_seen_src) THEN
      RAISE EXCEPTION 'Duplicate source variant % in request', v_src_vid;
    END IF;
    v_seen_src := array_append(v_seen_src, v_src_vid);

    IF NOT v_skip THEN
      v_sku_key := LOWER(TRIM(COALESCE(v_r ->> 'target_sku', '')));
      IF v_sku_key <> '' THEN
        v_batch_skus := array_append(v_batch_skus, v_sku_key);
      END IF;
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
        'source_variant_id', v_src_vid,
        'action', 'CONFLICT',
        'errors', jsonb_build_array('Source variant not found or archived in selected series'),
        'duplicate_warning', NULL
      ));
      CONTINUE;
    END IF;

    SELECT COALESCE(jsonb_agg(
      jsonb_build_object('key', a.key, 'value', a.value, 'sort_order', a.sort_order)
      ORDER BY a.sort_order, a.id
    ), '[]'::jsonb)
    INTO v_src_specs
    FROM public.variant_spec_attributes a
    WHERE a.variant_id = v_src_var.id;

    IF v_skip THEN
      v_skip_cnt := v_skip_cnt + 1;
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'source_variant_id', v_src_var.id,
        'source_version', v_src_var.catalog_version,
        'source_sku', v_src_var.sku,
        'source_name', v_src_var.name,
        'source_mrp', v_src_var.mrp,
        'target_sku', NULLIF(v_sku, ''),
        'target_mrp', v_mrp_txt,
        'unit', v_src_var.tally_unit,
        'std_pkg_qty', v_src_var.std_pkg_qty,
        'box_pkg_qty', v_src_var.box_pkg_qty,
        'hsn_code', v_src_var.hsn_code,
        'gst_rate_pct', v_src_var.gst_rate_pct,
        'specs', v_src_specs,
        'copy_image', v_copy_img,
        'image_url', v_src_var.image_url,
        'action', 'SKIP',
        'errors', '[]'::jsonb,
        'duplicate_warning', NULL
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
      SELECT 1
      FROM public.variants dv
      WHERE dv.series_id = v_tgt_series_id
        AND dv.archived_at IS NULL
        AND LOWER(REGEXP_REPLACE(TRIM(dv.name), '[[:space:]]+', ' ', 'g')) = v_norm_name
        AND LOWER(TRIM(COALESCE(dv.tally_unit, ''))) = LOWER(TRIM(COALESCE(v_src_var.tally_unit, '')))
    ) THEN
      v_dup_warning := 'A product with the same name and unit already exists in the destination series';
    END IF;

    IF cardinality(v_errors) > 0 THEN
      v_action := 'CONFLICT';
      v_conflict_cnt := v_conflict_cnt + 1;
    ELSE
      v_action := 'COPY';
      v_create_cnt := v_create_cnt + 1;
    END IF;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'source_variant_id', v_src_var.id,
      'source_version', v_src_var.catalog_version,
      'source_sku', v_src_var.sku,
      'source_name', v_src_var.name,
      'source_mrp', v_src_var.mrp,
      'target_sku', NULLIF(v_sku, ''),
      'target_mrp', v_mrp_txt,
      'unit', v_src_var.tally_unit,
      'std_pkg_qty', v_src_var.std_pkg_qty,
      'box_pkg_qty', v_src_var.box_pkg_qty,
      'hsn_code', v_src_var.hsn_code,
      'gst_rate_pct', v_src_var.gst_rate_pct,
      'specs', v_src_specs,
      'copy_image', v_copy_img,
      'image_url', v_src_var.image_url,
      'action', v_action,
      'errors', to_jsonb(v_errors),
      'duplicate_warning', v_dup_warning
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'revision', v_rev,
    'source_series_id', v_src_series_id,
    'target_brand_id', v_tgt_brand_id,
    'target_series_id', v_tgt_series_id,
    'create_count', v_create_cnt,
    'skip_count', v_skip_cnt,
    'conflict_count', v_conflict_cnt,
    'fingerprint', public._copy_request_fingerprint(p_request),
    'rows', v_out
  );
END;
$$;

-- ── 4. Admin-Only Atomic Commit Copy RPC ──────────────────────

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
DECLARE
  v_uid           uuid := auth.uid();
  v_op            text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_fingerprint   text;
  v_existing_op   public.catalog_copy_operations%ROWTYPE;
  v_rev           bigint;
  v_src_series_id uuid;
  v_tgt_brand_id  uuid;
  v_tgt_series_id uuid;
  v_tgt_brand     public.brands%ROWTYPE;
  v_tgt_series    public.series%ROWTYPE;
  v_rows_in       jsonb;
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
  IF v_op IS NULL THEN
    RAISE EXCEPTION 'Operation ID is required';
  END IF;
  IF jsonb_typeof(p_request) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'Invalid copy request';
  END IF;

  v_fingerprint := public._copy_request_fingerprint(p_request);

  -- Check true replay FIRST before checking catalog staleness.
  PERFORM pg_advisory_xact_lock(hashtext('catalog_copy_op:' || v_uid::text || ':' || v_op));

  SELECT * INTO v_existing_op
  FROM public.catalog_copy_operations
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing_op.fingerprint IS DISTINCT FROM v_fingerprint THEN
      RAISE EXCEPTION 'COPY_CONFLICT: operation ID already used with a different payload';
    END IF;
    RETURN v_existing_op.result_json || jsonb_build_object('replayed', TRUE);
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

  -- Serialize competing catalog writes deterministically.
  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF p_preview_revision IS NULL OR v_rev IS DISTINCT FROM p_preview_revision THEN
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

  v_rows_in := p_request -> 'rows';
  IF jsonb_typeof(v_rows_in) IS DISTINCT FROM 'array' OR jsonb_array_length(v_rows_in) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Select between 1 and 500 products to copy';
  END IF;

  FOR v_r IN SELECT * FROM jsonb_array_elements(v_rows_in) LOOP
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

    SELECT * INTO v_src_var
    FROM public.variants
    WHERE id = v_src_vid AND series_id = v_src_series_id AND archived_at IS NULL
    FOR SHARE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source variant % not found or archived', v_src_vid;
    END IF;
    IF v_src_ver IS NULL OR v_src_var.catalog_version IS DISTINCT FROM v_src_ver THEN
      RAISE EXCEPTION 'STALE_SOURCE: source variant "%" changed since preview', v_src_var.name;
    END IF;
    IF v_sku IS NULL THEN
      RAISE EXCEPTION 'Destination SKU is required for "%"', v_src_var.name;
    END IF;
    IF v_sku_key = ANY(v_seen_skus) THEN
      RAISE EXCEPTION 'Duplicate SKU "%" in copy batch', v_sku;
    END IF;
    v_seen_skus := array_append(v_seen_skus, v_sku_key);

    IF EXISTS (SELECT 1 FROM public.variants WHERE LOWER(TRIM(COALESCE(sku, ''))) = v_sku_key) THEN
      RAISE EXCEPTION 'SKU "%" already exists in catalog', v_sku;
    END IF;

    IF v_mrp_txt !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' THEN
      RAISE EXCEPTION 'Invalid target MRP "%" for "%"', v_mrp_txt, v_src_var.name;
    END IF;
    v_mrp := v_mrp_txt::numeric;
    IF v_mrp <= 0 THEN
      RAISE EXCEPTION 'Target MRP must be greater than zero for "%"', v_src_var.name;
    END IF;

    IF NULLIF(TRIM(COALESCE(v_src_var.tally_unit, '')), '') IS NULL
       OR COALESCE(v_src_var.std_pkg_qty, 0) <= 0
       OR COALESCE(v_src_var.box_pkg_qty, 0) <= 0
       OR v_src_var.gst_rate_pct IS NULL
       OR v_src_var.gst_rate_pct < 0
       OR v_src_var.gst_rate_pct > 28 THEN
      RAISE EXCEPTION 'Source commercial attributes invalid for "%"', v_src_var.name;
    END IF;

    -- Explicitly copy ONLY approved commercial/descriptive fields.
    -- NEVER copy tally_stock_item_name, tally_guid, stock_qty, discount history,
    -- order links, free approvals, or audit ownership.
    INSERT INTO public.variants (
      series_id, name, sku, mrp,
      std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit,
      image_url, is_active,
      tally_stock_item_name, tally_guid, stock_qty,
      free_reason, free_approved_by
    )
    VALUES (
      v_tgt_series_id,
      TRIM(v_src_var.name),
      v_sku,
      v_mrp,
      v_src_var.std_pkg_qty,
      v_src_var.box_pkg_qty,
      v_src_var.hsn_code,
      v_src_var.gst_rate_pct,
      v_src_var.tally_unit,
      CASE WHEN v_copy_img THEN NULLIF(TRIM(COALESCE(v_src_var.image_url, '')), '') ELSE NULL END,
      TRUE,
      NULL,
      NULL,
      0,
      NULL,
      NULL
    )
    RETURNING id INTO v_new_vid;

    -- Copy specifications with fresh IDs atomically.
    INSERT INTO public.variant_spec_attributes (variant_id, key, value, sort_order)
    SELECT v_new_vid, a.key, a.value, a.sort_order
    FROM public.variant_spec_attributes a
    WHERE a.variant_id = v_src_var.id
    ORDER BY a.sort_order, a.id;

    -- Explicit copy provenance in catalog_audit (source -> destination).
    INSERT INTO public.catalog_audit (actor, entity, entity_id, previous, replacement, preview_id)
    VALUES (
      v_uid,
      'variant_copy',
      v_new_vid,
      jsonb_build_object(
        'operation_id', v_op,
        'source_variant_id', v_src_var.id,
        'source_series_id', v_src_series_id,
        'source_sku', v_src_var.sku,
        'source_mrp', v_src_var.mrp
      ),
      jsonb_build_object(
        'operation_id', v_op,
        'target_brand_id', v_tgt_brand_id,
        'target_series_id', v_tgt_series_id,
        'target_sku', v_sku,
        'target_mrp', v_mrp,
        'copy_image', v_copy_img
      ),
      NULL
    );

    v_created := v_created || jsonb_build_array(jsonb_build_object(
      'source_variant_id', v_src_var.id,
      'new_variant_id', v_new_vid,
      'name', TRIM(v_src_var.name),
      'sku', v_sku,
      'mrp', v_mrp
    ));
  END LOOP;

  IF jsonb_array_length(v_created) = 0 THEN
    RAISE EXCEPTION 'No products selected to copy (all skipped)';
  END IF;

  v_result := jsonb_build_object(
    'operation_id', v_op,
    'target_brand_id', v_tgt_brand_id,
    'target_series_id', v_tgt_series_id,
    'created_count', jsonb_array_length(v_created),
    'skipped_count', v_skipped_cnt,
    'created', v_created,
    'replayed', FALSE
  );

  INSERT INTO public.catalog_copy_operations (
    actor, operation_id, fingerprint, source_series_id,
    target_brand_id, target_series_id, preview_revision, result_json
  )
  VALUES (
    v_uid, v_op, v_fingerprint, v_src_series_id,
    v_tgt_brand_id, v_tgt_series_id, p_preview_revision, v_result
  );

  RETURN v_result;
END;
$$;

-- ── 5. Prevent Two Active Variants Sharing One Tally Identity ───

CREATE OR REPLACE FUNCTION public.map_variant_tally_stock_item(
  p_variant_id              uuid,
  p_stock_item_name         text,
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
  v_item text := TRIM(COALESCE(p_stock_item_name, ''));
  v_comp text := TRIM(COALESCE(p_expected_company_name, ''));
  v_guid text := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cfg  RECORD;
  v_cnt  int := 0;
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

  SELECT COUNT(*)::int INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name
    INTO v_cfg FROM tally_config LIMIT 1 FOR SHARE;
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
  IF v_item = '' THEN
    RAISE EXCEPTION 'Tally stock item name cannot be empty';
  END IF;

  -- Serialize competing manual/batch mappings against catalog_revision.
  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;

  IF v_guid IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.variants other
    WHERE other.id <> p_variant_id
      AND other.is_active IS TRUE
      AND other.archived_at IS NULL
      AND LOWER(TRIM(COALESCE(other.tally_guid, ''))) = LOWER(v_guid)
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_TALLY_IDENTITY: Tally stock item GUID is already linked to another active product.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.variants other
    WHERE other.id <> p_variant_id
      AND other.is_active IS TRUE
      AND other.archived_at IS NULL
      AND LOWER(TRIM(COALESCE(other.tally_stock_item_name, ''))) = LOWER(v_item)
  ) THEN
    RAISE EXCEPTION 'DUPLICATE_TALLY_IDENTITY: Tally stock item "%" is already linked to another active product.', v_item;
  END IF;

  UPDATE public.variants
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

REVOKE ALL ON FUNCTION public.preview_copy_variants(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.commit_copy_variants(text, bigint, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preview_copy_variants(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commit_copy_variants(text, bigint, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.map_variant_tally_stock_item(uuid, text, bigint, text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
