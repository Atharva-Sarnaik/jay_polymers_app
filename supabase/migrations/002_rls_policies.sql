-- ============================================================
-- 002_rls_policies.sql
-- Jay Polymers — Row Level Security policies
-- ============================================================
-- Role is read from the JWT custom claim 'app_role'
-- which is set by the handle_new_user trigger (see 003).
-- Helper: auth.jwt() ->> 'app_role'
-- ============================================================

ALTER TABLE profiles                      ENABLE ROW LEVEL SECURITY;
ALTER TABLE brands                        ENABLE ROW LEVEL SECURITY;
ALTER TABLE series                        ENABLE ROW LEVEL SECURITY;
ALTER TABLE variants                      ENABLE ROW LEVEL SECURITY;
ALTER TABLE variant_spec_attributes       ENABLE ROW LEVEL SECURITY;
ALTER TABLE discount_rate_history         ENABLE ROW LEVEL SECURITY;
ALTER TABLE customers                     ENABLE ROW LEVEL SECURITY;
ALTER TABLE employee_customer_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE orders                        ENABLE ROW LEVEL SECURITY;
ALTER TABLE order_line_items              ENABLE ROW LEVEL SECURITY;

-- ── Helper function ───────────────────────────────────────────

CREATE OR REPLACE FUNCTION get_my_role()
RETURNS TEXT LANGUAGE sql STABLE AS $$
  SELECT COALESCE(auth.jwt() ->> 'app_role', '')
$$;

CREATE OR REPLACE FUNCTION is_admin()
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
  SELECT get_my_role() = 'admin'
$$;

CREATE OR REPLACE FUNCTION is_employee()
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
  SELECT get_my_role() = 'employee'
$$;

CREATE OR REPLACE FUNCTION is_accountant()
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
  SELECT get_my_role() = 'accountant'
$$;

-- ── profiles ─────────────────────────────────────────────────

-- Users can read their own profile; admins read all
CREATE POLICY "profiles_select" ON profiles FOR SELECT
  USING (id = auth.uid() OR is_admin());

-- Only admin can update any profile (e.g. role changes)
CREATE POLICY "profiles_update" ON profiles FOR UPDATE
  USING (is_admin());

-- Insert handled by trigger (see 003)

-- ── brands ───────────────────────────────────────────────────

CREATE POLICY "brands_select_all" ON brands FOR SELECT
  USING (auth.role() = 'authenticated');

CREATE POLICY "brands_insert_admin" ON brands FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "brands_update_admin" ON brands FOR UPDATE
  USING (is_admin());

CREATE POLICY "brands_delete_admin" ON brands FOR DELETE
  USING (is_admin());

-- ── series ───────────────────────────────────────────────────

CREATE POLICY "series_select_all" ON series FOR SELECT
  USING (auth.role() = 'authenticated');

CREATE POLICY "series_insert_admin" ON series FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "series_update_admin" ON series FOR UPDATE
  USING (is_admin());

CREATE POLICY "series_delete_admin" ON series FOR DELETE
  USING (is_admin());

-- ── variants ─────────────────────────────────────────────────

CREATE POLICY "variants_select_all" ON variants FOR SELECT
  USING (auth.role() = 'authenticated');

CREATE POLICY "variants_insert_admin" ON variants FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "variants_update_admin" ON variants FOR UPDATE
  USING (is_admin());

CREATE POLICY "variants_delete_admin" ON variants FOR DELETE
  USING (is_admin());

-- ── variant_spec_attributes ──────────────────────────────────

CREATE POLICY "spec_select_all" ON variant_spec_attributes FOR SELECT
  USING (auth.role() = 'authenticated');

CREATE POLICY "spec_insert_admin" ON variant_spec_attributes FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "spec_update_admin" ON variant_spec_attributes FOR UPDATE
  USING (is_admin());

CREATE POLICY "spec_delete_admin" ON variant_spec_attributes FOR DELETE
  USING (is_admin());

-- ── discount_rate_history ────────────────────────────────────

-- All authenticated users can read (employees need it for display)
CREATE POLICY "discount_rate_select_all" ON discount_rate_history FOR SELECT
  USING (auth.role() = 'authenticated');

-- Only admin inserts new rate records
CREATE POLICY "discount_rate_insert_admin" ON discount_rate_history FOR INSERT
  WITH CHECK (is_admin());

-- No updates/deletes — append-only audit log

-- ── customers ────────────────────────────────────────────────

-- Admin: full access
-- Employee: only their assigned customers
-- Accountant: read all

CREATE POLICY "customers_select_all" ON customers FOR SELECT
  USING (
    is_admin() OR is_accountant()
    OR id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM employee_customer_assignments
      WHERE employee_id = auth.uid() AND customer_id = customers.id
    )
  );

CREATE POLICY "customers_insert_admin" ON customers FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "customers_update_admin" ON customers FOR UPDATE
  USING (is_admin());

CREATE POLICY "customers_delete_admin" ON customers FOR DELETE
  USING (is_admin());

-- ── employee_customer_assignments ────────────────────────────

CREATE POLICY "assignments_select" ON employee_customer_assignments FOR SELECT
  USING (
    is_admin() OR is_accountant()
    OR employee_id = auth.uid()
  );

CREATE POLICY "assignments_insert_admin" ON employee_customer_assignments FOR INSERT
  WITH CHECK (is_admin());

CREATE POLICY "assignments_delete_admin" ON employee_customer_assignments FOR DELETE
  USING (is_admin());

-- ── orders ───────────────────────────────────────────────────

-- Admin: all
-- Employee: own orders only
-- Accountant: all orders (for queue)

CREATE POLICY "orders_select" ON orders FOR SELECT
  USING (
    is_admin() OR is_accountant()
    OR employee_id = auth.uid()
    OR customer_id = auth.uid()
  );

-- Employees and admins can create orders
CREATE POLICY "orders_insert" ON orders FOR INSERT
  WITH CHECK (is_admin() OR is_employee());

-- Employee can update their own DRAFT orders; accountant updates status/discount/pdf fields
CREATE POLICY "orders_update" ON orders FOR UPDATE
  USING (
    is_admin()
    OR is_accountant()
    OR (is_employee() AND employee_id = auth.uid() AND status = 'DRAFT')
  );

CREATE POLICY "orders_delete_admin" ON orders FOR DELETE
  USING (is_admin());

-- ── order_line_items ─────────────────────────────────────────

CREATE POLICY "line_items_select" ON order_line_items FOR SELECT
  USING (
    is_admin() OR is_accountant()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND orders.employee_id = auth.uid()
    )
  );

CREATE POLICY "line_items_insert" ON order_line_items FOR INSERT
  WITH CHECK (
    is_admin()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND orders.employee_id = auth.uid()
        AND orders.status IN ('DRAFT', 'SUBMITTED')
    )
  );

CREATE POLICY "line_items_update" ON order_line_items FOR UPDATE
  USING (
    is_admin() OR is_accountant()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND orders.employee_id = auth.uid()
        AND orders.status = 'DRAFT'
    )
  );

CREATE POLICY "line_items_delete" ON order_line_items FOR DELETE
  USING (
    is_admin()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND orders.employee_id = auth.uid()
        AND orders.status = 'DRAFT'
    )
  );
