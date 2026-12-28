-- ============================================================
-- 032_phase3_gate_fixes.sql
-- Phase 3 Gate Corrections (A1, A2, A4) + B09 receipt lookup RPC:
--   - A1: preview_order_quote matches apply_discounts_atomic stacking,
--     explicit clear, line validation, and order customer verification
--   - A2: Require resolved supply tax regime on EVERY authoritative
--     acceptance and discount revision (even when seller_state_code is blank)
--   - A2: Enforce tax-component & payable balance invariant on save
--   - A4: Track orders.submitted_by_user_id for strict per-actor replay
--     (no cross-member receipt disclosure for same dealer)
--   - A4: Allow idempotent replay resolution even while acceptance_paused=TRUE
--   - A4: Safe pre-edit exposure replacement for legacy NULL payable_paise
--   - B09: Narrow authorized lookup_order_submission_receipt RPC
-- ============================================================

-- ── 1. Per-Actor Submission Identity on orders (A4, B09) ──

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS submitted_by_user_id UUID;

UPDATE orders
SET submitted_by_user_id = employee_id
WHERE submitted_by_user_id IS NULL
  AND employee_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_orders_local_draft_actor
  ON orders (local_draft_id, submitted_by_user_id)
  WHERE local_draft_id IS NOT NULL;

-- ── 2. A1: Canonical preview_order_quote Matching apply_discounts_atomic ──

DROP FUNCTION IF EXISTS preview_order_quote(UUID, JSONB, UUID, BOOLEAN, NUMERIC, JSONB);
CREATE OR REPLACE FUNCTION preview_order_quote(
  p_customer_id          UUID,
  p_items                JSONB DEFAULT '[]'::JSONB,
  p_order_id             UUID DEFAULT NULL,
  p_use_order_flat       BOOLEAN DEFAULT TRUE,
  p_order_discount_pct   NUMERIC DEFAULT 0,
  p_line_discounts       JSONB DEFAULT '[]'::JSONB,
  p_clear_order_discount BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid                  UUID := auth.uid();
  v_role                 TEXT := get_my_role();
  v_line_map             JSONB := '{}'::JSONB;
  v_seen_lines           UUID[] := ARRAY[]::UUID[];
  v_entry                JSONB;
  v_line_id              UUID;
  v_line_rate            NUMERIC;
  v_order                RECORD;
  v_settings             RECORD;
  v_settings_count       INT := 0;
  v_effective_order_disc NUMERIC(5,2);
  v_quote                JSONB;
  v_target_customer_id   UUID := p_customer_id;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%).', v_settings_count;
  END IF;

  SELECT max_accountant_discount_pct, allow_discount_stacking
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF p_order_id IS NOT NULL THEN
    IF v_role NOT IN ('admin', 'accountant') THEN
      RAISE EXCEPTION 'Forbidden: only admin or accountant can preview order discount edits';
    END IF;

    SELECT id, customer_id, order_discount_pct, current_price_revision, status::TEXT AS status
    INTO v_order
    FROM orders
    WHERE id = p_order_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Order not found';
    END IF;

    IF p_customer_id IS NOT NULL AND p_customer_id <> v_order.customer_id THEN
      RAISE EXCEPTION 'Conflict: customer_id does not match order''s actual dealer';
    END IF;
    v_target_customer_id := v_order.customer_id;

    -- Exact same canonical stacking & clearing logic as apply_discounts_atomic
    v_effective_order_disc := CASE
      WHEN p_use_order_flat THEN COALESCE(p_order_discount_pct, 0)
      WHEN p_clear_order_discount THEN 0
      WHEN COALESCE(v_settings.allow_discount_stacking, FALSE) THEN COALESCE(v_order.order_discount_pct, 0)
      ELSE 0
    END;

    IF v_effective_order_disc < 0 OR v_effective_order_disc > COALESCE(v_settings.max_accountant_discount_pct, 100) THEN
      RAISE EXCEPTION 'Order discount exceeds configured limit';
    END IF;

    IF p_use_order_flat THEN
      IF NOT COALESCE(v_settings.allow_discount_stacking, FALSE) THEN
        SELECT COALESCE(jsonb_object_agg(id::TEXT, 0), '{}'::JSONB)
        INTO v_line_map
        FROM order_line_items
        WHERE order_id = p_order_id;
      END IF;
    ELSE
      FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_discounts, '[]'::JSONB)) LOOP
        v_line_id := (v_entry ->> 'id')::UUID;
        v_line_rate := COALESCE((v_entry ->> 'rate')::NUMERIC, 0);
        IF v_line_id IS NULL THEN
          RAISE EXCEPTION 'Invalid line id in discount preview payload';
        END IF;
        IF v_line_id = ANY(v_seen_lines) THEN
          RAISE EXCEPTION 'Duplicate line id % in discount preview payload', v_line_id;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM order_line_items WHERE id = v_line_id AND order_id = p_order_id) THEN
          RAISE EXCEPTION 'Line item % does not belong to order %', v_line_id, p_order_id;
        END IF;
        v_seen_lines := array_append(v_seen_lines, v_line_id);
        IF v_line_rate < 0 OR v_line_rate > COALESCE(v_settings.max_accountant_discount_pct, 100) THEN
          RAISE EXCEPTION 'Line discount exceeds configured limit';
        END IF;
        v_line_map := v_line_map || jsonb_build_object(v_line_id::TEXT, v_line_rate);
      END LOOP;
    END IF;

    v_quote := compute_order_quote_internal(
      v_target_customer_id,
      '[]'::JSONB,
      NOW(),
      v_effective_order_disc,
      v_line_map,
      TRUE,
      p_order_id,
      TRUE
    );

    RETURN v_quote || jsonb_build_object(
      'expected_revision', v_order.current_price_revision,
      'order_discount_pct', v_effective_order_disc
    );
  END IF;

  IF v_role = 'customer' THEN
    IF NOT has_active_dealer_access(v_target_customer_id) THEN
      RAISE EXCEPTION 'Forbidden: customer does not have access to this dealer';
    END IF;
  ELSIF v_role = 'employee' THEN
    IF NOT EXISTS (
      SELECT 1 FROM employee_customer_assignments
      WHERE employee_id = v_uid AND customer_id = v_target_customer_id
    ) THEN
      RAISE EXCEPTION 'Forbidden: employee is not assigned to this dealer';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot preview quotes', v_role;
  END IF;

  RETURN compute_order_quote_internal(
    v_target_customer_id,
    p_items,
    NOW(),
    0,
    '{}'::JSONB,
    FALSE,
    NULL,
    TRUE
  );
END;
$$;

REVOKE ALL ON FUNCTION preview_order_quote(UUID, JSONB, UUID, BOOLEAN, NUMERIC, JSONB, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION preview_order_quote(UUID, JSONB, UUID, BOOLEAN, NUMERIC, JSONB, BOOLEAN) TO authenticated;

-- ── 3. A2 & A4: Strict submit_order_atomic (Always Require Known Tax, Per-Actor Replay, Replay During Pause) ──

DROP FUNCTION IF EXISTS submit_order_atomic(UUID, JSONB, TEXT, TEXT, TIMESTAMPTZ, BIGINT);
CREATE OR REPLACE FUNCTION submit_order_atomic(
  p_customer_id               UUID,
  p_items                     JSONB,
  p_local_draft_id            TEXT DEFAULT NULL,
  p_notes                     TEXT DEFAULT NULL,
  p_client_created_at         TIMESTAMPTZ DEFAULT NULL,
  p_expected_payable_paise    BIGINT DEFAULT NULL,
  p_expected_taxable_paise    BIGINT DEFAULT NULL,
  p_expected_total_tax_paise  BIGINT DEFAULT NULL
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
  v_rev1              RECORD;
  v_existing_items    JSONB;
  v_requested_items   JSONB;
  v_request_hash      TEXT;
  v_clean_draft_id    TEXT := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_clean_notes       TEXT := NULLIF(TRIM(COALESCE(p_notes, '')), '');
  v_owner_matches     BOOLEAN := FALSE;
  v_as_of             TIMESTAMPTZ := NOW();
  v_quote             JSONB;
  v_taxable_p         BIGINT;
  v_cgst_p            BIGINT;
  v_sgst_p            BIGINT;
  v_igst_p            BIGINT;
  v_total_tax_p       BIGINT;
  v_round_off_p       BIGINT;
  v_payable_p         BIGINT;
  v_exposure_p        BIGINT;
  v_limit_p           BIGINT;
  v_order_id          UUID;
  v_line              JSONB;
  v_raw_item          JSONB;
  v_raw_vid_txt       TEXT;
  v_raw_qty_txt       TEXT;
  v_raw_qty_num       NUMERIC;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one item';
  END IF;

  -- Pre-aggregation source line validation (rejects negative, zero, fractional, non-numeric)
  FOR v_raw_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    IF jsonb_typeof(v_raw_item) <> 'object' THEN
      RAISE EXCEPTION 'Invalid item shape';
    END IF;
    v_raw_vid_txt := NULLIF(TRIM(COALESCE(v_raw_item ->> 'variant_id', '')), '');
    v_raw_qty_txt := NULLIF(TRIM(COALESCE(v_raw_item ->> 'qty', '')), '');
    IF v_raw_vid_txt IS NULL OR v_raw_qty_txt IS NULL THEN
      RAISE EXCEPTION 'Invalid item: variant_id and qty are required';
    END IF;
    IF jsonb_typeof(v_raw_item -> 'qty') NOT IN ('number') THEN
      RAISE EXCEPTION 'Invalid quantity %: must be a numeric integer', v_raw_qty_txt;
    END IF;
    PERFORM v_raw_vid_txt::UUID;
    v_raw_qty_num := v_raw_qty_txt::NUMERIC;
    IF v_raw_qty_num <= 0 OR v_raw_qty_num <> TRUNC(v_raw_qty_num) OR v_raw_qty_num > 1000000 THEN
      RAISE EXCEPTION 'Invalid quantity %: must be a positive integer', v_raw_qty_txt;
    END IF;
  END LOOP;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%). Order submission blocked.', v_settings_count;
  END IF;

  SELECT
    customer_self_order_enabled,
    enforce_credit_limit,
    enforce_pkg_multiples,
    default_gst_rate_pct,
    acceptance_paused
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

  IF v_clean_draft_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext(v_clean_draft_id));
  END IF;

  SELECT id, name, is_active, lifecycle_state, credit_limit, is_unlimited_credit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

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
        'notes', v_clean_notes
      )::TEXT,
      'UTF8'
    )),
    'hex'
  );

  -- Resolve already-accepted request FIRST (independent of pause on new acceptance)
  IF v_clean_draft_id IS NOT NULL THEN
    SELECT id, customer_id, employee_id, submitted_by_user_id, status::TEXT AS status,
           notes, request_payload_hash,
           current_price_revision, accepted_payable_paise, payable_paise,
           taxable_paise, total_tax_paise, round_off_paise, tax_regime, business_date
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      -- Strict per-actor ownership: do NOT leak receipt to another member of the same dealer
      IF v_existing.submitted_by_user_id IS NOT NULL THEN
        v_owner_matches := (v_existing.submitted_by_user_id = v_uid);
      ELSE
        v_owner_matches := CASE
          WHEN v_role = 'customer' THEN has_active_dealer_access(v_existing.customer_id) AND v_existing.employee_id IS NULL
          ELSE v_existing.employee_id IS NOT DISTINCT FROM v_uid
        END;
      END IF;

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

      IF v_existing.request_payload_hash IS NOT NULL AND v_existing.request_payload_hash IS DISTINCT FROM v_request_hash THEN
        RAISE EXCEPTION 'Conflicting offline draft %: payload or notes differ from original submission', v_clean_draft_id;
      END IF;

      IF NULLIF(TRIM(COALESCE(v_existing.notes, '')), '') IS DISTINCT FROM v_clean_notes THEN
        RAISE EXCEPTION 'Conflicting offline draft %: notes differ from original submission', v_clean_draft_id;
      END IF;

      SELECT revision_no, taxable_paise, total_tax_paise, round_off_paise, payable_paise, tax_regime, business_date
      INTO v_rev1
      FROM order_price_revisions
      WHERE order_id = v_existing.id AND revision_no = 1
      LIMIT 1;

      RETURN jsonb_build_object(
        'order_id', v_existing.id,
        'customer_id', v_existing.customer_id,
        'submitted_by_user_id', v_existing.submitted_by_user_id,
        'status', 'SUBMITTED',
        'latest_status', v_existing.status,
        'deduplicated', TRUE,
        'request_payload_hash', v_existing.request_payload_hash,
        'items', COALESCE(v_existing_items, '[]'::JSONB),
        'current_price_revision', COALESCE(v_rev1.revision_no, 1),
        'latest_price_revision', v_existing.current_price_revision,
        'payable_paise', COALESCE(v_rev1.payable_paise, v_existing.accepted_payable_paise, v_existing.payable_paise),
        'taxable_paise', COALESCE(v_rev1.taxable_paise, v_existing.taxable_paise),
        'total_tax_paise', COALESCE(v_rev1.total_tax_paise, v_existing.total_tax_paise),
        'round_off_paise', COALESCE(v_rev1.round_off_paise, v_existing.round_off_paise),
        'tax_regime', COALESCE(v_rev1.tax_regime, v_existing.tax_regime),
        'business_date', COALESCE(v_rev1.business_date, v_existing.business_date)
      );
    END IF;
  END IF;

  -- New order acceptance checks (pause, self-order, active dealer)
  IF COALESCE(v_settings.acceptance_paused, FALSE) THEN
    RAISE EXCEPTION 'ORDER_ACCEPTANCE_PAUSED: order acceptance is temporarily paused by administrator';
  END IF;
  IF v_role = 'customer' AND NOT v_settings.customer_self_order_enabled THEN
    RAISE EXCEPTION 'Self-service ordering is currently disabled by administrator';
  END IF;
  IF v_customer.lifecycle_state <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Customer % is not active (state: %)', v_customer.name, v_customer.lifecycle_state;
  END IF;

  -- A2: ALWAYS require resolved supply tax regime (never accept AMBIGUOUS / missing seller or buyer state)
  v_quote := compute_order_quote_internal(
    p_customer_id,
    v_requested_items,
    v_as_of,
    0,
    '{}'::JSONB,
    FALSE,
    NULL,
    TRUE
  );

  v_taxable_p   := (v_quote ->> 'taxable_paise')::BIGINT;
  v_cgst_p      := (v_quote ->> 'cgst_paise')::BIGINT;
  v_sgst_p      := (v_quote ->> 'sgst_paise')::BIGINT;
  v_igst_p      := (v_quote ->> 'igst_paise')::BIGINT;
  v_total_tax_p := (v_quote ->> 'total_tax_paise')::BIGINT;
  v_round_off_p := (v_quote ->> 'round_off_paise')::BIGINT;
  v_payable_p   := (v_quote ->> 'payable_paise')::BIGINT;

  -- Enforce strict balance invariants on every accepted order
  IF (v_cgst_p + v_sgst_p + v_igst_p) <> v_total_tax_p THEN
    RAISE EXCEPTION 'INVARIANT_ERROR: tax components (%) do not sum to total tax (%)',
      (v_cgst_p + v_sgst_p + v_igst_p), v_total_tax_p;
  END IF;
  IF (v_taxable_p + v_total_tax_p + v_round_off_p) <> v_payable_p THEN
    RAISE EXCEPTION 'INVARIANT_ERROR: taxable + tax + round_off does not equal payable (%)', v_payable_p;
  END IF;

  IF p_expected_payable_paise IS NOT NULL AND v_payable_p <> p_expected_payable_paise THEN
    RAISE EXCEPTION 'QUOTE_CHANGED: quoted payable % differs from current authoritative payable %',
      p_expected_payable_paise, v_payable_p;
  END IF;
  IF p_expected_taxable_paise IS NOT NULL AND v_taxable_p <> p_expected_taxable_paise THEN
    RAISE EXCEPTION 'QUOTE_CHANGED: quoted taxable % differs from current authoritative taxable %',
      p_expected_taxable_paise, v_taxable_p;
  END IF;
  IF p_expected_total_tax_paise IS NOT NULL AND v_total_tax_p <> p_expected_total_tax_paise THEN
    RAISE EXCEPTION 'QUOTE_CHANGED: quoted tax % differs from current authoritative tax %',
      p_expected_total_tax_paise, v_total_tax_p;
  END IF;

  IF v_settings.enforce_credit_limit AND NOT COALESCE(v_customer.is_unlimited_credit, FALSE) THEN
    v_exposure_p := compute_dealer_exposure_paise_internal(p_customer_id);
    v_limit_p := ROUND(COALESCE(v_customer.credit_limit, 0) * 100)::BIGINT;
    IF (v_exposure_p + v_payable_p) > v_limit_p THEN
      RAISE EXCEPTION 'Credit limit exceeded: outstanding (%) + order (%) > limit (%)',
        ROUND(v_exposure_p / 100.0, 2), ROUND(v_payable_p / 100.0, 2), COALESCE(v_customer.credit_limit, 0);
    END IF;
  END IF;

  INSERT INTO orders (
    customer_id,
    employee_id,
    submitted_by_user_id,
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
    v_uid,
    'SUBMITTED',
    v_clean_draft_id,
    v_clean_notes,
    p_client_created_at,
    v_request_hash,
    1,
    v_payable_p,
    v_payable_p,
    v_taxable_p,
    v_total_tax_p,
    v_cgst_p,
    v_sgst_p,
    v_igst_p,
    v_round_off_p,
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
    v_taxable_p,
    v_taxable_p,
    v_cgst_p,
    v_sgst_p,
    v_igst_p,
    v_total_tax_p,
    v_round_off_p,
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
    'customer_id', p_customer_id,
    'submitted_by_user_id', v_uid,
    'status', 'SUBMITTED',
    'latest_status', 'SUBMITTED',
    'deduplicated', FALSE,
    'request_payload_hash', v_request_hash,
    'items', v_requested_items,
    'current_price_revision', 1,
    'latest_price_revision', 1,
    'payable_paise', v_payable_p,
    'taxable_paise', v_taxable_p,
    'total_tax_paise', v_total_tax_p,
    'round_off_paise', v_round_off_p,
    'tax_regime', v_quote ->> 'tax_regime',
    'business_date', v_quote ->> 'business_date'
  );
END;
$$;

REVOKE ALL ON FUNCTION submit_order_atomic(UUID, JSONB, TEXT, TEXT, TIMESTAMPTZ, BIGINT, BIGINT, BIGINT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION submit_order_atomic(UUID, JSONB, TEXT, TEXT, TIMESTAMPTZ, BIGINT, BIGINT, BIGINT) TO authenticated;

-- ── 4. B09: Narrow Authorized Submission Receipt Lookup RPC ──

CREATE OR REPLACE FUNCTION lookup_order_submission_receipt(
  p_customer_id    UUID,
  p_local_draft_id TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid            UUID := auth.uid();
  v_role           TEXT := get_my_role();
  v_clean_draft_id TEXT := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_existing       RECORD;
  v_rev1           RECORD;
  v_existing_items JSONB;
  v_owner_matches  BOOLEAN := FALSE;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;
  IF v_clean_draft_id IS NULL THEN
    RETURN jsonb_build_object('found', FALSE);
  END IF;

  SELECT id, customer_id, employee_id, submitted_by_user_id, status::TEXT AS status,
         notes, request_payload_hash,
         current_price_revision, accepted_payable_paise, payable_paise,
         taxable_paise, total_tax_paise, cgst_paise, sgst_paise, igst_paise,
         round_off_paise, tax_regime, business_date
  INTO v_existing
  FROM orders
  WHERE local_draft_id = v_clean_draft_id
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('found', FALSE);
  END IF;

  IF v_existing.submitted_by_user_id IS NOT NULL THEN
    v_owner_matches := (v_existing.submitted_by_user_id = v_uid);
  ELSE
    v_owner_matches := CASE
      WHEN v_role = 'customer' THEN has_active_dealer_access(v_existing.customer_id) AND v_existing.employee_id IS NULL
      ELSE v_existing.employee_id IS NOT DISTINCT FROM v_uid
    END;
  END IF;

  IF NOT v_owner_matches OR (p_customer_id IS NOT NULL AND v_existing.customer_id <> p_customer_id) THEN
    RAISE EXCEPTION 'Forbidden: receipt does not belong to caller or dealer';
  END IF;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object('variant_id', oli.variant_id, 'qty', oli.qty)
    ORDER BY oli.variant_id
  ), '[]'::JSONB)
  INTO v_existing_items
  FROM order_line_items oli
  WHERE oli.order_id = v_existing.id;

  SELECT revision_no, taxable_paise, total_tax_paise, cgst_paise, sgst_paise, igst_paise,
         round_off_paise, payable_paise, tax_regime, business_date
  INTO v_rev1
  FROM order_price_revisions
  WHERE order_id = v_existing.id AND revision_no = 1
  LIMIT 1;

  RETURN jsonb_build_object(
    'found', TRUE,
    'order_id', v_existing.id,
    'customer_id', v_existing.customer_id,
    'submitted_by_user_id', v_existing.submitted_by_user_id,
    'local_draft_id', v_clean_draft_id,
    'request_payload_hash', v_existing.request_payload_hash,
    'notes', v_existing.notes,
    'items', v_existing_items,
    'line_count', jsonb_array_length(v_existing_items),
    'current_price_revision', COALESCE(v_rev1.revision_no, 1),
    'latest_price_revision', v_existing.current_price_revision,
    'status', 'SUBMITTED',
    'latest_status', v_existing.status,
    'payable_paise', COALESCE(v_rev1.payable_paise, v_existing.accepted_payable_paise, v_existing.payable_paise),
    'taxable_paise', COALESCE(v_rev1.taxable_paise, v_existing.taxable_paise),
    'total_tax_paise', COALESCE(v_rev1.total_tax_paise, v_existing.total_tax_paise),
    'cgst_paise', COALESCE(v_rev1.cgst_paise, v_existing.cgst_paise),
    'sgst_paise', COALESCE(v_rev1.sgst_paise, v_existing.sgst_paise),
    'igst_paise', COALESCE(v_rev1.igst_paise, v_existing.igst_paise),
    'round_off_paise', COALESCE(v_rev1.round_off_paise, v_existing.round_off_paise),
    'tax_regime', COALESCE(v_rev1.tax_regime, v_existing.tax_regime),
    'business_date', COALESCE(v_rev1.business_date, v_existing.business_date)
  );
END;
$$;

REVOKE ALL ON FUNCTION lookup_order_submission_receipt(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION lookup_order_submission_receipt(UUID, TEXT) TO authenticated;
