-- ============================================================
-- 023_settings_versioning_and_permissions.sql
-- Jay Polymers — Phase 2: A04, A10, A11
-- Settings Versioning, Decimal Constraints, & Role Permissions
-- ============================================================

-- ── 1. A10 & A11: app_settings Versioning & Decimal Constraints ──

ALTER TABLE app_settings
  ADD COLUMN IF NOT EXISTS settings_version BIGINT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS updated_by UUID NULL;

ALTER TABLE app_settings DROP CONSTRAINT IF EXISTS app_settings_max_disc_check;
ALTER TABLE app_settings ADD CONSTRAINT app_settings_max_disc_check
  CHECK (max_accountant_discount_pct >= 0 AND max_accountant_discount_pct <= 100);

ALTER TABLE app_settings DROP CONSTRAINT IF EXISTS app_settings_default_gst_check;
ALTER TABLE app_settings ADD CONSTRAINT app_settings_default_gst_check
  CHECK (default_gst_rate_pct >= 0 AND default_gst_rate_pct <= 28);

ALTER TABLE customers DROP CONSTRAINT IF EXISTS customers_credit_limit_nonneg;
ALTER TABLE customers ADD CONSTRAINT customers_credit_limit_nonneg
  CHECK (credit_limit IS NULL OR credit_limit >= 0);

-- Prevent silent direct updates to app_settings or tally_config by non-admins
DROP POLICY IF EXISTS "app_settings_update_admin_acct" ON app_settings;
CREATE POLICY "app_settings_update_admin_only" ON app_settings FOR UPDATE
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "tally_config_manage_admin_acct" ON tally_config;
CREATE POLICY "tally_config_manage_admin_only" ON tally_config FOR ALL
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

-- Guard direct unversioned UPDATE on app_settings from authenticated clients
CREATE OR REPLACE FUNCTION guard_app_settings_cas()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(current_setting('role', true), 'none') NOT IN ('authenticated', 'anon')
     OR current_setting('app.trusted_settings_write', true) = '1' THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'app_settings updates must use update_app_settings_cas with expected version';
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_app_settings_cas ON app_settings;
CREATE TRIGGER trg_guard_app_settings_cas
  BEFORE UPDATE ON app_settings
  FOR EACH ROW
  EXECUTE FUNCTION guard_app_settings_cas();

-- ── 2. Compare-and-Set Settings Update RPCs ───────────────────

CREATE OR REPLACE FUNCTION update_app_settings_cas(
  p_expected_version BIGINT,
  p_payload          JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cnt            INT := 0;
  v_cur            RECORD;
  v_max_disc       NUMERIC(5,2);
  v_default_gst    NUMERIC(5,2);
  v_company_name   TEXT;
  v_seller_gstin   TEXT;
  v_seller_addr    TEXT;
  v_seller_phone   TEXT;
  v_seller_email   TEXT;
  v_inv_prefix     TEXT;
  v_inv_terms      TEXT;
  v_prev           JSONB;
  v_next           JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only active administrators can modify business settings';
  END IF;

  IF p_expected_version IS NULL THEN
    RAISE EXCEPTION 'Expected settings_version is required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cnt FROM app_settings;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%). Resolve duplicates before saving.', v_cnt;
  END IF;

  SELECT * INTO v_cur FROM app_settings LIMIT 1 FOR UPDATE;
  IF v_cur.settings_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale business settings conflict (expected version %, current version %). Reload and retry.',
      p_expected_version, v_cur.settings_version;
  END IF;

  v_company_name := TRIM(COALESCE(p_payload ->> 'company_name', v_cur.company_name));
  v_seller_gstin := TRIM(COALESCE(p_payload ->> 'seller_gstin', v_cur.seller_gstin));
  v_seller_addr  := TRIM(COALESCE(p_payload ->> 'seller_address', v_cur.seller_address));
  v_seller_phone := TRIM(COALESCE(p_payload ->> 'seller_phone', v_cur.seller_phone));
  v_seller_email := TRIM(COALESCE(p_payload ->> 'seller_email', v_cur.seller_email));
  v_inv_prefix   := TRIM(COALESCE(p_payload ->> 'invoice_prefix', v_cur.invoice_prefix));
  v_inv_terms    := TRIM(COALESCE(p_payload ->> 'invoice_terms', v_cur.invoice_terms));

  IF v_company_name = '' THEN
    RAISE EXCEPTION 'Company name cannot be empty';
  END IF;

  v_max_disc := COALESCE((p_payload ->> 'max_accountant_discount_pct')::NUMERIC, v_cur.max_accountant_discount_pct);
  v_default_gst := COALESCE((p_payload ->> 'default_gst_rate_pct')::NUMERIC, v_cur.default_gst_rate_pct);

  IF v_max_disc IS NULL OR v_max_disc < 0 OR v_max_disc > 100 THEN
    RAISE EXCEPTION 'max_accountant_discount_pct must be between 0 and 100';
  END IF;

  IF v_default_gst IS NULL OR v_default_gst < 0 OR v_default_gst > 28 THEN
    RAISE EXCEPTION 'default_gst_rate_pct must be between 0 and 28';
  END IF;

  v_prev := to_jsonb(v_cur);
  PERFORM set_config('app.trusted_settings_write', '1', TRUE);

  UPDATE app_settings
  SET
    company_name                = v_company_name,
    seller_gstin                = v_seller_gstin,
    seller_address              = v_seller_addr,
    seller_phone                = v_seller_phone,
    seller_email                = v_seller_email,
    invoice_prefix              = v_inv_prefix,
    invoice_terms               = v_inv_terms,
    default_gst_rate_pct        = v_default_gst,
    round_off_enabled           = COALESCE((p_payload ->> 'round_off_enabled')::BOOLEAN, v_cur.round_off_enabled),
    max_accountant_discount_pct = v_max_disc,
    allow_discount_stacking     = COALESCE((p_payload ->> 'allow_discount_stacking')::BOOLEAN, v_cur.allow_discount_stacking),
    enforce_credit_limit        = COALESCE((p_payload ->> 'enforce_credit_limit')::BOOLEAN, v_cur.enforce_credit_limit),
    customer_show_discounts     = COALESCE((p_payload ->> 'customer_show_discounts')::BOOLEAN, v_cur.customer_show_discounts),
    customer_self_order_enabled = COALESCE((p_payload ->> 'customer_self_order_enabled')::BOOLEAN, v_cur.customer_self_order_enabled),
    require_chit_before_invoice = COALESCE((p_payload ->> 'require_chit_before_invoice')::BOOLEAN, v_cur.require_chit_before_invoice),
    enforce_pkg_multiples       = COALESCE((p_payload ->> 'enforce_pkg_multiples')::BOOLEAN, v_cur.enforce_pkg_multiples),
    settings_version            = v_cur.settings_version + 1,
    updated_by                  = auth.uid(),
    updated_at                  = NOW()
  WHERE id = v_cur.id;

  SELECT to_jsonb(s) INTO v_next FROM app_settings s WHERE s.id = v_cur.id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (auth.uid(), 'UPDATE_APP_SETTINGS', 'app_settings', v_cur.id::TEXT, v_prev, v_next);

  RETURN v_next;
END;
$$;

CREATE OR REPLACE FUNCTION update_tally_config_cas(
  p_expected_version BIGINT,
  p_payload          JSONB,
  p_issuer_mode      TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cnt     INT := 0;
  v_cur     RECORD;
  v_mode    TEXT;
  v_company TEXT;
  v_host    TEXT;
  v_prev    JSONB;
  v_next    JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only active administrators can modify Tally configuration';
  END IF;

  IF p_expected_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous (count=%).', v_cnt;
  END IF;

  SELECT * INTO v_cur FROM tally_config LIMIT 1 FOR UPDATE;
  IF v_cur.config_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale Tally configuration conflict (expected version %, current version %). Reload and retry.',
      p_expected_version, v_cur.config_version;
  END IF;

  v_mode := UPPER(TRIM(COALESCE(p_issuer_mode, v_cur.issuer_mode)));
  IF v_mode NOT IN ('TALLY', 'STANDALONE', 'DISABLED', 'MAINTENANCE') THEN
    RAISE EXCEPTION 'Invalid issuer_mode: %', v_mode;
  END IF;

  v_host := TRIM(COALESCE(p_payload ->> 'host', v_cur.host));
  v_company := TRIM(COALESCE(p_payload ->> 'company_name', v_cur.company_name));
  IF v_mode = 'TALLY' AND v_company = '' THEN
    RAISE EXCEPTION 'Tally company name is required when TALLY mode is enabled';
  END IF;

  v_prev := to_jsonb(v_cur);
  PERFORM set_config('app.trusted_tally_config_write', '1', TRUE);

  UPDATE tally_config
  SET
    host                     = v_host,
    company_name             = v_company,
    sales_voucher_type       = TRIM(COALESCE(p_payload ->> 'sales_voucher_type', v_cur.sales_voucher_type)),
    sales_ledger_name        = TRIM(COALESCE(p_payload ->> 'sales_ledger_name', v_cur.sales_ledger_name)),
    cgst_ledger_name         = TRIM(COALESCE(p_payload ->> 'cgst_ledger_name', v_cur.cgst_ledger_name)),
    sgst_ledger_name         = TRIM(COALESCE(p_payload ->> 'sgst_ledger_name', v_cur.sgst_ledger_name)),
    igst_ledger_name         = TRIM(COALESCE(p_payload ->> 'igst_ledger_name', v_cur.igst_ledger_name)),
    round_off_ledger_name    = TRIM(COALESCE(p_payload ->> 'round_off_ledger_name', v_cur.round_off_ledger_name)),
    issuer_mode              = v_mode,
    is_enabled               = (v_mode = 'TALLY'),
    standalone_authorized_by = CASE WHEN v_mode = 'STANDALONE' THEN auth.uid() ELSE NULL END,
    standalone_authorized_at = CASE WHEN v_mode = 'STANDALONE' THEN NOW() ELSE NULL END
  WHERE id = v_cur.id;

  SELECT to_jsonb(t) INTO v_next FROM tally_config t WHERE t.id = v_cur.id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (auth.uid(), 'UPDATE_TALLY_CONFIG', 'tally_config', v_cur.id::TEXT, v_prev, v_next);

  RETURN v_next;
END;
$$;
