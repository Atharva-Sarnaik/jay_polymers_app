-- ============================================================
-- 019_phase1_final_corrections.sql
-- Jay Polymers — Targeted Final Phase 1 Corrections
-- ============================================================

-- ── 1. Historical Issuance Snapshot Column on Orders ──────────

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS issuance_snapshot JSONB NULL;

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
       OR NEW.order_discount_pct IS DISTINCT FROM OLD.order_discount_pct THEN
      RAISE EXCEPTION 'Forbidden: protected invoice, ownership, or financial fields cannot be modified directly';
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

-- ── 2. Explicit Issuer Mode Guard & Admin-Only Standalone Authorization ──

CREATE OR REPLACE FUNCTION guard_tally_config_standalone_auth()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     OR current_setting('app.trusted_tally_config_write', true) = '1' THEN
    RETURN NEW;
  END IF;

  -- Direct authenticated updates cannot grant standalone authorization or change issuer_mode to STANDALONE
  IF NEW.issuer_mode = 'STANDALONE' AND (OLD.issuer_mode IS DISTINCT FROM 'STANDALONE') THEN
    IF NOT (is_active_user() AND is_admin()) THEN
      RAISE EXCEPTION 'Forbidden: only administrators can authorize STANDALONE mode';
    END IF;
    NEW.standalone_authorized_by := auth.uid();
    NEW.standalone_authorized_at := NOW();
  END IF;

  IF (NEW.standalone_authorized_by IS DISTINCT FROM OLD.standalone_authorized_by
      OR NEW.standalone_authorized_at IS DISTINCT FROM OLD.standalone_authorized_at)
     AND NOT (is_active_user() AND is_admin()) THEN
    RAISE EXCEPTION 'Forbidden: only administrators can modify standalone authorization metadata';
  END IF;

  -- Disabling Tally never automatically enables standalone
  IF NEW.is_enabled = FALSE AND OLD.is_enabled = TRUE AND NEW.issuer_mode = 'TALLY' THEN
    NEW.issuer_mode := 'DISABLED';
    NEW.standalone_authorized_by := NULL;
    NEW.standalone_authorized_at := NULL;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_tally_config_standalone_auth ON tally_config;
CREATE TRIGGER trg_guard_tally_config_standalone_auth
  BEFORE UPDATE ON tally_config
  FOR EACH ROW
  EXECUTE FUNCTION guard_tally_config_standalone_auth();

CREATE OR REPLACE FUNCTION set_tally_issuer_mode(p_mode TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_mode TEXT := UPPER(TRIM(COALESCE(p_mode, '')));
  v_cfg  RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF v_mode NOT IN ('TALLY', 'STANDALONE', 'DISABLED', 'MAINTENANCE') THEN
    RAISE EXCEPTION 'Invalid issuer mode: %', p_mode;
  END IF;

  IF v_mode = 'STANDALONE' AND NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only administrators can authorize STANDALONE mode';
  END IF;

  SELECT id, company_name INTO v_cfg FROM tally_config LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration not found';
  END IF;

  IF v_mode = 'TALLY' AND TRIM(COALESCE(v_cfg.company_name, '')) = '' THEN
    RAISE EXCEPTION 'Company name is required before enabling TALLY mode';
  END IF;

  PERFORM set_config('app.trusted_tally_config_write', '1', TRUE);

  UPDATE tally_config
  SET
    issuer_mode = v_mode,
    is_enabled  = (v_mode = 'TALLY'),
    standalone_authorized_by = CASE WHEN v_mode = 'STANDALONE' THEN auth.uid() ELSE NULL END,
    standalone_authorized_at = CASE WHEN v_mode = 'STANDALONE' THEN NOW() ELSE NULL END
  WHERE id = v_cfg.id;

  RETURN jsonb_build_object('issuer_mode', v_mode);
END;
$$;

-- ── 3. Operator-Bound Tally Lifecycle Transitions ─────────────

CREATE OR REPLACE FUNCTION release_tally_reservation_before_send(
  p_order_id   UUID,
  p_attempt_id UUID,
  p_error      TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, tally_sync_status, issuance_attempt_id, issuance_issuer_mode, issuance_operator_id
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_operator_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden: only the reserving operator can release this issuance attempt';
  END IF;

  IF v_order.tally_sync_status <> 'RESERVING'
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Cannot release reservation: state=% attempt mismatch or wrong issuer.', v_order.tally_sync_status;
  END IF;

  UPDATE orders
  SET
    tally_sync_status = 'FAILED',
    tally_sync_error  = NULLIF(TRIM(COALESCE(p_error, '')), ''),
    tally_synced_at   = NOW()
  WHERE id = p_order_id;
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
  v_cust       RECORD;
  v_settings   RECORD;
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

  SELECT id, customer_id, order_discount_pct, tally_sync_status, issuance_attempt_id,
         issuance_issuer_mode, issuance_operator_id, tally_voucher_number,
         tally_voucher_guid, tally_master_id, invoiced_at, issuance_snapshot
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

  SELECT name, gstin, address INTO v_cust FROM customers WHERE id = v_order.customer_id;
  SELECT company_name, seller_gstin, seller_address, round_off_enabled, invoice_terms
  INTO v_settings FROM app_settings LIMIT 1;

  v_inv_at := COALESCE(v_order.invoiced_at, NOW());
  v_snapshot := COALESCE(v_order.issuance_snapshot, jsonb_build_object(
    'company_name', v_settings.company_name,
    'seller_gstin', v_settings.seller_gstin,
    'seller_address', v_settings.seller_address,
    'round_off_enabled', v_settings.round_off_enabled,
    'invoice_terms', v_settings.invoice_terms,
    'customer_name', v_cust.name,
    'customer_gstin', v_cust.gstin,
    'customer_address', v_cust.address,
    'order_discount_pct', v_order.order_discount_pct,
    'invoiced_at', v_inv_at
  ));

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

CREATE OR REPLACE FUNCTION record_tally_voucher_outcome(
  p_order_id   UUID,
  p_attempt_id UUID,
  p_status     TEXT,
  p_error      TEXT DEFAULT NULL,
  p_master_id  TEXT DEFAULT NULL,
  p_guid       TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF p_status NOT IN ('FAILED', 'UNCERTAIN') THEN
    RAISE EXCEPTION 'Invalid outcome status: %', p_status;
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, tally_sync_status, issuance_attempt_id, issuance_issuer_mode, issuance_operator_id
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_operator_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden: only the reserving operator can record this outcome';
  END IF;

  IF v_order.tally_sync_status = 'POSTED' THEN
    RAISE EXCEPTION 'Cannot overwrite already POSTED voucher with %.', p_status;
  END IF;

  -- Never downgrade an UNCERTAIN attempt to retryable FAILED via ordinary outcome recording
  IF v_order.tally_sync_status = 'UNCERTAIN' AND p_status = 'FAILED' THEN
    RAISE EXCEPTION 'Cannot downgrade UNCERTAIN attempt to FAILED without supervised resolution.';
  END IF;

  IF v_order.tally_sync_status <> 'RESERVING'
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Invalid outcome transition from state % or mismatched attempt_id.', v_order.tally_sync_status;
  END IF;

  UPDATE orders
  SET
    tally_sync_status  = p_status,
    tally_sync_error   = NULLIF(TRIM(COALESCE(p_error, '')), ''),
    tally_master_id    = COALESCE(NULLIF(TRIM(COALESCE(p_master_id, '')), ''), tally_master_id),
    tally_voucher_guid = COALESCE(NULLIF(TRIM(COALESCE(p_guid, '')), ''), tally_voucher_guid),
    tally_synced_at    = NOW()
  WHERE id = p_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION resolve_tally_reservation_supervised(
  p_order_id       UUID,
  p_resolution     TEXT,
  p_voucher_number TEXT DEFAULT NULL,
  p_guid           TEXT DEFAULT NULL,
  p_master_id      TEXT DEFAULT NULL,
  p_note           TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, tally_sync_status, issuance_issuer_mode
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Supervised Tally recovery only applies to TALLY reservations.';
  END IF;

  IF v_order.tally_sync_status NOT IN ('RESERVING', 'UNCERTAIN') THEN
    RAISE EXCEPTION 'Supervised resolution only applies to RESERVING or UNCERTAIN orders.';
  END IF;

  IF p_resolution = 'RELEASE_TO_FAILED' THEN
    UPDATE orders
    SET
      tally_sync_status = 'FAILED',
      tally_sync_error  = COALESCE(NULLIF(TRIM(COALESCE(p_note, '')), ''), 'Released after supervised Tally verification'),
      tally_synced_at   = NOW()
    WHERE id = p_order_id;
  ELSIF p_resolution = 'CONFIRM_POSTED' THEN
    IF TRIM(COALESCE(p_voucher_number, '')) = ''
       OR (TRIM(COALESCE(p_guid, '')) = '' AND TRIM(COALESCE(p_master_id, '')) = '') THEN
      RAISE EXCEPTION 'CONFIRM_POSTED requires verified voucher number and GUID or Master ID';
    END IF;
    UPDATE orders
    SET
      invoice_number       = TRIM(p_voucher_number),
      tally_voucher_number = TRIM(p_voucher_number),
      tally_voucher_guid   = NULLIF(TRIM(COALESCE(p_guid, '')), ''),
      tally_master_id      = NULLIF(TRIM(COALESCE(p_master_id, '')), ''),
      tally_sync_status    = 'POSTED',
      tally_sync_error     = NULL,
      invoiced_at          = COALESCE(invoiced_at, NOW()),
      tally_synced_at      = NOW()
    WHERE id = p_order_id;
  ELSE
    RAISE EXCEPTION 'Invalid supervised resolution: %', p_resolution;
  END IF;
END;
$$;

-- ── 4. Complete Financial Line Validation in finalize_tally_invoice ──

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

  IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_%') ESCAPE '\' THEN
    RAISE EXCEPTION 'Invalid invoice PDF path for order %', p_order_id;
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

  IF v_order.issuance_issuer_mode IS NOT NULL AND v_order.issuance_issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Order issuance mode mismatch';
  END IF;

  IF v_order.tally_sync_status <> 'POSTED'
     OR TRIM(COALESCE(v_order.tally_voucher_number, '')) = '' THEN
    RAISE EXCEPTION 'Cannot finalize invoice before verified Tally voucher identity is recorded';
  END IF;

  IF p_attempt_id IS NOT NULL THEN
    IF v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id THEN
      RAISE EXCEPTION 'Issuance attempt mismatch for order %', p_order_id;
    END IF;
    IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_tally\_' || p_attempt_id::TEXT || '\_%') ESCAPE '\' THEN
      RAISE EXCEPTION 'Invoice PDF path does not match attempt %', p_attempt_id;
    END IF;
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
    SET
      effective_unit_price = v_eff_unit,
      line_total           = v_line_total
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

-- ── 5. Secure Standalone Invoice Functions (service_role + verified operator) ──

DROP FUNCTION IF EXISTS reserve_standalone_invoice_issuance(UUID, BIGINT);
CREATE OR REPLACE FUNCTION reserve_standalone_invoice_issuance(
  p_order_id                UUID,
  p_expected_config_version BIGINT,
  p_operator_id             UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_service     BOOLEAN := (COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon'));
  v_operator       UUID := CASE WHEN v_is_service THEN p_operator_id ELSE auth.uid() END;
  v_tally_count    INT := 0;
  v_tally_cfg      RECORD;
  v_settings_count INT := 0;
  v_settings       RECORD;
  v_order          RECORD;
  v_line_count     INT := 0;
  v_attempt_id     UUID := gen_random_uuid();
  v_inv_num        TEXT;
BEGIN
  IF v_operator IS NULL THEN
    RAISE EXCEPTION 'Forbidden: authenticated operator ID is required';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM profiles
    WHERE id = v_operator AND is_active = TRUE AND role IN ('admin', 'accountant')
  ) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant operator required';
  END IF;

  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Configuration version is required for standalone issuance.';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_tally_count FROM tally_config;
  IF v_tally_count <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous (count=%).', v_tally_count;
  END IF;

  SELECT id, issuer_mode, is_enabled, standalone_authorized_by, config_version
  INTO v_tally_cfg
  FROM tally_config
  LIMIT 1;

  IF v_tally_cfg.issuer_mode <> 'STANDALONE'
     OR COALESCE(v_tally_cfg.is_enabled, TRUE) <> FALSE
     OR v_tally_cfg.standalone_authorized_by IS NULL THEN
    RAISE EXCEPTION 'Standalone invoicing is not explicitly authorized (mode=%).', v_tally_cfg.issuer_mode;
  END IF;

  IF v_tally_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Configuration is stale (expected %, actual %). Refresh and retry.',
      p_expected_config_version, v_tally_cfg.config_version;
  END IF;

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%).', v_settings_count;
  END IF;

  SELECT require_chit_before_invoice INTO v_settings FROM app_settings LIMIT 1;
  IF v_settings.require_chit_before_invoice IS NULL THEN
    RAISE EXCEPTION 'Business settings are incomplete.';
  END IF;

  SELECT id, status::TEXT AS status, tally_sync_status, invoice_number, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER')
     AND v_order.invoice_pdf_url IS NOT NULL
     AND TRIM(v_order.invoice_pdf_url) <> '' THEN
    RAISE EXCEPTION 'Order is already invoiced with PDF.';
  END IF;

  IF v_order.tally_sync_status IN ('POSTED', 'UNCERTAIN', 'RESERVING') THEN
    RAISE EXCEPTION 'Order has an active or completed Tally/issuance state (%).', v_order.tally_sync_status;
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

  v_inv_num := NULLIF(TRIM(COALESCE(v_order.invoice_number, '')), '');
  IF v_inv_num IS NULL THEN
    v_inv_num := generate_invoice_number();
  END IF;

  UPDATE orders
  SET
    invoice_number          = v_inv_num,
    tally_sync_status       = 'RESERVING',
    issuance_attempt_id     = v_attempt_id,
    issuance_operator_id    = v_operator,
    issuance_issuer_mode    = 'STANDALONE',
    issuance_config_version = v_tally_cfg.config_version,
    issuance_reserved_at    = NOW()
  WHERE id = p_order_id;

  RETURN jsonb_build_object(
    'reserved', TRUE,
    'attempt_id', v_attempt_id,
    'invoice_number', v_inv_num,
    'config_version', v_tally_cfg.config_version
  );
END;
$$;

DROP FUNCTION IF EXISTS finalize_standalone_invoice(UUID, UUID, TEXT, JSONB);
CREATE OR REPLACE FUNCTION finalize_standalone_invoice(
  p_order_id        UUID,
  p_attempt_id      UUID,
  p_invoice_pdf_url TEXT,
  p_line_totals     JSONB DEFAULT '[]'::JSONB,
  p_operator_id     UUID DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_service    BOOLEAN := (COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon'));
  v_operator      UUID := CASE WHEN v_is_service THEN p_operator_id ELSE auth.uid() END;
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
  IF v_operator IS NULL THEN
    RAISE EXCEPTION 'Forbidden: authenticated operator ID is required';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM profiles
    WHERE id = v_operator AND is_active = TRUE AND role IN ('admin', 'accountant')
  ) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant operator required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, status::TEXT AS status, order_discount_pct, tally_sync_status,
         issuance_attempt_id, issuance_issuer_mode, issuance_operator_id
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.issuance_operator_id IS DISTINCT FROM v_operator THEN
    RAISE EXCEPTION 'Forbidden: only the reserving operator can finalize this standalone invoice';
  END IF;

  IF v_order.tally_sync_status <> 'RESERVING'
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'STANDALONE' THEN
    RAISE EXCEPTION 'Standalone reservation mismatch for order %', p_order_id;
  END IF;

  IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_standalone\_' || p_attempt_id::TEXT || '\_%') ESCAPE '\' THEN
    RAISE EXCEPTION 'Invalid standalone invoice PDF path for order % / attempt %', p_order_id, p_attempt_id;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'invoices' AND name = v_clean_path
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
    status            = CASE WHEN status::TEXT = 'SENT_TO_CUSTOMER' THEN 'SENT_TO_CUSTOMER'::order_status ELSE 'INVOICED'::order_status END,
    invoice_pdf_url   = v_clean_path,
    invoiced_at       = COALESCE(invoiced_at, NOW()),
    tally_sync_status = 'NOT_POSTED'
  WHERE id = p_order_id;
END;
$$;

DROP FUNCTION IF EXISTS release_standalone_invoice_reservation(UUID, UUID);
CREATE OR REPLACE FUNCTION release_standalone_invoice_reservation(
  p_order_id    UUID,
  p_attempt_id  UUID,
  p_operator_id UUID DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_service BOOLEAN := (COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon'));
  v_operator   UUID := CASE WHEN v_is_service THEN p_operator_id ELSE auth.uid() END;
BEGIN
  IF v_operator IS NULL THEN
    RAISE EXCEPTION 'Forbidden: authenticated operator ID is required';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  UPDATE orders
  SET tally_sync_status = 'NOT_POSTED'
  WHERE id = p_order_id
    AND tally_sync_status = 'RESERVING'
    AND issuance_attempt_id = p_attempt_id
    AND issuance_issuer_mode = 'STANDALONE'
    AND issuance_operator_id = v_operator
    AND status::TEXT NOT IN ('INVOICED', 'SENT_TO_CUSTOMER');
END;
$$;

REVOKE ALL ON FUNCTION reserve_standalone_invoice_issuance(UUID, BIGINT, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION finalize_standalone_invoice(UUID, UUID, TEXT, JSONB, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION release_standalone_invoice_reservation(UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION reserve_standalone_invoice_issuance(UUID, BIGINT, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION finalize_standalone_invoice(UUID, UUID, TEXT, JSONB, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION release_standalone_invoice_reservation(UUID, UUID, UUID) TO service_role;
