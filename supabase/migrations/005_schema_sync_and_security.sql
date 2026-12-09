-- ============================================================
-- 005_schema_sync_and_security.sql
-- Jay Polymers — Schema sync, RLS hardening & performance views
-- Safe to run on both fresh databases and existing live DBs.
-- ============================================================

-- ── 1. Schema Sync (columns & constraints used by Flutter app) ──

ALTER TABLE profiles
  ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT FALSE;

-- Ensure any existing admin accounts are active
UPDATE profiles SET is_active = TRUE WHERE role = 'admin' AND is_active = FALSE;

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS created_by_employee_id UUID REFERENCES profiles(id);

-- Customer-placed orders have employee_id = NULL
ALTER TABLE orders
  ALTER COLUMN employee_id DROP NOT NULL;

-- ── 2. Customer Role Helper & Orders / Line Items RLS ────────

CREATE OR REPLACE FUNCTION is_customer()
RETURNS BOOLEAN LANGUAGE sql STABLE AS $$
  SELECT get_my_role() = 'customer'
$$;

DROP POLICY IF EXISTS "orders_insert" ON orders;
CREATE POLICY "orders_insert" ON orders FOR INSERT
  WITH CHECK (
    is_admin()
    OR is_employee()
    OR (is_customer() AND customer_id = auth.uid())
  );

DROP POLICY IF EXISTS "orders_update" ON orders;
CREATE POLICY "orders_update" ON orders FOR UPDATE
  USING (
    is_admin()
    OR is_accountant()
    OR (is_employee() AND employee_id = auth.uid() AND status = 'DRAFT')
    OR (is_customer() AND customer_id = auth.uid() AND status = 'DRAFT')
  );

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

-- ── 3. Auth Trigger & JWT Hook Hardening ─────────────────────

CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_raw_role TEXT;
  v_app_role TEXT;
  v_name     TEXT;
  v_phone    TEXT;
BEGIN
  v_raw_role := COALESCE(NEW.raw_user_meta_data ->> 'app_role', NEW.raw_user_meta_data ->> 'role', 'customer');
  v_name     := COALESCE(NEW.raw_user_meta_data ->> 'full_name', NEW.email, '');
  v_phone    := NEW.raw_user_meta_data ->> 'phone';

  -- Prevent privilege escalation: never allow 'admin' via public signup metadata
  IF v_raw_role IN ('customer', 'employee', 'accountant') THEN
    v_app_role := v_raw_role;
  ELSE
    v_app_role := 'customer';
  END IF;

  IF v_app_role = 'customer' THEN
    INSERT INTO customers (id, name, email, phone, is_active)
    VALUES (NEW.id, v_name, NEW.email, v_phone, FALSE)
    ON CONFLICT (id) DO UPDATE
      SET name = EXCLUDED.name,
          email = EXCLUDED.email,
          phone = EXCLUDED.phone;
  ELSE
    INSERT INTO profiles (id, full_name, role, is_active)
    VALUES (NEW.id, v_name, v_app_role::app_role, FALSE)
    ON CONFLICT (id) DO UPDATE
      SET full_name = EXCLUDED.full_name,
          role = EXCLUDED.role;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION custom_access_token_hook(event JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  claims    JSONB;
  v_role    TEXT;
BEGIN
  -- 1. Check if user is an employee/admin/accountant in profiles table
  SELECT role::TEXT INTO v_role
  FROM profiles
  WHERE id = (event -> 'claims' ->> 'sub')::UUID;

  -- 2. If not found in profiles, check if they are a customer
  IF v_role IS NULL THEN
    SELECT 'customer' INTO v_role
    FROM customers
    WHERE id = (event -> 'claims' ->> 'sub')::UUID;
  END IF;

  claims := event -> 'claims';

  -- 3. Inject the app_role into the token claims
  IF v_role IS NOT NULL THEN
    claims := jsonb_set(claims, '{app_role}', to_jsonb(v_role));
  END IF;

  RETURN jsonb_set(event, '{claims}', claims);
END;
$$;

GRANT EXECUTE ON FUNCTION custom_access_token_hook TO supabase_auth_admin;

-- ── 4. Storage Bucket Policy Hardening ───────────────────────

DROP POLICY IF EXISTS "chits_edge_insert" ON storage.objects;
CREATE POLICY "chits_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'chits' AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "invoices_edge_insert" ON storage.objects;
CREATE POLICY "invoices_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'invoices' AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "invoices_auth_read" ON storage.objects;
CREATE POLICY "invoices_auth_read" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'invoices'
    AND (is_admin() OR is_accountant() OR is_employee() OR is_customer())
  );

-- ── 5. Performance View for Current Variant Discounts ────────

CREATE OR REPLACE VIEW variants_with_current_discount AS
SELECT
  v.id,
  v.series_id,
  v.name,
  v.mrp,
  v.std_pkg_qty,
  v.box_pkg_qty,
  v.hsn_code,
  v.is_active,
  v.created_at,
  COALESCE(d.rate_pct, 0)::NUMERIC(5,2) AS current_discount_rate
FROM variants v
LEFT JOIN LATERAL (
  SELECT rate_pct
  FROM discount_rate_history
  WHERE variant_id = v.id
  ORDER BY effective_from DESC
  LIMIT 1
) d ON TRUE;
