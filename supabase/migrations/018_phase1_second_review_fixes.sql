-- ============================================================
-- 018_phase1_second_review_fixes.sql
-- Jay Polymers — Phase 1 Second Independent Review Corrections
-- ============================================================

-- ── 1. Explicit Issuer Mode & Integer Configuration Versioning ──

ALTER TABLE tally_config
  ADD COLUMN IF NOT EXISTS issuer_mode TEXT NOT NULL DEFAULT 'UNCONFIGURED',
  ADD COLUMN IF NOT EXISTS config_version BIGINT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS standalone_authorized_by UUID NULL,
  ADD COLUMN IF NOT EXISTS standalone_authorized_at TIMESTAMPTZ NULL;

ALTER TABLE tally_config DROP CONSTRAINT IF EXISTS tally_config_issuer_mode_check;
ALTER TABLE tally_config ADD CONSTRAINT tally_config_issuer_mode_check
  CHECK (issuer_mode IN ('UNCONFIGURED', 'TALLY', 'STANDALONE', 'DISABLED', 'MAINTENANCE'));

-- Preserve enabled Tally configs; never auto-authorize standalone when Tally is disabled
UPDATE tally_config
SET issuer_mode = CASE
  WHEN COALESCE(is_enabled, FALSE) = TRUE AND TRIM(COALESCE(company_name, '')) <> '' THEN 'TALLY'
  ELSE 'DISABLED'
END
WHERE issuer_mode = 'UNCONFIGURED';

CREATE OR REPLACE FUNCTION bump_tally_config_version()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  NEW.config_version := COALESCE(OLD.config_version, 1) + 1;
  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_bump_tally_config_version ON tally_config;
CREATE TRIGGER trg_bump_tally_config_version
  BEFORE UPDATE ON tally_config
  FOR EACH ROW
  EXECUTE FUNCTION bump_tally_config_version();

-- ── 2. Durable Issuance Attempt Columns on Orders ─────────────

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS issuance_attempt_id UUID NULL,
  ADD COLUMN IF NOT EXISTS issuance_operator_id UUID NULL,
  ADD COLUMN IF NOT EXISTS issuance_issuer_mode TEXT NULL,
  ADD COLUMN IF NOT EXISTS issuance_company_name TEXT NULL,
  ADD COLUMN IF NOT EXISTS issuance_config_version BIGINT NULL,
  ADD COLUMN IF NOT EXISTS issuance_reserved_at TIMESTAMPTZ NULL;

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

-- ── 3. Offline Draft Ownership (Fail-Closed, No Admin Override) ──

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

  IF v_clean_draft_id IS NOT NULL THEN
    SELECT id, customer_id, employee_id
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      -- Explicit fail-closed ownership check: admin cannot replay another user's draft
      v_owner_matches := CASE
        WHEN v_role = 'customer'
          THEN v_existing.customer_id = v_uid AND v_existing.employee_id IS NULL
        WHEN v_role IN ('employee', 'accountant', 'admin')
          THEN v_existing.employee_id IS NOT NULL AND v_existing.employee_id = v_uid
        ELSE FALSE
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

  IF v_enforce_credit AND COALESCE(v_customer.credit_limit, 0) > 0 THEN
    SELECT COALESCE(SUM(
      GREATEST(0, COALESCE(o.total_amount, 0) - COALESCE(o.paid_amount, 0))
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

-- ── 4. NULL-Safe get_authorized_invoice_path ──────────────────

CREATE OR REPLACE FUNCTION get_authorized_invoice_path(p_order_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_path  TEXT;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  SELECT id, customer_id, employee_id, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id;

  IF NOT FOUND OR v_order.invoice_pdf_url IS NULL OR TRIM(v_order.invoice_pdf_url) = '' THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  IF NOT (
    is_admin()
    OR is_accountant()
    OR (v_order.customer_id IS NOT NULL AND v_order.customer_id = auth.uid())
    OR (v_order.employee_id IS NOT NULL AND v_order.employee_id = auth.uid())
  ) THEN
    RAISE EXCEPTION 'Forbidden: you do not have access to this invoice';
  END IF;

  v_path := normalize_invoice_object_name(v_order.invoice_pdf_url);
  IF v_path IS NULL OR TRIM(v_path) = '' THEN
    RAISE EXCEPTION 'Invoice path is invalid';
  END IF;
  RETURN v_path;
END;
$$;

-- ── 5. Protected Tally Reservation State Machine ──────────────

DROP FUNCTION IF EXISTS reserve_tally_invoice_issuance(UUID, TIMESTAMPTZ);
CREATE OR REPLACE FUNCTION reserve_tally_invoice_issuance(
  p_order_id                UUID,
  p_expected_config_version BIGINT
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
  v_attempt_id     UUID := gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Configuration version is required for Tally issuance.';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_tally_count FROM tally_config;
  IF v_tally_count <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous (count=%).', v_tally_count;
  END IF;

  SELECT id, issuer_mode, is_enabled, company_name, config_version
  INTO v_tally_cfg
  FROM tally_config
  LIMIT 1;

  IF v_tally_cfg.issuer_mode <> 'TALLY'
     OR NOT COALESCE(v_tally_cfg.is_enabled, FALSE)
     OR TRIM(COALESCE(v_tally_cfg.company_name, '')) = '' THEN
    RAISE EXCEPTION 'Tally invoicing is not explicitly enabled (mode=%).', v_tally_cfg.issuer_mode;
  END IF;

  IF v_tally_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Tally configuration is stale (expected %, actual %). Refresh and retry.',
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

  SELECT id, status::TEXT AS status, tally_sync_status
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
    tally_sync_status       = 'RESERVING',
    tally_sync_error        = NULL,
    tally_synced_at         = NOW(),
    issuance_attempt_id     = v_attempt_id,
    issuance_operator_id    = auth.uid(),
    issuance_issuer_mode    = 'TALLY',
    issuance_company_name   = v_tally_cfg.company_name,
    issuance_config_version = v_tally_cfg.config_version,
    issuance_reserved_at    = NOW()
  WHERE id = p_order_id;

  RETURN jsonb_build_object(
    'reserved', TRUE,
    'attempt_id', v_attempt_id,
    'reference', 'ORD-' || UPPER(LEFT(p_order_id::TEXT, 8)),
    'company_name', v_tally_cfg.company_name,
    'config_version', v_tally_cfg.config_version
  );
END;
$$;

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

  SELECT id, tally_sync_status, issuance_attempt_id, issuance_issuer_mode
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.tally_sync_status <> 'RESERVING'
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'TALLY' THEN
    RAISE EXCEPTION 'Cannot release reservation: state=% attempt mismatch or already finalized.', v_order.tally_sync_status;
  END IF;

  UPDATE orders
  SET
    tally_sync_status = 'FAILED',
    tally_sync_error  = NULLIF(TRIM(COALESCE(p_error, '')), ''),
    tally_synced_at   = NOW()
  WHERE id = p_order_id;
END;
$$;

DROP FUNCTION IF EXISTS record_tally_voucher_posted(UUID, TEXT, TEXT, TEXT);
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
         tally_voucher_number, tally_voucher_guid, tally_master_id
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  -- Idempotent repeat of exact same completion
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

  UPDATE orders
  SET
    invoice_number       = v_clean_vch,
    tally_voucher_number = v_clean_vch,
    tally_voucher_guid   = v_clean_guid,
    tally_master_id      = v_clean_mid,
    tally_sync_status    = 'POSTED',
    tally_sync_error     = NULL,
    invoiced_at          = COALESCE(invoiced_at, NOW()),
    tally_synced_at      = NOW()
  WHERE id = p_order_id;

  RETURN jsonb_build_object('idempotent', FALSE, 'voucher_number', v_clean_vch);
END;
$$;

DROP FUNCTION IF EXISTS record_tally_voucher_outcome(UUID, TEXT, TEXT, TEXT, TEXT);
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

  SELECT id, tally_sync_status, issuance_attempt_id, issuance_issuer_mode
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  -- Never allow stale or delayed failure to overwrite a POSTED voucher
  IF v_order.tally_sync_status = 'POSTED' THEN
    RAISE EXCEPTION 'Cannot overwrite already POSTED voucher with %.', p_status;
  END IF;

  IF v_order.tally_sync_status NOT IN ('RESERVING', 'UNCERTAIN')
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

  SELECT id, tally_sync_status
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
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

-- ── 6. Hardened finalize_tally_invoice (Ownership, Storage, Line Totals, SENT_TO_CUSTOMER) ──

DROP FUNCTION IF EXISTS finalize_tally_invoice(UUID, TEXT, JSONB);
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
  v_matched_cnt   INT := 0;
  v_entry         JSONB;
  v_line_id       UUID;
  v_eff_unit      NUMERIC;
  v_line_total    NUMERIC;
  v_line_row      RECORD;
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

  SELECT id, status::TEXT AS status, tally_sync_status, tally_voucher_number,
         issuance_attempt_id, invoice_pdf_url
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

  IF p_attempt_id IS NOT NULL AND v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id THEN
    RAISE EXCEPTION 'Issuance attempt mismatch for order %', p_order_id;
  END IF;

  -- Idempotent if complete PDF is already attached and order is INVOICED or SENT_TO_CUSTOMER
  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER')
     AND v_order.invoice_pdf_url IS NOT NULL
     AND TRIM(v_order.invoice_pdf_url) <> '' THEN
    RETURN;
  END IF;

  -- Verify storage object actually exists in the private invoices bucket
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'invoices' AND name = v_clean_path
  ) THEN
    RAISE EXCEPTION 'Invoice PDF object % not found in invoices bucket', v_clean_path;
  END IF;

  -- Validate line totals against complete expected order lines
  SELECT COUNT(*)::INT INTO v_expected_cnt
  FROM order_line_items
  WHERE order_id = p_order_id;

  v_provided_cnt := COALESCE(jsonb_array_length(COALESCE(p_line_totals, '[]'::JSONB)), 0);
  IF v_expected_cnt = 0 OR v_provided_cnt <> v_expected_cnt THEN
    RAISE EXCEPTION 'Line totals count (%) does not match order line items (%)', v_provided_cnt, v_expected_cnt;
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(p_line_totals) LOOP
    v_line_id    := (v_entry ->> 'id')::UUID;
    v_eff_unit   := (v_entry ->> 'effective_unit_price')::NUMERIC;
    v_line_total := (v_entry ->> 'line_total')::NUMERIC;

    SELECT id, qty INTO v_line_row
    FROM order_line_items
    WHERE id = v_line_id AND order_id = p_order_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Line item % does not belong to order %', v_line_id, p_order_id;
    END IF;

    IF v_eff_unit IS NULL OR v_line_total IS NULL OR v_eff_unit < 0 OR v_line_total < 0
       OR ABS(v_line_total - ROUND((v_eff_unit * v_line_row.qty)::NUMERIC, 2)) > 0.02 THEN
      RAISE EXCEPTION 'Invalid line totals for line item %', v_line_id;
    END IF;

    UPDATE order_line_items
    SET
      effective_unit_price = v_eff_unit,
      line_total           = v_line_total
    WHERE id = v_line_id AND order_id = p_order_id;

    v_matched_cnt := v_matched_cnt + 1;
  END LOOP;

  IF v_matched_cnt <> v_expected_cnt THEN
    RAISE EXCEPTION 'Incomplete line item finalization';
  END IF;

  UPDATE orders
  SET
    status          = CASE WHEN status::TEXT = 'SENT_TO_CUSTOMER' THEN 'SENT_TO_CUSTOMER'::order_status ELSE 'INVOICED'::order_status END,
    invoice_pdf_url = v_clean_path,
    invoiced_at     = COALESCE(invoiced_at, NOW())
  WHERE id = p_order_id;
END;
$$;

-- ── 7. Standalone Invoice Atomic Reservation & Finalization RPCs ──

CREATE OR REPLACE FUNCTION reserve_standalone_invoice_issuance(
  p_order_id                UUID,
  p_expected_config_version BIGINT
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
  v_attempt_id     UUID := gen_random_uuid();
  v_inv_num        TEXT;
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     AND current_setting('role', true) = 'service_role' THEN
    NULL; -- trusted Edge Function service_role
  ELSIF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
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

  SELECT id, status::TEXT AS status, tally_sync_status, invoice_number, invoice_pdf_url, issuance_attempt_id
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  -- Already completed with PDF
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
    issuance_operator_id    = auth.uid(),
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

CREATE OR REPLACE FUNCTION finalize_standalone_invoice(
  p_order_id        UUID,
  p_attempt_id      UUID,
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
  v_entry         JSONB;
  v_line_id       UUID;
  v_eff_unit      NUMERIC;
  v_line_total    NUMERIC;
BEGIN
  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT id, status::TEXT AS status, tally_sync_status, issuance_attempt_id, issuance_issuer_mode
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.tally_sync_status <> 'RESERVING'
     OR v_order.issuance_attempt_id IS DISTINCT FROM p_attempt_id
     OR v_order.issuance_issuer_mode IS DISTINCT FROM 'STANDALONE' THEN
    RAISE EXCEPTION 'Standalone reservation mismatch for order %', p_order_id;
  END IF;

  IF v_clean_path NOT LIKE ('invoices/' || p_order_id::TEXT || '\_%') ESCAPE '\' THEN
    RAISE EXCEPTION 'Invalid invoice PDF path for order %', p_order_id;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'invoices' AND name = v_clean_path
  ) THEN
    RAISE EXCEPTION 'Invoice PDF object % not found in invoices bucket', v_clean_path;
  END IF;

  SELECT COUNT(*)::INT INTO v_expected_cnt FROM order_line_items WHERE order_id = p_order_id;
  v_provided_cnt := COALESCE(jsonb_array_length(COALESCE(p_line_totals, '[]'::JSONB)), 0);
  IF v_expected_cnt = 0 OR v_provided_cnt <> v_expected_cnt THEN
    RAISE EXCEPTION 'Line totals count mismatch';
  END IF;

  FOR v_entry IN SELECT * FROM jsonb_array_elements(p_line_totals) LOOP
    v_line_id    := (v_entry ->> 'id')::UUID;
    v_eff_unit   := (v_entry ->> 'effective_unit_price')::NUMERIC;
    v_line_total := (v_entry ->> 'line_total')::NUMERIC;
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

CREATE OR REPLACE FUNCTION release_standalone_invoice_reservation(
  p_order_id   UUID,
  p_attempt_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  UPDATE orders
  SET tally_sync_status = 'NOT_POSTED'
  WHERE id = p_order_id
    AND tally_sync_status = 'RESERVING'
    AND issuance_attempt_id = p_attempt_id
    AND issuance_issuer_mode = 'STANDALONE'
    AND status::TEXT NOT IN ('INVOICED', 'SENT_TO_CUSTOMER');
END;
$$;
