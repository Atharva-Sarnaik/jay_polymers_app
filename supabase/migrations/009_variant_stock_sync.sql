-- ============================================================
-- 009_variant_stock_sync.sql
-- Jay Polymers — Sync closing stock quantities from Tally
-- ============================================================

ALTER TABLE variants
  ADD COLUMN IF NOT EXISTS stock_qty NUMERIC(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS stock_synced_at TIMESTAMPTZ;
