-- Helper function for customer role
CREATE OR REPLACE FUNCTION is_customer()
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
  SELECT get_my_role() = 'customer'
$$;

-- DROP NOT NULL CONSTRAINT ON employee_id
ALTER TABLE orders ALTER COLUMN employee_id DROP NOT NULL;

-- ORDERS POLICIES
DROP POLICY IF EXISTS "orders_insert" ON orders;
CREATE POLICY "orders_insert" ON orders FOR INSERT
  WITH CHECK (is_admin() OR is_employee() OR is_customer());

DROP POLICY IF EXISTS "orders_update" ON orders;
CREATE POLICY "orders_update" ON orders FOR UPDATE
  USING (
    is_admin()
    OR is_accountant()
    OR (is_employee() AND employee_id = auth.uid() AND status = 'DRAFT')
    OR (is_customer() AND customer_id = auth.uid() AND status = 'DRAFT')
  );

-- LINE ITEMS POLICIES
DROP POLICY IF EXISTS "line_items_select" ON order_line_items;
CREATE POLICY "line_items_select" ON order_line_items FOR SELECT
  USING (
    is_admin() OR is_accountant()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
    )
  );

DROP POLICY IF EXISTS "line_items_insert" ON order_line_items;
CREATE POLICY "line_items_insert" ON order_line_items FOR INSERT
  WITH CHECK (
    is_admin()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
        AND orders.status IN ('DRAFT', 'SUBMITTED')
    )
  );

DROP POLICY IF EXISTS "line_items_update" ON order_line_items;
CREATE POLICY "line_items_update" ON order_line_items FOR UPDATE
  USING (
    is_admin() OR is_accountant()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
        AND orders.status = 'DRAFT'
    )
  );

DROP POLICY IF EXISTS "line_items_delete" ON order_line_items;
CREATE POLICY "line_items_delete" ON order_line_items FOR DELETE
  USING (
    is_admin()
    OR EXISTS (
      SELECT 1 FROM orders
      WHERE orders.id = order_line_items.order_id
        AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
        AND orders.status = 'DRAFT'
    )
  );
