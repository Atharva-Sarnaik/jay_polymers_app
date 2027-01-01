-- ============================================================
-- 055_catalog_product_move.sql
-- Retire Admin Bulk Copy Products & Implement Safe Move Products
-- (forward-only migration preserving 001-054 and historical audit):
--   1. Retire mutating copy RPCs so older clients cannot duplicate
--      products; preserve historical copy tables and records.
--   2. Read-only duplicate report for previously copied products.
--   3. Immutable preview-bound atomic Move Products workflow:
--      - preview_move_variants(p_request jsonb)
--      - commit_move_variants_from_preview(op_id, token, ack)
--      Preserves product UUID, SKU, MRP, stock, Tally GUID/name,
--      image, GST/HSN, specs, discount history, orders, and carts.
-- ============================================================

BEGIN;

-- ── 1. Safely Retire Obsolete Mutating Copy RPCs ─────────────

CREATE OR REPLACE FUNCTION public.preview_copy_variants(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'COPY_RETIRED: Bulk Copy Products has been retired and replaced by Move Products. Please upgrade your app.';
END;
$$;

CREATE OR REPLACE FUNCTION public.commit_copy_variants_from_preview(
  p_operation_id   text,
  p_preview_token  uuid,
  p_ack_duplicates boolean DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'COPY_RETIRED: Bulk Copy Products has been retired and replaced by Move Products. Please upgrade your app.';
END;
$$;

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
BEGIN
  RAISE EXCEPTION 'COPY_RETIRED: Bulk Copy Products has been retired and replaced by Move Products. Please upgrade your app.';
END;
$$;

REVOKE ALL ON FUNCTION public.preview_copy_variants(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commit_copy_variants_from_preview(text, uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commit_copy_variants(text, bigint, jsonb) FROM PUBLIC, anon, authenticated;

-- ── 2. Read-Only Report of Previously Copied Products ────────

CREATE OR REPLACE FUNCTION public.catalog_copy_duplicate_report()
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
    'copied_variant_id', v.id,
    'copied_sku', v.sku,
    'copied_name', v.name,
    'source_variant_id', a.previous ->> 'source_variant_id',
    'source_sku', a.previous ->> 'source_sku',
    'copied_at', a.changed_at,
    'archived_at', v.archived_at
  ) ORDER BY a.changed_at DESC), '[]'::jsonb)
  INTO v_out
  FROM public.catalog_audit a
  LEFT JOIN public.variants v ON v.id = a.entity_id
  WHERE a.entity = 'variant_copy';

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.catalog_copy_duplicate_report() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.catalog_copy_duplicate_report() TO authenticated;

-- ── 3. Move Operation Tables & Idempotency ───────────────────

CREATE TABLE IF NOT EXISTS public.catalog_move_previews (
  token        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor        uuid NOT NULL REFERENCES auth.users(id),
  revision     bigint NOT NULL,
  fingerprint  text NOT NULL,
  request_json jsonb NOT NULL,
  summary_json jsonb NOT NULL,
  expires_at   timestamptz NOT NULL DEFAULT (clock_timestamp() + interval '30 minutes'),
  committed_at timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.catalog_move_operations (
  actor            uuid NOT NULL REFERENCES auth.users(id),
  operation_id     text NOT NULL,
  fingerprint      text NOT NULL,
  target_brand_id  uuid NOT NULL,
  target_series_id uuid NOT NULL,
  preview_revision bigint NOT NULL,
  result_json      jsonb NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (actor, operation_id)
);

ALTER TABLE public.catalog_move_previews ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.catalog_move_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.catalog_move_previews FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.catalog_move_operations FROM PUBLIC, anon, authenticated;

-- ── 4. Canonical Move Request Fingerprint ────────────────────

CREATE OR REPLACE FUNCTION public._move_request_fingerprint(p_request jsonb)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog
AS $$
  SELECT encode(sha256(convert_to(
    jsonb_build_object(
      'target_brand_id',  LOWER(TRIM(COALESCE(p_request ->> 'target_brand_id', ''))),
      'target_series_id', LOWER(TRIM(COALESCE(p_request ->> 'target_series_id', ''))),
      'replace_categories', COALESCE((p_request ->> 'replace_categories')::boolean, FALSE),
      'target_category_ids', COALESCE((
        SELECT jsonb_agg(LOWER(TRIM(c)) ORDER BY LOWER(TRIM(c)))
        FROM jsonb_array_elements_text(COALESCE(p_request -> 'target_category_ids', '[]'::jsonb)) c
      ), '[]'::jsonb),
      'variant_ids', COALESCE((
        SELECT jsonb_agg(LOWER(TRIM(v)) ORDER BY LOWER(TRIM(v)))
        FROM jsonb_array_elements_text(COALESCE(p_request -> 'variant_ids', '[]'::jsonb)) v
      ), '[]'::jsonb),
      'expected_versions', COALESCE(p_request -> 'expected_versions', '{}'::jsonb)
    )::text,
    'UTF8'
  )), 'hex');
$$;

REVOKE ALL ON FUNCTION public._move_request_fingerprint(jsonb) FROM PUBLIC, anon, authenticated;

-- ── 5. Admin-Only Move Preview RPC ───────────────────────────

CREATE OR REPLACE FUNCTION public.preview_move_variants(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tgt_brand_id  uuid;
  v_tgt_series_id uuid;
  v_tgt_brand     public.brands%ROWTYPE;
  v_tgt_series    public.series%ROWTYPE;
  v_replace_cats  boolean;
  v_cat_ids_raw   jsonb;
  v_cat_ids       uuid[] := ARRAY[]::uuid[];
  v_vids_raw      jsonb;
  v_vids          uuid[] := ARRAY[]::uuid[];
  v_expected_vers jsonb;
  v_rev           bigint;
  v_all_cat_id    uuid;
  v_cat_row       public.catalog_categories%ROWTYPE;
  v_vid_txt       text;
  v_vid           uuid;
  v_var           public.variants%ROWTYPE;
  v_src_series    public.series%ROWTYPE;
  v_src_brand     public.brands%ROWTYPE;
  v_curr_cat_ids  uuid[];
  v_curr_names    text[];
  v_prop_cat_ids  uuid[];
  v_prop_names    text[];
  v_removed_names text[];
  v_added_names   text[];
  v_curr_disc     record;
  v_prop_disc     record;
  v_exp_ver       bigint;
  v_norm_name     text;
  v_conflict_warn text;
  v_tally_err     text;
  v_errors        text[];
  v_out           jsonb := '[]'::jsonb;
  v_conflict_cnt  int := 0;
  v_error_cnt     int := 0;
  v_any_change    boolean := FALSE;
  v_cross_brand   boolean;
  v_fp            text;
  v_token         uuid;
  v_expires       timestamptz;
  v_summary       jsonb;
  v_tgt_cat_names text[] := ARRAY[]::text[];
  v_cid           uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF jsonb_typeof(p_request) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'Invalid move request';
  END IF;

  v_tgt_brand_id  := NULLIF(TRIM(COALESCE(p_request ->> 'target_brand_id', '')), '')::uuid;
  v_tgt_series_id := NULLIF(TRIM(COALESCE(p_request ->> 'target_series_id', '')), '')::uuid;
  v_replace_cats  := COALESCE((p_request ->> 'replace_categories')::boolean, FALSE);
  v_expected_vers := COALESCE(p_request -> 'expected_versions', '{}'::jsonb);

  IF v_tgt_brand_id IS NULL OR v_tgt_series_id IS NULL THEN
    RAISE EXCEPTION 'Destination brand and series are required';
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

  PERFORM public.ensure_brand_default_categories(v_tgt_brand_id);
  SELECT id INTO STRICT v_all_cat_id
  FROM public.catalog_categories
  WHERE brand_id = v_tgt_brand_id AND system_key = 'ALL';

  -- Validate destination categories (must all belong to target brand and not be archived).
  v_cat_ids_raw := COALESCE(p_request -> 'target_category_ids', '[]'::jsonb);
  IF jsonb_typeof(v_cat_ids_raw) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'target_category_ids must be an array';
  END IF;
  FOR v_vid_txt IN SELECT * FROM jsonb_array_elements_text(v_cat_ids_raw) LOOP
    v_cid := NULLIF(TRIM(v_vid_txt), '')::uuid;
    IF v_cid IS NULL OR v_cid = v_all_cat_id THEN CONTINUE; END IF;
    SELECT * INTO v_cat_row FROM public.catalog_categories WHERE id = v_cid;
    IF NOT FOUND OR v_cat_row.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'Destination category is missing or archived';
    END IF;
    IF v_cat_row.brand_id <> v_tgt_brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Category "%" does not belong to destination brand "%"',
        v_cat_row.name, v_tgt_brand.name;
    END IF;
    IF NOT (v_cid = ANY(v_cat_ids)) THEN
      v_cat_ids := array_append(v_cat_ids, v_cid);
      v_tgt_cat_names := array_append(v_tgt_cat_names, v_cat_row.name);
    END IF;
  END LOOP;

  -- Validate variant IDs (1..500, no duplicates).
  v_vids_raw := p_request -> 'variant_ids';
  IF jsonb_typeof(v_vids_raw) IS DISTINCT FROM 'array'
     OR jsonb_array_length(v_vids_raw) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Select between 1 and 500 products to move';
  END IF;

  FOR v_vid_txt IN SELECT * FROM jsonb_array_elements_text(v_vids_raw) LOOP
    v_vid := NULLIF(TRIM(v_vid_txt), '')::uuid;
    IF v_vid IS NULL THEN
      RAISE EXCEPTION 'Invalid product ID in move request';
    END IF;
    IF v_vid = ANY(v_vids) THEN
      RAISE EXCEPTION 'Duplicate product ID % in move request', v_vid;
    END IF;
    v_vids := array_append(v_vids, v_vid);
  END LOOP;

  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR SHARE;

  FOREACH v_vid IN ARRAY v_vids LOOP
    v_errors := ARRAY[]::text[];
    v_conflict_warn := NULL;
    v_tally_err := NULL;

    SELECT * INTO v_var FROM public.variants WHERE id = v_vid;
    IF NOT FOUND OR v_var.archived_at IS NOT NULL THEN
      v_error_cnt := v_error_cnt + 1;
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'variant_id', v_vid,
        'action', 'ERROR',
        'errors', jsonb_build_array('Product not found or is archived')
      ));
      CONTINUE;
    END IF;

    SELECT * INTO STRICT v_src_series FROM public.series WHERE id = v_var.series_id;
    SELECT * INTO STRICT v_src_brand FROM public.brands WHERE id = v_src_series.brand_id;
    v_cross_brand := (v_src_brand.id IS DISTINCT FROM v_tgt_brand_id);

    IF v_expected_vers ? v_vid::text THEN
      v_exp_ver := (v_expected_vers ->> v_vid::text)::bigint;
      IF v_exp_ver IS DISTINCT FROM v_var.catalog_version THEN
        v_errors := array_append(v_errors, 'Product changed since loaded; refresh and preview again');
      END IF;
    END IF;

    -- Check Tally identity conflict (does NOT modify Tally, only detects pre-existing invalid duplicate identity)
    IF NULLIF(TRIM(COALESCE(v_var.tally_guid, '')), '') IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.variants other
      WHERE other.id <> v_var.id
        AND other.is_active IS TRUE AND other.archived_at IS NULL
        AND LOWER(TRIM(COALESCE(other.tally_guid, ''))) = LOWER(TRIM(v_var.tally_guid))
    ) THEN
      v_tally_err := 'Conflicting active Tally GUID already linked to another product';
      v_errors := array_append(v_errors, v_tally_err);
    END IF;

    IF NULLIF(TRIM(COALESCE(v_var.tally_stock_item_name, '')), '') IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.variants other
      WHERE other.id <> v_var.id
        AND other.is_active IS TRUE AND other.archived_at IS NULL
        AND LOWER(TRIM(COALESCE(other.tally_stock_item_name, ''))) = LOWER(TRIM(v_var.tally_stock_item_name))
    ) THEN
      v_tally_err := 'Conflicting active Tally stock item name already linked to another product';
      v_errors := array_append(v_errors, v_tally_err);
    END IF;

    -- Current non-ALL memberships
    SELECT COALESCE(array_agg(c.id ORDER BY c.sort_order, c.name), '{}'::uuid[]),
           COALESCE(array_agg(c.name ORDER BY c.sort_order, c.name), '{}'::text[])
      INTO v_curr_cat_ids, v_curr_names
    FROM public.catalog_category_products cp
    JOIN public.catalog_categories c ON c.id = cp.category_id
    WHERE cp.variant_id = v_var.id AND c.archived_at IS NULL;

    -- Proposed non-ALL memberships
    IF v_cross_brand THEN
      v_prop_cat_ids := v_cat_ids;
    ELSIF v_replace_cats THEN
      v_prop_cat_ids := v_cat_ids;
    ELSE
      SELECT COALESCE(array_agg(DISTINCT cid), '{}'::uuid[])
        INTO v_prop_cat_ids
      FROM unnest(v_curr_cat_ids || v_cat_ids) cid;
    END IF;

    SELECT COALESCE(array_agg(c.name ORDER BY c.sort_order, c.name), '{}'::text[])
      INTO v_prop_names
    FROM public.catalog_categories c
    WHERE c.id = ANY(v_prop_cat_ids);

    SELECT COALESCE(array_agg(c.name ORDER BY c.sort_order, c.name), '{}'::text[])
      INTO v_removed_names
    FROM public.catalog_categories c
    WHERE c.id = ANY(v_curr_cat_ids) AND NOT (c.id = ANY(v_prop_cat_ids));

    SELECT COALESCE(array_agg(c.name ORDER BY c.sort_order, c.name), '{}'::text[])
      INTO v_added_names
    FROM public.catalog_categories c
    WHERE c.id = ANY(v_prop_cat_ids) AND NOT (c.id = ANY(v_curr_cat_ids));

    IF v_var.series_id IS DISTINCT FROM v_tgt_series_id
       OR cardinality(v_removed_names) > 0
       OR cardinality(v_added_names) > 0 THEN
      v_any_change := TRUE;
    END IF;

    -- Same-name conflict warning at destination (explicit review required; never merges or deletes)
    IF v_var.series_id IS DISTINCT FROM v_tgt_series_id THEN
      v_norm_name := LOWER(REGEXP_REPLACE(TRIM(v_var.name), '[[:space:]]+', ' ', 'g'));
      IF EXISTS (
        SELECT 1 FROM public.variants dv
        WHERE dv.series_id = v_tgt_series_id
          AND dv.id <> v_var.id
          AND dv.archived_at IS NULL
          AND LOWER(REGEXP_REPLACE(TRIM(dv.name), '[[:space:]]+', ' ', 'g')) = v_norm_name
          AND LOWER(TRIM(COALESCE(dv.tally_unit, ''))) = LOWER(TRIM(COALESCE(v_var.tally_unit, '')))
      ) THEN
        v_conflict_warn := 'A product with the same name and unit already exists in the destination series';
        v_conflict_cnt := v_conflict_cnt + 1;
      END IF;
    END IF;

    SELECT * INTO v_curr_disc FROM public.resolve_variant_standard_discount(v_var.id, statement_timestamp());
    SELECT * INTO v_prop_disc FROM public.resolve_discount_preview_for_categories(
      v_tgt_brand_id, v_prop_cat_ids, v_var.id, NULL, statement_timestamp()
    );

    IF cardinality(v_errors) > 0 THEN
      v_error_cnt := v_error_cnt + 1;
    END IF;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'variant_id', v_var.id,
      'catalog_version', v_var.catalog_version,
      'sku', v_var.sku,
      'name', v_var.name,
      'mrp', v_var.mrp,
      'stock_qty', v_var.stock_qty,
      'tally_stock_item_name', v_var.tally_stock_item_name,
      'tally_guid', v_var.tally_guid,
      'source_brand_id', v_src_brand.id,
      'source_brand_name', v_src_brand.name,
      'source_series_id', v_src_series.id,
      'source_series_name', v_src_series.name,
      'cross_brand', v_cross_brand,
      'current_category_names', to_jsonb(ARRAY['All Products'] || v_curr_names),
      'proposed_category_names', to_jsonb(ARRAY['All Products'] || v_prop_names),
      'removed_category_names', to_jsonb(v_removed_names),
      'added_category_names', to_jsonb(v_added_names),
      'current_discount_pct', COALESCE(v_curr_disc.rate_pct, 0),
      'current_discount_source', COALESCE(v_curr_disc.source_name, 'None'),
      'current_selling_price', ROUND(v_var.mrp * (1 - COALESCE(v_curr_disc.rate_pct, 0) / 100.0), 2),
      'proposed_discount_pct', COALESCE(v_prop_disc.rate_pct, 0),
      'proposed_discount_source', COALESCE(v_prop_disc.source_name, 'None'),
      'proposed_selling_price', ROUND(v_var.mrp * (1 - COALESCE(v_prop_disc.rate_pct, 0) / 100.0), 2),
      'conflict_warning', v_conflict_warn,
      'action', CASE WHEN cardinality(v_errors) > 0 THEN 'ERROR' ELSE 'MOVE' END,
      'errors', to_jsonb(v_errors)
    ));
  END LOOP;

  IF NOT v_any_change AND v_error_cnt = 0 THEN
    RAISE EXCEPTION 'NO_CHANGE: Selected products are already in the destination series with the same categories';
  END IF;

  v_fp := public._move_request_fingerprint(p_request);
  v_summary := jsonb_build_object(
    'revision', v_rev,
    'target_brand_id', v_tgt_brand_id,
    'target_brand_name', v_tgt_brand.name,
    'target_series_id', v_tgt_series_id,
    'target_series_name', v_tgt_series.name,
    'target_category_names', to_jsonb(ARRAY['All Products'] || v_tgt_cat_names),
    'product_count', array_length(v_vids, 1),
    'conflict_warning_count', v_conflict_cnt,
    'error_count', v_error_cnt,
    'fingerprint', v_fp,
    'rows', v_out
  );

  INSERT INTO public.catalog_move_previews (actor, revision, fingerprint, request_json, summary_json)
  VALUES (auth.uid(), v_rev, v_fp, p_request, v_summary)
  RETURNING token, expires_at INTO v_token, v_expires;

  RETURN v_summary || jsonb_build_object('preview_token', v_token, 'expires_at', v_expires);
END;
$$;

-- ── 6. Admin-Only Atomic Move Commit RPC ─────────────────────

CREATE OR REPLACE FUNCTION public.commit_move_variants_from_preview(
  p_operation_id  text,
  p_preview_token uuid,
  p_ack_conflicts boolean DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_op            text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_prev          public.catalog_move_previews%ROWTYPE;
  v_existing_op   public.catalog_move_operations%ROWTYPE;
  v_req           jsonb;
  v_rev           bigint;
  v_tgt_brand_id  uuid;
  v_tgt_series_id uuid;
  v_tgt_brand     public.brands%ROWTYPE;
  v_tgt_series    public.series%ROWTYPE;
  v_replace_cats  boolean;
  v_cat_ids       uuid[] := ARRAY[]::uuid[];
  v_vids          uuid[] := ARRAY[]::uuid[];
  v_expected_vers jsonb;
  v_all_cat_id    uuid;
  v_cid           uuid;
  v_vid           uuid;
  v_vid_txt       text;
  v_cat_row       public.catalog_categories%ROWTYPE;
  v_var           public.variants%ROWTYPE;
  v_src_series    public.series%ROWTYPE;
  v_cross_brand   boolean;
  v_moved         jsonb := '[]'::jsonb;
  v_result        jsonb;
  v_curr_cat_ids  uuid[];
  v_prop_cat_ids  uuid[];
BEGIN
  IF v_uid IS NULL OR NOT COALESCE(public.is_active_user() AND public.is_admin(), FALSE) THEN
    RAISE EXCEPTION 'Forbidden: active admin required' USING ERRCODE = '42501';
  END IF;
  IF v_op IS NULL OR p_preview_token IS NULL THEN
    RAISE EXCEPTION 'Operation ID and preview token are required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('catalog_move_op:' || v_uid::text || ':' || v_op));

  SELECT * INTO v_prev FROM public.catalog_move_previews WHERE token = p_preview_token FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PREVIEW_NOT_FOUND: Move preview token does not exist';
  END IF;
  IF v_prev.actor IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Forbidden: preview token belongs to another administrator' USING ERRCODE = '42501';
  END IF;

  -- True replay check FIRST (before expiry or catalog revision check).
  SELECT * INTO v_existing_op
  FROM public.catalog_move_operations
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing_op.fingerprint IS DISTINCT FROM v_prev.fingerprint THEN
      RAISE EXCEPTION 'MOVE_CONFLICT: operation ID already used with a different preview payload';
    END IF;
    RETURN v_existing_op.result_json || jsonb_build_object('replayed', TRUE);
  END IF;

  IF v_prev.committed_at IS NOT NULL THEN
    RAISE EXCEPTION 'PREVIEW_ALREADY_USED: Generate a fresh preview before moving again';
  END IF;
  IF v_prev.expires_at <= clock_timestamp() THEN
    RAISE EXCEPTION 'PREVIEW_EXPIRED: Move preview expired; run Preview again';
  END IF;
  IF COALESCE((v_prev.summary_json ->> 'error_count')::int, 0) > 0 THEN
    RAISE EXCEPTION 'PREVIEW_HAS_ERRORS: Resolve errors and run Preview again';
  END IF;
  IF COALESCE((v_prev.summary_json ->> 'conflict_warning_count')::int, 0) > 0
     AND p_ack_conflicts IS NOT TRUE THEN
    RAISE EXCEPTION 'CONFLICT_ACK_REQUIRED: Confirm destination same-name conflict warning(s) before moving';
  END IF;

  v_req := v_prev.request_json;
  v_tgt_brand_id  := (v_req ->> 'target_brand_id')::uuid;
  v_tgt_series_id := (v_req ->> 'target_series_id')::uuid;
  v_replace_cats  := COALESCE((v_req ->> 'replace_categories')::boolean, FALSE);
  v_expected_vers := COALESCE(v_req -> 'expected_versions', '{}'::jsonb);

  -- Serialize competing catalog writes deterministically.
  SELECT revision INTO STRICT v_rev FROM public.catalog_revision WHERE singleton IS TRUE FOR UPDATE;
  IF v_rev IS DISTINCT FROM v_prev.revision THEN
    RAISE EXCEPTION 'STALE_PREVIEW: catalog changed since preview. Refresh preview before moving.';
  END IF;

  SELECT * INTO v_tgt_brand FROM public.brands WHERE id = v_tgt_brand_id FOR SHARE;
  IF NOT FOUND OR v_tgt_brand.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Destination brand is missing or archived';
  END IF;
  SELECT * INTO v_tgt_series FROM public.series WHERE id = v_tgt_series_id FOR SHARE;
  IF NOT FOUND OR v_tgt_series.archived_at IS NOT NULL OR v_tgt_series.brand_id <> v_tgt_brand_id THEN
    RAISE EXCEPTION 'Destination series is invalid, archived, or belongs to a different brand';
  END IF;

  SELECT id INTO STRICT v_all_cat_id
  FROM public.catalog_categories
  WHERE brand_id = v_tgt_brand_id AND system_key = 'ALL';

  FOR v_vid_txt IN SELECT * FROM jsonb_array_elements_text(COALESCE(v_req -> 'target_category_ids', '[]'::jsonb)) LOOP
    v_cid := NULLIF(TRIM(v_vid_txt), '')::uuid;
    IF v_cid IS NULL OR v_cid = v_all_cat_id THEN CONTINUE; END IF;
    SELECT * INTO v_cat_row FROM public.catalog_categories WHERE id = v_cid FOR SHARE;
    IF NOT FOUND OR v_cat_row.archived_at IS NOT NULL OR v_cat_row.brand_id <> v_tgt_brand_id THEN
      RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Destination category is invalid, archived, or belongs to another brand';
    END IF;
    IF NOT (v_cid = ANY(v_cat_ids)) THEN
      v_cat_ids := array_append(v_cat_ids, v_cid);
    END IF;
  END LOOP;

  -- Sort variant IDs for deadlock-free row locking.
  SELECT COALESCE(array_agg(DISTINCT (x::uuid) ORDER BY (x::uuid)), '{}'::uuid[])
    INTO v_vids
  FROM jsonb_array_elements_text(v_req -> 'variant_ids') x;

  PERFORM set_config('app.catalog_move', '1', TRUE);
  PERFORM set_config('app.catalog_preview', '', TRUE);

  FOREACH v_vid IN ARRAY v_vids LOOP
    SELECT * INTO v_var FROM public.variants WHERE id = v_vid AND archived_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product % not found or archived', v_vid;
    END IF;
    IF v_expected_vers ? v_vid::text
       AND (v_expected_vers ->> v_vid::text)::bigint IS DISTINCT FROM v_var.catalog_version THEN
      RAISE EXCEPTION 'STALE_PRODUCT: Product "%" changed since preview', v_var.name;
    END IF;

    SELECT * INTO STRICT v_src_series FROM public.series WHERE id = v_var.series_id;
    v_cross_brand := (v_src_series.brand_id IS DISTINCT FROM v_tgt_brand_id);

    SELECT COALESCE(array_agg(category_id ORDER BY category_id), '{}'::uuid[])
      INTO v_curr_cat_ids
    FROM public.catalog_category_products
    WHERE variant_id = v_vid;

    -- Re-point series_id IN PLACE (NEVER delete/insert, preserving UUID, SKU, MRP,
    -- stock, Tally GUID, Tally stock item name, images, GST/HSN, discount history, orders, carts).
    IF v_var.series_id IS DISTINCT FROM v_tgt_series_id THEN
      UPDATE public.variants
         SET series_id = v_tgt_series_id
       WHERE id = v_vid;
    END IF;

    IF v_cross_brand THEN
      DELETE FROM public.catalog_category_products WHERE variant_id = v_vid;
      v_prop_cat_ids := v_cat_ids;
      INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
      SELECT cid, v_vid, v_uid
      FROM unnest(v_prop_cat_ids) cid
      ON CONFLICT DO NOTHING;
    ELSIF v_replace_cats THEN
      DELETE FROM public.catalog_category_products
      WHERE variant_id = v_vid AND NOT (category_id = ANY(v_cat_ids));
      v_prop_cat_ids := v_cat_ids;
      INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
      SELECT cid, v_vid, v_uid
      FROM unnest(v_prop_cat_ids) cid
      ON CONFLICT DO NOTHING;
    ELSE
      SELECT COALESCE(array_agg(DISTINCT cid), '{}'::uuid[])
        INTO v_prop_cat_ids
      FROM unnest(v_curr_cat_ids || v_cat_ids) cid;
      INSERT INTO public.catalog_category_products (category_id, variant_id, created_by)
      SELECT cid, v_vid, v_uid
      FROM unnest(v_cat_ids) cid
      ON CONFLICT DO NOTHING;
    END IF;

    INSERT INTO public.catalog_audit (actor, entity, entity_id, previous, replacement, preview_id)
    VALUES (
      v_uid,
      'variant_move',
      v_vid,
      jsonb_build_object(
        'operation_id', v_op,
        'preview_token', p_preview_token,
        'source_brand_id', v_src_series.brand_id,
        'source_series_id', v_src_series.id,
        'category_ids', to_jsonb(v_curr_cat_ids),
        'sku', v_var.sku,
        'tally_guid', v_var.tally_guid,
        'tally_stock_item_name', v_var.tally_stock_item_name,
        'stock_qty', v_var.stock_qty
      ),
      jsonb_build_object(
        'operation_id', v_op,
        'preview_token', p_preview_token,
        'target_brand_id', v_tgt_brand_id,
        'target_series_id', v_tgt_series_id,
        'category_ids', to_jsonb(v_prop_cat_ids),
        'sku', v_var.sku,
        'tally_guid', v_var.tally_guid,
        'tally_stock_item_name', v_var.tally_stock_item_name,
        'stock_qty', v_var.stock_qty
      ),
      NULL
    );

    v_moved := v_moved || jsonb_build_array(jsonb_build_object(
      'variant_id', v_vid,
      'sku', v_var.sku,
      'name', v_var.name,
      'tally_guid', v_var.tally_guid,
      'tally_stock_item_name', v_var.tally_stock_item_name,
      'stock_qty', v_var.stock_qty,
      'target_brand_id', v_tgt_brand_id,
      'target_series_id', v_tgt_series_id
    ));
  END LOOP;

  PERFORM set_config('app.catalog_move', '0', TRUE);

  v_result := jsonb_build_object(
    'operation_id', v_op,
    'preview_token', p_preview_token,
    'target_brand_id', v_tgt_brand_id,
    'target_series_id', v_tgt_series_id,
    'moved_count', jsonb_array_length(v_moved),
    'moved', v_moved,
    'replayed', FALSE
  );

  UPDATE public.catalog_move_previews SET committed_at = clock_timestamp() WHERE token = p_preview_token;

  INSERT INTO public.catalog_move_operations (
    actor, operation_id, fingerprint, target_brand_id,
    target_series_id, preview_revision, result_json
  )
  VALUES (
    v_uid, v_op, v_prev.fingerprint, v_tgt_brand_id,
    v_tgt_series_id, v_prev.revision, v_result
  );

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.preview_move_variants(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.commit_move_variants_from_preview(text, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preview_move_variants(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commit_move_variants_from_preview(text, uuid, boolean) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
