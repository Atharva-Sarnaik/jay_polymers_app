-- ============================================================
-- 001_initial_schema.sql
-- Jay Polymers Order Management App — Core Schema
-- ============================================================

-- ── Enums ────────────────────────────────────────────────────

CREATE TYPE app_role AS ENUM ('admin', 'employee', 'accountant');

CREATE TYPE order_status AS ENUM (
  'DRAFT',
  'SUBMITTED',
  'CHIT_GENERATED',
  'DISCOUNTED',
  'INVOICED',
  'SENT_TO_CUSTOMER'
);

-- ── Extensions ───────────────────────────────────────────────

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ── Profiles (mirrors auth.users, holds role) ────────────────

CREATE TABLE profiles (
  id          UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name   TEXT NOT NULL DEFAULT '',
  role        app_role NOT NULL DEFAULT 'employee',
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ── Catalog hierarchy ────────────────────────────────────────

CREATE TABLE brands (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name        TEXT NOT NULL,
  logo_url    TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE series (
  id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  brand_id        UUID NOT NULL REFERENCES brands(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  hero_image_url  TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE variants (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  series_id   UUID NOT NULL REFERENCES series(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  mrp         NUMERIC(12,2) NOT NULL CHECK (mrp >= 0),
  std_pkg_qty INT NOT NULL DEFAULT 1 CHECK (std_pkg_qty > 0),  -- reference only
  box_pkg_qty INT NOT NULL DEFAULT 1 CHECK (box_pkg_qty > 0),  -- reference only
  hsn_code    TEXT,                                             -- for GST invoice
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Flexible per-brand / per-series spec attributes (e.g. disc size, thread type)
CREATE TABLE variant_spec_attributes (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  variant_id  UUID NOT NULL REFERENCES variants(id) ON DELETE CASCADE,
  key         TEXT NOT NULL,
  value       TEXT NOT NULL,
  sort_order  INT NOT NULL DEFAULT 0
);

-- ── Discount rate history ─────────────────────────────────────
-- One row inserted each time admin changes the standard discount for a variant.
-- The rate active at time of order submission is snapshotted on order_line_items.

CREATE TABLE discount_rate_history (
  id             UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  variant_id     UUID NOT NULL REFERENCES variants(id) ON DELETE CASCADE,
  rate_pct       NUMERIC(5,2) NOT NULL CHECK (rate_pct >= 0 AND rate_pct <= 100),
  effective_from TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  set_by         UUID REFERENCES auth.users(id),
  created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Index to quickly find the current rate for a variant
CREATE INDEX idx_discount_rate_variant_time
  ON discount_rate_history (variant_id, effective_from DESC);

-- ── Customers ─────────────────────────────────────────────────

CREATE TABLE customers (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name        TEXT NOT NULL,
  phone       TEXT,
  email       TEXT,
  address     TEXT,
  gstin       TEXT,                    -- for B2B GST invoices
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ── Employee ↔ Customer assignments ──────────────────────────

CREATE TABLE employee_customer_assignments (
  employee_id   UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  customer_id   UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  assigned_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  assigned_by   UUID REFERENCES auth.users(id),
  PRIMARY KEY (employee_id, customer_id)
);

-- ── Orders ────────────────────────────────────────────────────

CREATE TABLE orders (
  id                  UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  customer_id         UUID NOT NULL REFERENCES customers(id),
  employee_id         UUID NOT NULL REFERENCES profiles(id),
  status              order_status NOT NULL DEFAULT 'DRAFT',

  -- Flat order-level additional discount (applied by accountant, optional)
  -- Works in addition to any per-line-item discount below.
  order_discount_pct  NUMERIC(5,2) CHECK (order_discount_pct >= 0 AND order_discount_pct <= 100),

  notes               TEXT,
  local_draft_id      TEXT,            -- UUID generated offline by the app for sync dedup

  chit_pdf_url        TEXT,            -- Supabase Storage signed URL after chit generated
  invoice_pdf_url     TEXT,            -- Supabase Storage signed URL after invoice generated
  invoice_number      TEXT,            -- Human-readable invoice number

  submitted_at        TIMESTAMPTZ,
  chit_generated_at   TIMESTAMPTZ,
  discounted_at       TIMESTAMPTZ,
  invoiced_at         TIMESTAMPTZ,
  sent_at             TIMESTAMPTZ,

  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_orders_employee  ON orders (employee_id);
CREATE INDEX idx_orders_customer  ON orders (customer_id);
CREATE INDEX idx_orders_status    ON orders (status);

-- ── Order line items ──────────────────────────────────────────

CREATE TABLE order_line_items (
  id                          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  order_id                    UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  variant_id                  UUID NOT NULL REFERENCES variants(id),

  qty                         INT NOT NULL CHECK (qty > 0),

  -- Snapshots taken at time of order submission — never recomputed from catalog
  mrp_snapshot                NUMERIC(12,2) NOT NULL,
  std_discount_rate_snapshot  NUMERIC(5,2)  NOT NULL DEFAULT 0,

  -- Per-line additional discount set by accountant (optional, complements order_discount_pct)
  additional_discount_rate    NUMERIC(5,2)  DEFAULT 0
                              CHECK (additional_discount_rate >= 0 AND additional_discount_rate <= 100),

  -- Cached computed values (filled by Edge Function at invoice generation)
  effective_unit_price        NUMERIC(12,2),
  line_total                  NUMERIC(12,4),

  created_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_order_line_items_order ON order_line_items (order_id);

-- ── Auto-update updated_at on orders ─────────────────────────

CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;

CREATE TRIGGER orders_updated_at
  BEFORE UPDATE ON orders
  FOR EACH ROW EXECUTE FUNCTION update_updated_at();

-- ── Invoice number sequence ───────────────────────────────────
-- Format: JP-YYYY-NNNNN  (e.g. JP-2025-00001)

CREATE SEQUENCE invoice_number_seq START 1;

CREATE OR REPLACE FUNCTION generate_invoice_number()
RETURNS TEXT LANGUAGE plpgsql AS $$
BEGIN
  RETURN 'JP-' || TO_CHAR(NOW(), 'YYYY') || '-' || LPAD(NEXTVAL('invoice_number_seq')::TEXT, 5, '0');
END;
$$;
