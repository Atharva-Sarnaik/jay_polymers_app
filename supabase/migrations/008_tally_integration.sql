-- ============================================================
-- 008_tally_integration.sql
-- Jay Polymers — TallyPrime / Tally.ERP 9 integration schema
-- ============================================================

-- ── 1. Customer ↔ Tally Sundry Debtor Ledger mapping ─────────

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS tally_ledger_name TEXT,
  ADD COLUMN IF NOT EXISTS tally_guid TEXT,
  ADD COLUMN IF NOT EXISTS tally_synced_at TIMESTAMPTZ;

-- ── 2. Variant ↔ Tally Stock Item mapping ────────────────────

ALTER TABLE variants
  ADD COLUMN IF NOT EXISTS tally_stock_item_name TEXT,
  ADD COLUMN IF NOT EXISTS tally_unit TEXT NOT NULL DEFAULT 'Nos',
  ADD COLUMN IF NOT EXISTS gst_rate_pct NUMERIC(5,2) NOT NULL DEFAULT 18.00,
  ADD COLUMN IF NOT EXISTS tally_guid TEXT;

-- ── 3. Order ↔ Tally Sales Voucher tracking ──────────────────

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS tally_voucher_number TEXT,
  ADD COLUMN IF NOT EXISTS tally_voucher_guid TEXT,
  ADD COLUMN IF NOT EXISTS tally_master_id TEXT,
  ADD COLUMN IF NOT EXISTS tally_sync_status TEXT NOT NULL DEFAULT 'NOT_POSTED'
    CHECK (tally_sync_status IN ('NOT_POSTED', 'POSTED', 'FAILED')),
  ADD COLUMN IF NOT EXISTS tally_sync_error TEXT,
  ADD COLUMN IF NOT EXISTS tally_synced_at TIMESTAMPTZ;

-- ── 4. Tally Configuration (Singleton) ───────────────────────

CREATE TABLE IF NOT EXISTS tally_config (
  id                    UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  host                  TEXT NOT NULL DEFAULT 'http://localhost:9000',
  company_name          TEXT NOT NULL DEFAULT 'Jay Polymers',
  sales_voucher_type    TEXT NOT NULL DEFAULT 'Sales',
  sales_ledger_name     TEXT NOT NULL DEFAULT 'Sales GST',
  cgst_ledger_name      TEXT NOT NULL DEFAULT 'CGST',
  sgst_ledger_name      TEXT NOT NULL DEFAULT 'SGST',
  igst_ledger_name      TEXT NOT NULL DEFAULT 'IGST',
  round_off_ledger_name TEXT NOT NULL DEFAULT 'Round Off',
  is_enabled            BOOLEAN NOT NULL DEFAULT TRUE,
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Seed default row if empty
INSERT INTO tally_config (host, company_name)
SELECT 'http://localhost:9000', 'Jay Polymers'
WHERE NOT EXISTS (SELECT 1 FROM tally_config);

ALTER TABLE tally_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "tally_config_select_auth" ON tally_config;
CREATE POLICY "tally_config_select_auth" ON tally_config FOR SELECT
  USING (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "tally_config_manage_admin_acct" ON tally_config;
CREATE POLICY "tally_config_manage_admin_acct" ON tally_config FOR ALL
  USING (is_admin() OR is_accountant())
  WITH CHECK (is_admin() OR is_accountant());
