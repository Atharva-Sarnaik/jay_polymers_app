-- ============================================================
-- 020_remaining_phase1_safeguards.sql
-- Jay Polymers — Remaining Phase 1 Safeguards (P1-C1..P1-C4)
-- ============================================================

-- ── 1. P1-C4: Strict Protected Order Fields Trigger ───────────
-- Remove blanket admin/accountant bypass on direct orders writes.
-- Protected lifecycle, invoice, Tally, snapshot, and payment fields
-- may only be written by service_role, migration superuser, or
-- narrow authorized SECURITY DEFINER RPCs (app.trusted_order_write='1').

CREATE OR REPLACE FUNCTION guard_protected_order_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     OR current_setting('app.trusted_order_write', true) = '1' THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.invoice_pdf_url IS NOT NULL
       OR NEW.invoice_number IS NOT NULL
       OR NEW.invoiced_at IS NOT NULL
       OR NEW.tally_voucher_number IS NOT NULL
       OR NEW.tally_voucher_guid IS NOT NULL
       OR NEW.tally_master_id IS NOT NULL
       OR NEW.issuance_attempt_id IS NOT NULL
       OR NEW.issuance_operator_id IS NOT NULL
       OR NEW.issuance_issuer_mode IS NOT NULL
       OR NEW.issuance_company_name IS NOT NULL
       OR NEW.issuance_config_version IS NOT NULL
       OR NEW.issuance_reserved_at IS NOT NULL
       OR NEW.issuance_snapshot IS NOT NULL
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
       OR NEW.issuance_attempt_id IS DISTINCT FROM OLD.issuance_attempt_id
       OR NEW.issuance_operator_id IS DISTINCT FROM OLD.issuance_operator_id
       OR NEW.issuance_issuer_mode IS DISTINCT FROM OLD.issuance_issuer_mode
       OR NEW.issuance_company_name IS DISTINCT FROM OLD.issuance_company_name
       OR NEW.issuance_config_version IS DISTINCT FROM OLD.issuance_config_version
       OR NEW.issuance_reserved_at IS DISTINCT FROM OLD.issuance_reserved_at
       OR NEW.issuance_snapshot IS DISTINCT FROM OLD.issuance_snapshot
       OR NEW.payment_status IS DISTINCT FROM OLD.payment_status
       OR NEW.paid_amount IS DISTINCT FROM OLD.paid_amount
       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
       OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
       OR NEW.order_discount_pct IS DISTINCT FROM OLD.order_discount_pct
       OR (NEW.status IS DISTINCT FROM OLD.status AND NEW.status::TEXT = 'INVOICED') THEN
      RAISE EXCEPTION 'Forbidden: protected invoice, ownership, or financial fields must use authorized operations';
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION update_order_payment_status_manual(
  p_order_id       UUID,
  p_payment_status TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_status TEXT := UPPER(TRIM(COALESCE(p_payment_status, '')));
  v_order  RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF v_status NOT IN ('UNPAID', 'PARTIAL', 'PAID') THEN
    RAISE EXCEPTION 'Invalid payment status: %', p_payment_status;
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, status::TEXT AS status INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.status NOT IN ('INVOICED', 'SENT_TO_CUSTOMER') THEN
    RAISE EXCEPTION 'Payment status can only be updated on invoiced orders (current status: %)', v_order.status;
  END IF;

  UPDATE orders
  SET payment_status = v_status
  WHERE id = p_order_id;
END;
$$;

-- ── 2. P1-C2: Complete Immutable Issuance Snapshot Helper ─────

CREATE OR REPLACE FUNCTION build_order_issuance_snapshot(
  p_order_id    UUID,
  p_invoiced_at TIMESTAMPTZ
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order      RECORD;
  v_cust       RECORD;
  v_settings   RECORD;
  v_lines      JSONB;
  v_fy_year    INT;
  v_fy_label   TEXT;
BEGIN
  SELECT id, customer_id, order_discount_pct INTO v_order FROM orders WHERE id = p_order_id;
  SELECT name, gstin, address INTO v_cust FROM customers WHERE id = v_order.customer_id;
  SELECT company_name, seller_gstin, seller_address, round_off_enabled, invoice_terms, default_gst_rate_pct
  INTO v_settings FROM app_settings LIMIT 1;

  v_fy_year := CASE
    WHEN EXTRACT(MONTH FROM p_invoiced_at) >= 4 THEN EXTRACT(YEAR FROM p_invoiced_at)::INT
    ELSE EXTRACT(YEAR FROM p_invoiced_at)::INT - 1
  END;
  v_fy_label := v_fy_year::TEXT || '-' || RIGHT((v_fy_year + 1)::TEXT, 2);

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', oli.id,
        'variant_id', oli.variant_id,
        'variant_name', v.name,
        'brand_name', b.name,
        'series_name', s.name,
        'hsn_code', COALESCE(v.hsn_code, ''),
        'tally_unit', COALESCE(v.tally_unit, 'Nos'),
        'qty', oli.qty,
        'mrp_snapshot', oli.mrp_snapshot,
        'std_discount_rate_snapshot', oli.std_discount_rate_snapshot,
        'additional_discount_rate', oli.additional_discount_rate,
        'gst_rate_pct', COALESCE(v.gst_rate_pct, v_settings.default_gst_rate_pct, 18.00)
      )
      ORDER BY oli.id
    ),
    '[]'::JSONB
  )
  INTO v_lines
  FROM order_line_items oli
  JOIN variants v ON v.id = oli.variant_id
  JOIN series s ON s.id = v.series_id
  JOIN brands b ON b.id = s.brand_id
  WHERE oli.order_id = p_order_id;

  RETURN jsonb_build_object(
    'company_name', v_settings.company_name,
    'seller_gstin', v_settings.seller_gstin,
    'seller_address', v_settings.seller_address,
    'round_off_enabled', v_settings.round_off_enabled,
    'invoice_terms', v_settings.invoice_terms,
    'default_gst_rate_pct', v_settings.default_gst_rate_pct,
    'customer_name', v_cust.name,
    'customer_gstin', v_cust.gstin,
    'customer_address', v_cust.address,
    'order_discount_pct', v_order.order_discount_pct,
    'invoiced_at', p_invoiced_at,
    'financial_period', v_fy_label,
    'line_items', v_lines
  );
END;
$$;

CREATE OR REPLACE FUNCTION record_tally_voucher_posted(
  p_order_id       UUID,
  p_attempt_id     UUID,
  p_voucher_number TEXT,
  p_guid           TEXT DEFAULT NULL,
  p_master_id      TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order      RECORD;
  v_clean_vch  TEXT := TRIM(COALESCE(p_voucher_number, ''));
  v_clean_guid TEXT := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_clean_mid  TEXT := NULLIF(TRIM(COALESCE(p_master_id, '')), '');
  v_inv_at     TIMESTAMPTZ;
  v_snapshot   JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF v_clean_vch = '' THEN
    RAISE EXCEPTION 'Verified Tally voucher number is required';
  END IF;

  IF v_clean_guid IS NULL AND v_clean_mid IS NULL THEN
    RAISE EXCEPTION 'Authoritative Tally GUID or Master ID is required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, tally_sync_status, issuance_attempt_id, issuance_issuer_mode,
         issuance_operator_id, tally_voucher_number, tally_voucher_guid,
         tally_master_id, invoiced_at, issuance_snapshot
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_operator_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden: only the reserving operator can record this voucher';
  END IF;

  IF v_order.tally_sync_status = 'POSTED' THEN
    IF v_order.issuance_attempt_id = p_attempt_id
       AND v_order.tally_voucher_number = v_clean_vch
       AND v_order.tally_voucher_guid IS NOT DISTINCT FROM v_clean_guid
       AND v_order.tally_master_id IS NOT DISTINCT FROM v_clean_mid THEN
      RETURN jsonb_build_object('idempotent', TRUE, 'voucher_number', v_clean_vch);
    END IF;
    RAISE EXCEPTION 'Order already has a different POSTED Tally voucher (%).', v_order.tally_voucher_number;
  END IF;

  IF v_order.tally_sync_status NOT IN ('RESERVING', 'UNCERTAIN')
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Invalid transition to POSTED from state % or mismatched attempt_id.', v_order.tally_sync_status;
  END IF;

  v_inv_at := COALESCE(v_order.invoiced_at, NOW());
  v_snapshot := COALESCE(v_order.issuance_snapshot, build_order_issuance_snapshot(p_order_id, v_inv_at));

  UPDATE orders
  SET
    invoice_number       = v_clean_vch,
    tally_voucher_number = v_clean_vch,
    tally_voucher_guid   = v_clean_guid,
    tally_master_id      = v_clean_mid,
    tally_sync_status    = 'POSTED',
    tally_sync_error     = NULL,
    invoiced_at          = v_inv_at,
    issuance_snapshot    = v_snapshot,
    tally_synced_at      = NOW()
  WHERE id = p_order_id;

  RETURN jsonb_build_object('idempotent', FALSE, 'voucher_number', v_clean_vch);
END;
$$;

-- ── 3. P1-C3: Mandatory Attempt ID in finalize_tally_invoice & Legacy Recovery ──

CREATE OR REPLACE FUNCTION finalize_tally_invoice(
  p_order_id        UUID,
  p_invoice_pdf_url TEXT,
  p_line_totals     JSONB DEFAULT '[]'::JSONB,
  p_attempt_id      UUID DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order         RECORD;
  v_clean_path    TEXT := TRIM(COALESCE(p_invoice_pdf_url, ''));
  v_expected_cnt  INT := 0;
  v_provided_cnt  INT := 0;
  v_distinct_cnt  INT := 0;
  v_entry         JSONB;
  v_line_id       UUID;
  v_eff_unit      NUMERIC;
  v_line_total    NUMERIC;
  v_line_row      RECORD;
  v_expected_unit NUMERIC;
  v_expected_tot  NUMERIC;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF v_clean_path = '' THEN
    RAISE EXCEPTION 'Uploaded invoice PDF path is required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, status::TEXT AS status, order_discount_pct, tally_sync_status,
         tally_voucher_number, issuance_attempt_id, issuance_operator_id,
         issuance_issuer_mode, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Order issuance mode mismatch (expected TALLY)';
  END IF;

  IF v_order.tally_sync_status <> 'POSTED'
     OR TRIM(COALESCE(v_order.tally_voucher_number, '')) = '' THEN
    RAISE EXCEPTION 'Cannot finalize invoice before verified Tally voucher identity is recorded';
  END IF;

  -- Mandatory attempt_id whenever order has an issuance_attempt_id
  IF v_order.issuance_attempt_id IS NULL THEN
    RAISE EXCEPTION 'Legacy order without issuance_attempt_id must use supervised legacy recovery';
  END IF;

  IF p_attempt_id IS NULL OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id THEN
    RAISE EXCEPTION 'Mandatory matching issuance_attempt_id is required for order %', p_order_id;
  END IF;

  IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_tally\_' || p_attempt_id::TEXT || '\_%') ESCAPE '\' THEN
    RAISE EXCEPTION 'Invoice PDF path does not match order % and attempt %', p_order_id, p_attempt_id;
  END IF;

  IF v_order.issuance_operator_id IS NOT NULL
     AND v_order.issuance_operator_id IS DISTINCT FROM auth.uid()
     AND NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only the issuing operator or an admin can finalize this PDF';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER')
     AND v_order.invoice_pdf_url IS NOT NULL
     AND TRIM(v_order.invoice_pdf_url) <> '' THEN
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'invoices' AND name = v_clean_path
  ) THEN
    RAISE EXCEPTION 'Invoice PDF object % not found in invoices bucket', v_clean_path;
  END IF;

  SELECT COUNT(*)::INT INTO v_expected_cnt
  FROM order_line_items
  WHERE order_id = p_order_id;

  v_provided_cnt := COALESCE(jsonb_array_length(COALESCE(p_line_totals, '[]'::JSONB)), 0);
  SELECT COUNT(DISTINCT (e ->> 'id')::UUID)::INT INTO v_distinct_cnt
  FROM jsonb_array_elements(COALESCE(p_line_totals, '[]'::JSONB)) AS e;

  IF v_expected_cnt = 0 OR v_provided_cnt <> v_expected_cnt OR v_distinct_cnt <> v_expected_cnt THEN
    RAISE EXCEPTION 'Line totals count (%) or distinct IDs (%) do not match expected order lines (%)',
      v_provided_cnt, v_distinct_cnt, v_expected_cnt;
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(p_line_totals) LOOP
    v_line_id    := (v_entry ->> 'id')::UUID;
    v_eff_unit   := (v_entry ->> 'effective_unit_price')::NUMERIC;
    v_line_total := (v_entry ->> 'line_total')::NUMERIC;

    SELECT id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate
    INTO v_line_row
    FROM order_line_items
    WHERE id = v_line_id AND order_id = p_order_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Line item % does not belong to order %', v_line_id, p_order_id;
    END IF;

    v_expected_unit := v_line_row.mrp_snapshot
      * (1 - COALESCE(v_line_row.std_discount_rate_snapshot, 0) / 100.0)
      * (1 - COALESCE(v_line_row.additional_discount_rate, 0) / 100.0)
      * (1 - COALESCE(v_order.order_discount_pct, 0) / 100.0);
    v_expected_tot := ROUND((v_expected_unit * v_line_row.qty)::NUMERIC, 2);

    IF v_eff_unit IS NULL OR v_line_total IS NULL OR v_eff_unit < 0 OR v_line_total < 0
       OR ABS(v_eff_unit - v_expected_unit) > 0.02
       OR ABS(v_line_total - v_expected_tot) > 0.05 THEN
      RAISE EXCEPTION 'Invalid authoritative line totals for line item %', v_line_id;
    END IF;

    UPDATE order_line_items
    SET effective_unit_price = v_eff_unit, line_total = v_line_total
    WHERE id = v_line_id AND order_id = p_order_id;
  END LOOP;

  UPDATE orders
  SET
    status          = CASE WHEN status::TEXT = 'SENT_TO_CUSTOMER' THEN 'SENT_TO_CUSTOMER'::order_status ELSE 'INVOICED'::order_status END,
    invoice_pdf_url = v_clean_path,
    invoiced_at     = COALESCE(invoiced_at, NOW())
  WHERE id = p_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION finalize_legacy_tally_invoice_pdf(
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
  v_order         RECORD;
  v_clean_path    TEXT := TRIM(COALESCE(p_invoice_pdf_url, ''));
  v_expected_cnt  INT := 0;
  v_provided_cnt  INT := 0;
  v_distinct_cnt  INT := 0;
  v_entry         JSONB;
  v_line_id       UUID;
  v_eff_unit      NUMERIC;
  v_line_total    NUMERIC;
  v_line_row      RECORD;
  v_expected_unit NUMERIC;
  v_expected_tot  NUMERIC;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_%') ESCAPE '\' THEN
    RAISE EXCEPTION 'Invalid invoice PDF path for legacy order %', p_order_id;
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, status::TEXT AS status, order_discount_pct, tally_sync_status,
         tally_voucher_number, issuance_attempt_id, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_attempt_id IS NOT NULL THEN
    RAISE EXCEPTION 'Order % has an issuance_attempt_id; use finalize_tally_invoice instead', p_order_id;
  END IF;

  IF v_order.tally_sync_status <> 'POSTED'
     OR TRIM(COALESCE(v_order.tally_voucher_number, '')) = '' THEN
    RAISE EXCEPTION 'Legacy recovery requires an already POSTED Tally voucher';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER')
     AND v_order.invoice_pdf_url IS NOT NULL
     AND TRIM(v_order.invoice_pdf_url) <> '' THEN
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects WHERE bucket_id = 'invoices' AND name = v_clean_path
  ) THEN
    RAISE EXCEPTION 'Invoice PDF object % not found in invoices bucket', v_clean_path;
  END IF;

  SELECT COUNT(*)::INT INTO v_expected_cnt FROM order_line_items WHERE order_id = p_order_id;
  v_provided_cnt := COALESCE(jsonb_array_length(COALESCE(p_line_totals, '[]'::JSONB)), 0);
  SELECT COUNT(DISTINCT (e ->> 'id')::UUID)::INT INTO v_distinct_cnt
  FROM jsonb_array_elements(COALESCE(p_line_totals, '[]'::JSONB)) AS e;

  IF v_expected_cnt = 0 OR v_provided_cnt <> v_expected_cnt OR v_distinct_cnt <> v_expected_cnt THEN
    RAISE EXCEPTION 'Line totals count or distinct IDs mismatch';
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(p_line_totals) LOOP
    v_line_id    := (v_entry ->> 'id')::UUID;
    v_eff_unit   := (v_entry ->> 'effective_unit_price')::NUMERIC;
    v_line_total := (v_entry ->> 'line_total')::NUMERIC;

    SELECT id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate
    INTO v_line_row
    FROM order_line_items
    WHERE id = v_line_id AND order_id = p_order_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Line item % does not belong to order %', v_line_id, p_order_id;
    END IF;

    v_expected_unit := v_line_row.mrp_snapshot
      * (1 - COALESCE(v_line_row.std_discount_rate_snapshot, 0) / 100.0)
      * (1 - COALESCE(v_line_row.additional_discount_rate, 0) / 100.0)
      * (1 - COALESCE(v_order.order_discount_pct, 0) / 100.0);
    v_expected_tot := ROUND((v_expected_unit * v_line_row.qty)::NUMERIC, 2);

    IF v_eff_unit IS NULL OR v_line_total IS NULL OR v_eff_unit < 0 OR v_line_total < 0
       OR ABS(v_eff_unit - v_expected_unit) > 0.02
       OR ABS(v_line_total - v_expected_tot) > 0.05 THEN
      RAISE EXCEPTION 'Invalid authoritative line totals for line item %', v_line_id;
    END IF;

    UPDATE order_line_items
    SET effective_unit_price = v_eff_unit, line_total = v_line_total
    WHERE id = v_line_id AND order_id = p_order_id;
  END LOOP;

  UPDATE orders
  SET
    status          = CASE WHEN status::TEXT = 'SENT_TO_CUSTOMER' THEN 'SENT_TO_CUSTOMER'::order_status ELSE 'INVOICED'::order_status END,
    invoice_pdf_url = v_clean_path,
    invoiced_at     = COALESCE(invoiced_at, NOW())
  WHERE id = p_order_id;
END;
$$;
