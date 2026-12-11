-- ============================================================
-- 010_app_settings.sql
-- Jay Polymers — Self-service Admin & Accountant configuration
-- ============================================================

CREATE TABLE IF NOT EXISTS app_settings (
  id                          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  -- Company / Seller Profile
  company_name                TEXT NOT NULL DEFAULT 'Jay Polymers',
  seller_gstin                TEXT NOT NULL DEFAULT '',
  seller_address              TEXT NOT NULL DEFAULT '',
  seller_phone                TEXT NOT NULL DEFAULT '',
  seller_email                TEXT NOT NULL DEFAULT '',
  invoice_prefix              TEXT NOT NULL DEFAULT 'JP',
  invoice_terms               TEXT NOT NULL DEFAULT 'Goods once sold will not be taken back.',

  -- Tax & Pricing Rules
  default_gst_rate_pct        NUMERIC(5,2) NOT NULL DEFAULT 18.00,
  round_off_enabled           BOOLEAN NOT NULL DEFAULT TRUE,
  max_accountant_discount_pct NUMERIC(5,2) NOT NULL DEFAULT 100.00,
  allow_discount_stacking     BOOLEAN NOT NULL DEFAULT FALSE,
  enforce_pkg_multiples       BOOLEAN NOT NULL DEFAULT FALSE,

  -- Workflow & Portal Toggles
  require_chit_before_invoice BOOLEAN NOT NULL DEFAULT TRUE,
  enforce_credit_limit        BOOLEAN NOT NULL DEFAULT FALSE,
  auto_approve_customers      BOOLEAN NOT NULL DEFAULT FALSE,
  customer_self_order_enabled BOOLEAN NOT NULL DEFAULT TRUE,
  customer_show_discounts     BOOLEAN NOT NULL DEFAULT TRUE,

  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_by                  UUID REFERENCES auth.users(id)
);

-- Seed default singleton row
INSERT INTO app_settings (company_name, invoice_prefix)
SELECT 'Jay Polymers', 'JP'
WHERE NOT EXISTS (SELECT 1 FROM app_settings);

ALTER TABLE app_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "app_settings_select_auth" ON app_settings;
CREATE POLICY "app_settings_select_auth" ON app_settings FOR SELECT
  USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "app_settings_update_admin_acct" ON app_settings;
CREATE POLICY "app_settings_update_admin_acct" ON app_settings FOR UPDATE
  USING (is_admin() OR is_accountant())
  WITH CHECK (is_admin() OR is_accountant());

-- Use configurable invoice_prefix in generate_invoice_number()
CREATE OR REPLACE FUNCTION generate_invoice_number()
RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
  v_prefix TEXT;
BEGIN
  SELECT COALESCE(NULLIF(TRIM(invoice_prefix), ''), 'JP')
    INTO v_prefix
    FROM app_settings
    LIMIT 1;
  v_prefix := COALESCE(v_prefix, 'JP');
  RETURN v_prefix || '-' || TO_CHAR(NOW(), 'YYYY') || '-' || LPAD(NEXTVAL('invoice_number_seq')::TEXT, 5, '0');
END;
$$;
