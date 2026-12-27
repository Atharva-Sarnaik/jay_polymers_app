-- ============================================================
-- 017_phase1_review_fixes.sql
-- Jay Polymers — Phase 1 Independent Review Corrections
-- Covers:
--   - B06 / Duplicate Tally voucher reservation & recovery RPCs
--   - B03 Invoice storage & protected order field isolation
--   - F03 Strict server-side app_settings validation
--   - Offline order deduplication owner/customer/line-item verification
-- ============================================================

-- ── 1. Extend tally_sync_status with RESERVING ───────────────

ALTER TABLE orders DROP CONSTRAINT IF EXISTS orders_tally_sync_status_check;
ALTER TABLE orders ADD CONSTRAINT orders_tally_sync_status_check
  CHECK (tally_sync_status IN ('NOT_POSTED', 'RESERVING', 'UNCERTAIN', 'POSTED', 'FAILED'));

-- ── 2. B03: Safe NULL handling in invoice storage isolation ──

CREATE OR REPLACE FUNCTION can_access_invoice_object(p_object_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    p_object_name IS NOT NULL
    AND TRIM(p_object_name) <> ''
    AND is_active_user()
    AND (
      is_admin()
      OR is_accountant()
      OR EXISTS (
        SELECT 1 FROM orders o
        WHERE o.invoice_pdf_url IS NOT NULL
          AND normalize_invoice_object_name(o.invoice_pdf_url) = p_object_name
          AND (o.customer_id = auth.uid() OR o.employee_id = auth.uid())
      )
    )
$$;

-- Guard protected invoice, Tally, and financial fields against direct
-- manipulation by ordinary users (employees/customers).
CREATE OR REPLACE FUNCTION guard_protected_order_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     OR current_setting('app.trusted_order_write', true) = '1'
     OR (is_active_user() AND (is_admin() OR is_accountant())) THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.invoice_pdf_url IS NOT NULL
       OR NEW.invoice_number IS NOT NULL
       OR NEW.invoiced_at IS NOT NULL
       OR NEW.tally_voucher_number IS NOT NULL
       OR NEW.tally_voucher_guid IS NOT NULL
       OR NEW.tally_master_id IS NOT NULL
       OR COALESCE(NEW.tally_sync_status, 'NOT_POSTED') <> 'NOT_POSTED'
       OR COALESCE(NEW.paid_amount, 0) <> 0
       OR COALESCE(NEW.payment_status, 'UNPAID') <> 'UNPAID'
       OR COALESCE(NEW.status::TEXT, 'DRAFT') NOT IN ('DRAFT', 'SUBMITTED') THEN
      RAISE EXCEPTION 'Forbidden: protected invoice or financial fields cannot be set directly';
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.invoice_pdf_url IS DISTINCT FROM OLD.invoice_pdf_url
       OR NEW.invoice_number IS DISTINCT FROM OLD.invoice_number
       OR NEW.invoiced_at IS DISTINCT FROM OLD.invoiced_at
       OR NEW.tally_voucher_number IS DISTINCT FROM OLD.tally_voucher_number
       OR NEW.tally_voucher_guid IS DISTINCT FROM OLD.tally_voucher_guid
       OR NEW.tally_master_id IS DISTINCT FROM OLD.tally_master_id
       OR NEW.tally_sync_status IS DISTINCT FROM OLD.tally_sync_status
       OR NEW.payment_status IS DISTINCT FROM OLD.payment_status
       OR NEW.paid_amount IS DISTINCT FROM OLD.paid_amount
       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
       OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
       OR NEW.order_discount_pct IS DISTINCT FROM OLD.order_discount_pct THEN
      RAISE EXCEPTION 'Forbidden: protected invoice, ownership, or financial fields cannot be modified directly';
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_protected_order_fields ON orders;
CREATE TRIGGER trg_guard_protected_order_fields
  BEFORE INSERT OR UPDATE ON orders
  FOR EACH ROW
  EXECUTE FUNCTION guard_protected_order_fields();

-- ── 3. F03 & Step 4: Hardened submit_order_atomic ────────────
-- - Fails explicitly when app_settings is missing, duplicated, or incomplete.
-- - Deduplicates offline drafts ONLY when owner, customer, and full line-item
--   identities/quantities match completely; rejects conflicting drafts.

CREATE OR REPLACE FUNCTION submit_order_atomic(
  p_customer_id    UUID,
  p_items          JSONB,
  p_local_draft_id TEXT DEFAULT NULL,
  p_notes          TEXT DEFAULT NULL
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
  v_self_order_ok     BOOLEAN;
  v_enforce_credit    BOOLEAN;
  v_enforce_pkg       BOOLEAN;
  v_default_gst       NUMERIC(5,2);
  v_customer          RECORD;
  v_existing          RECORD;
  v_existing_items    JSONB;
  v_requested_items   JSONB;
  v_order_id          UUID;
  v_item              JSONB;
  v_variant_id        UUID;
  v_qty               INT;
  v_variant           RECORD;
  v_std_disc          NUMERIC(5,2);
  v_gst_pct           NUMERIC(5,2);
  v_cart_total        NUMERIC(14,2) := 0;
  v_outstanding       NUMERIC(14,2) := 0;
  v_item_count        INT := 0;
  v_clean_draft_id    TEXT := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_owner_matches     BOOLEAN := FALSE;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one item';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  -- F03: Require exactly one valid app_settings row with non-null enforcement flags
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

  v_self_order_ok  := v_settings.customer_self_order_enabled;
  v_enforce_credit := v_settings.enforce_credit_limit;
  v_enforce_pkg    := v_settings.enforce_pkg_multiples;
  v_default_gst    := v_settings.default_gst_rate_pct;

  IF v_role = 'customer' THEN
    IF p_customer_id <> v_uid THEN
      RAISE EXCEPTION 'Forbidden: customers can only place orders for their own account';
    END IF;
    IF NOT v_self_order_ok THEN
      RAISE EXCEPTION 'Self-service ordering is currently disabled by administrator';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant', 'employee') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot submit orders', v_role;
  END IF;

  -- Lock customer row to serialize concurrent credit limit checks
  SELECT id, name, is_active, credit_limit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF NOT v_customer.is_active THEN
    RAISE EXCEPTION 'Customer account is inactive / pending approval';
  END IF;

  -- Verified offline draft deduplication: owner + customer + complete line items must match
  IF v_clean_draft_id IS NOT NULL THEN
    SELECT id, customer_id, employee_id
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      v_owner_matches := CASE
        WHEN v_role = 'customer' THEN v_existing.customer_id = v_uid AND v_existing.employee_id IS NULL
        WHEN v_role = 'admin' THEN TRUE
        ELSE v_existing.employee_id = v_uid
      END;

      SELECT COALESCE(
        jsonb_agg(jsonb_build_object('variant_id', variant_id::TEXT, 'qty', qty) ORDER BY variant_id, qty),
        '[]'::JSONB
      )
      INTO v_existing_items
      FROM order_line_items
      WHERE order_id = v_existing.id;

      SELECT COALESCE(
        jsonb_agg(jsonb_build_object('variant_id', (elem ->> 'variant_id')::UUID::TEXT, 'qty', (elem ->> 'qty')::INT) ORDER BY (elem ->> 'variant_id')::UUID, (elem ->> 'qty')::INT),
        '[]'::JSONB
      )
      INTO v_requested_items
      FROM jsonb_array_elements(p_items) AS elem;

      IF NOT v_owner_matches
         OR v_existing.customer_id <> p_customer_id
         OR jsonb_array_length(v_existing_items) = 0
         OR v_existing_items <> v_requested_items THEN
        RAISE EXCEPTION 'Conflicting offline draft %: existing order does not match owner, customer, or line items', v_clean_draft_id;
      END IF;

      RETURN jsonb_build_object('order_id', v_existing.id, 'deduplicated', TRUE);
    END IF;
  END IF;

  -- Create parent order inside this transaction
  INSERT INTO orders (
    customer_id,
    employee_id,
    status,
    notes,
    local_draft_id,
    submitted_at
  )
  VALUES (
    p_customer_id,
    CASE WHEN v_role = 'customer' THEN NULL ELSE v_uid END,
    'SUBMITTED',
    NULLIF(TRIM(COALESCE(p_notes, '')), ''),
    v_clean_draft_id,
    NOW()
  )
  RETURNING id INTO v_order_id;

  -- Insert each line item using authoritative server pricing
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_variant_id := (v_item ->> 'variant_id')::UUID;
    v_qty := COALESCE((v_item ->> 'qty')::INT, 0);

    IF v_variant_id IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Each line item requires valid variant_id and positive qty';
    END IF;

    SELECT id, name, mrp, std_pkg_qty, gst_rate_pct, is_active
    INTO v_variant
    FROM variants
    WHERE id = v_variant_id;

    IF NOT FOUND OR NOT v_variant.is_active THEN
      RAISE EXCEPTION 'Variant % is unavailable or inactive', v_variant_id;
    END IF;

    IF v_enforce_pkg AND v_variant.std_pkg_qty > 1 AND (v_qty % v_variant.std_pkg_qty) <> 0 THEN
      RAISE EXCEPTION 'Quantity for % must be a multiple of %', v_variant.name, v_variant.std_pkg_qty;
    END IF;

    SELECT COALESCE(d.rate_pct, 0)
    INTO v_std_disc
    FROM discount_rate_history d
    WHERE d.variant_id = v_variant.id
    ORDER BY d.effective_from DESC
    LIMIT 1;
    v_std_disc := COALESCE(v_std_disc, 0);

    v_gst_pct := COALESCE(v_variant.gst_rate_pct, v_default_gst);
    v_cart_total := v_cart_total
      + (v_variant.mrp * (1 - v_std_disc / 100.0) * v_qty) * (1 + v_gst_pct / 100.0);

    INSERT INTO order_line_items (
      order_id,
      variant_id,
      qty,
      mrp_snapshot,
      std_discount_rate_snapshot
    )
    VALUES (
      v_order_id,
      v_variant.id,
      v_qty,
      v_variant.mrp,
      v_std_disc
    );

    v_item_count := v_item_count + 1;
  END LOOP;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one valid line item';
  END IF;

  -- Enforce credit limit atomically
  IF v_enforce_credit AND COALESCE(v_customer.credit_limit, 0) > 0 THEN
    SELECT COALESCE(SUM(
      GREATEST(
        0,
        COALESCE(o.total_amount, 0) - COALESCE(o.paid_amount, 0)
      )
    ), 0)
    INTO v_outstanding
    FROM orders o
    WHERE o.customer_id = p_customer_id
      AND o.id <> v_order_id
      AND o.payment_status <> 'PAID';

    IF (v_outstanding + v_cart_total) > v_customer.credit_limit THEN
      RAISE EXCEPTION 'Credit limit exceeded (limit: %, outstanding: %, new order: %)',
        v_customer.credit_limit, ROUND(v_outstanding, 2), ROUND(v_cart_total, 2);
    END IF;
  END IF;

  RETURN jsonb_build_object('order_id', v_order_id, 'deduplicated', FALSE);
END;
$$;

-- ── 4. F03: Hardened apply_discounts_atomic ──────────────────

CREATE OR REPLACE FUNCTION apply_discounts_atomic(
  p_order_id           UUID,
  p_use_order_flat     BOOLEAN,
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts     JSONB DEFAULT '[]'::JSONB
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order          RECORD;
  v_settings_count INT := 0;
  v_settings       RECORD;
  v_max_disc       NUMERIC(5,2);
  v_allow_stack    BOOLEAN;
  v_require_chit   BOOLEAN;
  v_line_count     INT := 0;
  v_entry          JSONB;
  v_line_id        UUID;
  v_rate           NUMERIC(5,2);
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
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
    require_chit_before_invoice
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.max_accountant_discount_pct IS NULL
     OR v_settings.max_accountant_discount_pct < 0
     OR v_settings.max_accountant_discount_pct > 100
     OR v_settings.allow_discount_stacking IS NULL
     OR v_settings.require_chit_before_invoice IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete or invalid. Cannot apply discounts.';
  END IF;

  v_max_disc     := v_settings.max_accountant_discount_pct;
  v_allow_stack  := v_settings.allow_discount_stacking;
  v_require_chit := v_settings.require_chit_before_invoice;

  SELECT id, status::TEXT AS status
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER', 'DRAFT') THEN
    RAISE EXCEPTION 'Cannot apply discounts to order in status %', v_order.status;
  END IF;

  IF v_require_chit AND v_order.status = 'SUBMITTED' THEN
    RAISE EXCEPTION 'Warehouse chit is required before applying discounts';
  END IF;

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

    UPDATE orders
    SET
      order_discount_pct = p_order_discount_pct,
      status = 'DISCOUNTED',
      discounted_at = NOW()
    WHERE id = p_order_id;
  ELSE
    FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_discounts, '[]'::JSONB)) LOOP
      v_line_id := (v_entry ->> 'id')::UUID;
      v_rate := COALESCE((v_entry ->> 'rate')::NUMERIC, 0);
      IF v_rate < 0 OR v_rate > v_max_disc THEN
        RAISE EXCEPTION 'Line discount exceeds configured limit of % %%', v_max_disc;
      END IF;
      UPDATE order_line_items
      SET additional_discount_rate = v_rate
      WHERE id = v_line_id AND order_id = p_order_id;
    END LOOP;

    UPDATE orders
    SET
      order_discount_pct = NULL,
      status = 'DISCOUNTED',
      discounted_at = NOW()
    WHERE id = p_order_id;
  END IF;
END;
$$;

-- ── 5. B06: Server-Side Tally Issuance Reservation & Recovery RPCs ──

CREATE OR REPLACE FUNCTION reserve_tally_invoice_issuance(
  p_order_id                UUID,
  p_expected_config_version TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tally_count    INT := 0;
  v_tally_cfg      RECORD;
  v_settings_count INT := 0;
  v_settings       RECORD;
  v_order          RECORD;
  v_line_count     INT := 0;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_tally_count FROM tally_config;
  IF v_tally_count <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous (count=%).', v_tally_count;
  END IF;

  SELECT id, is_enabled, company_name, updated_at
  INTO v_tally_cfg
  FROM tally_config
  LIMIT 1;

  IF NOT COALESCE(v_tally_cfg.is_enabled, FALSE)
     OR TRIM(COALESCE(v_tally_cfg.company_name, '')) = '' THEN
    RAISE EXCEPTION 'Tally invoicing is not enabled or company name is missing.';
  END IF;

  IF p_expected_config_version IS NOT NULL
     AND date_trunc('milliseconds', v_tally_cfg.updated_at) <> date_trunc('milliseconds', p_expected_config_version) THEN
    RAISE EXCEPTION 'Tally configuration is stale. Refresh and retry.';
  END IF;

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%).', v_settings_count;
  END IF;

  SELECT require_chit_before_invoice INTO v_settings FROM app_settings LIMIT 1;
  IF v_settings.require_chit_before_invoice IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete.';
  END IF;

  SELECT id, status::TEXT AS status, tally_sync_status, tally_voucher_number
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER') OR v_order.tally_sync_status = 'POSTED' THEN
    RAISE EXCEPTION 'Order is already invoiced or posted to Tally.';
  END IF;

  IF v_order.tally_sync_status IN ('UNCERTAIN', 'RESERVING') THEN
    RAISE EXCEPTION 'Check Tally before retrying: issuance is already % for this order.', v_order.tally_sync_status;
  END IF;

  IF v_order.status = 'DRAFT' THEN
    RAISE EXCEPTION 'Cannot invoice a DRAFT order.';
  END IF;

  IF v_settings.require_chit_before_invoice AND v_order.status = 'SUBMITTED' THEN
    RAISE EXCEPTION 'Warehouse chit is required before invoicing.';
  END IF;

  SELECT COUNT(*)::INT INTO v_line_count
  FROM order_line_items
  WHERE order_id = p_order_id;

  IF v_line_count = 0 THEN
    RAISE EXCEPTION 'Cannot invoice an empty order.';
  END IF;

  UPDATE orders
  SET
    tally_sync_status = 'RESERVING',
    tally_sync_error  = NULL,
    tally_synced_at   = NOW()
  WHERE id = p_order_id;

  RETURN jsonb_build_object(
    'reserved', TRUE,
    'reference', 'ORD-' || UPPER(LEFT(p_order_id::TEXT, 8))
  );
END;
$$;

CREATE OR REPLACE FUNCTION record_tally_voucher_posted(
  p_order_id       UUID,
  p_voucher_number TEXT,
  p_guid           TEXT DEFAULT NULL,
  p_master_id      TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF TRIM(COALESCE(p_voucher_number, '')) = '' THEN
    RAISE EXCEPTION 'Verified Tally voucher number is required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  UPDATE orders
  SET
    invoice_number       = TRIM(p_voucher_number),
    tally_voucher_number = TRIM(p_voucher_number),
    tally_voucher_guid   = NULLIF(TRIM(COALESCE(p_guid, '')), ''),
    tally_master_id      = NULLIF(TRIM(COALESCE(p_master_id, '')), ''),
    tally_sync_status    = 'POSTED',
    tally_sync_error     = NULL,
    tally_synced_at      = NOW()
  WHERE id = p_order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION record_tally_voucher_outcome(
  p_order_id  UUID,
  p_status    TEXT,
  p_error     TEXT DEFAULT NULL,
  p_master_id TEXT DEFAULT NULL,
  p_guid      TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF p_status NOT IN ('FAILED', 'UNCERTAIN') THEN
    RAISE EXCEPTION 'Invalid outcome status: %', p_status;
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  UPDATE orders
  SET
    tally_sync_status  = p_status,
    tally_sync_error   = NULLIF(TRIM(COALESCE(p_error, '')), ''),
    tally_master_id    = COALESCE(NULLIF(TRIM(COALESCE(p_master_id, '')), ''), tally_master_id),
    tally_voucher_guid = COALESCE(NULLIF(TRIM(COALESCE(p_guid, '')), ''), tally_voucher_guid),
    tally_synced_at    = NOW()
  WHERE id = p_order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION finalize_tally_invoice(
  p_order_id        UUID,
  p_invoice_pdf_url TEXT,
  p_line_totals     JSONB DEFAULT '[]'::JSONB
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_entry JSONB;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF TRIM(COALESCE(p_invoice_pdf_url, '')) = '' THEN
    RAISE EXCEPTION 'Uploaded invoice PDF path is required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, tally_sync_status, tally_voucher_number
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.tally_sync_status <> 'POSTED'
     OR TRIM(COALESCE(v_order.tally_voucher_number, '')) = '' THEN
    RAISE EXCEPTION 'Cannot finalize invoice before verified Tally voucher identity is recorded';
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_totals, '[]'::JSONB)) LOOP
    UPDATE order_line_items
    SET
      effective_unit_price = (v_entry ->> 'effective_unit_price')::NUMERIC,
      line_total           = (v_entry ->> 'line_total')::NUMERIC
    WHERE id = (v_entry ->> 'id')::UUID
      AND order_id = p_order_id;
  END LOOP;

  UPDATE orders
  SET
    status          = 'INVOICED',
    invoice_pdf_url = TRIM(p_invoice_pdf_url),
    invoiced_at     = COALESCE(invoiced_at, NOW())
  WHERE id = p_order_id;
END;
$$;
