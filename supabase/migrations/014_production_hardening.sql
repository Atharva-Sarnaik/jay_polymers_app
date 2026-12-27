-- ============================================================
-- 014_production_hardening.sql
-- Jay Polymers — Security, Atomic Orders, Indexes & SQL KPIs
-- ============================================================

-- ── 1. High-throughput Indexes & Offline Sync Deduplication ───

-- Deduplicate duplicate orders caused by concurrent offline retries
CREATE UNIQUE INDEX IF NOT EXISTS idx_orders_local_draft_id_unique
  ON orders (local_draft_id)
  WHERE local_draft_id IS NOT NULL;

-- Fast paginated queue & history sorting
CREATE INDEX IF NOT EXISTS idx_orders_created_at_desc
  ON orders (created_at DESC);

CREATE INDEX IF NOT EXISTS idx_orders_status_created_at
  ON orders (status, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_orders_customer_payment
  ON orders (customer_id, payment_status);

CREATE INDEX IF NOT EXISTS idx_variants_series_active
  ON variants (series_id, is_active);

CREATE INDEX IF NOT EXISTS idx_customers_active
  ON customers (is_active);

CREATE INDEX IF NOT EXISTS idx_profiles_active
  ON profiles (is_active);

-- ── 2. Active Account Verification Helper ─────────────────────

CREATE OR REPLACE FUNCTION is_active_user()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN auth.uid() IS NULL THEN FALSE
    WHEN get_my_role() = 'customer' THEN EXISTS (
      SELECT 1 FROM customers WHERE id = auth.uid() AND is_active = TRUE
    )
    ELSE EXISTS (
      SELECT 1 FROM profiles WHERE id = auth.uid() AND is_active = TRUE
    )
  END
$$;

-- ── 3. Hardened RLS Policies (Enforce is_active + Storage Scope)

-- Customers: let pending customers read their own row for approval banner,
-- active staff/reps create & view active customers.
DROP POLICY IF EXISTS "customers_select_all" ON customers;
CREATE POLICY "customers_select_all" ON customers FOR SELECT
  USING (
    id = auth.uid()
    OR (is_active_user() AND (is_admin() OR is_accountant() OR is_employee()))
  );

DROP POLICY IF EXISTS "customers_insert_admin" ON customers;
DROP POLICY IF EXISTS "customers_insert_staff" ON customers;
CREATE POLICY "customers_insert_staff" ON customers FOR INSERT
  WITH CHECK (
    is_active_user() AND (
      is_admin()
      OR (is_employee() AND (created_by_employee_id IS NULL OR created_by_employee_id = auth.uid()))
    )
  );

-- Orders: enforce active account across all access
DROP POLICY IF EXISTS "orders_select" ON orders;
CREATE POLICY "orders_select" ON orders FOR SELECT
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant()
      OR employee_id = auth.uid()
      OR customer_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "orders_insert" ON orders;
CREATE POLICY "orders_insert" ON orders FOR INSERT
  WITH CHECK (
    is_active_user() AND (
      is_admin()
      OR is_employee()
      OR (is_customer() AND customer_id = auth.uid())
    )
  );

DROP POLICY IF EXISTS "orders_update" ON orders;
CREATE POLICY "orders_update" ON orders FOR UPDATE
  USING (
    is_active_user() AND (
      is_admin()
      OR is_accountant()
      OR (is_employee() AND employee_id = auth.uid() AND status = 'DRAFT')
      OR (is_customer() AND customer_id = auth.uid() AND status = 'DRAFT')
    )
  );

DROP POLICY IF EXISTS "line_items_select" ON order_line_items;
CREATE POLICY "line_items_select" ON order_line_items FOR SELECT
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant()
      OR EXISTS (
        SELECT 1 FROM orders
        WHERE orders.id = order_line_items.order_id
          AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
      )
    )
  );

DROP POLICY IF EXISTS "line_items_insert" ON order_line_items;
CREATE POLICY "line_items_insert" ON order_line_items FOR INSERT
  WITH CHECK (
    is_active_user() AND (
      is_admin()
      OR EXISTS (
        SELECT 1 FROM orders
        WHERE orders.id = order_line_items.order_id
          AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
          AND orders.status IN ('DRAFT', 'SUBMITTED')
      )
    )
  );

-- Storage: scope invoice PDF downloads strictly to the owning rep/customer or admin/accountant
DROP POLICY IF EXISTS "chits_auth_read" ON storage.objects;
CREATE POLICY "chits_auth_read" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'chits'
    AND is_active_user()
    AND (is_admin() OR is_accountant())
  );

DROP POLICY IF EXISTS "invoices_auth_read" ON storage.objects;
CREATE POLICY "invoices_auth_read" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'invoices'
    AND is_active_user()
    AND (
      is_admin()
      OR is_accountant()
      OR EXISTS (
        SELECT 1 FROM orders o
        WHERE o.invoice_pdf_url = storage.objects.name
          AND (o.employee_id = auth.uid() OR o.customer_id = auth.uid())
      )
    )
  );

-- ── 4. Atomic Server-Side Order Submission RPC ────────────────
-- Computes authoritative MRP, standard discounts, GST, package rules,
-- and credit limit checks inside one transaction (prevents price spoofing,
-- race conditions on credit limits, and partial 0-item ghost orders).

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
  v_self_order_ok     BOOLEAN := TRUE;
  v_enforce_credit    BOOLEAN := FALSE;
  v_enforce_pkg       BOOLEAN := FALSE;
  v_default_gst       NUMERIC(5,2) := 18.00;
  v_customer          RECORD;
  v_existing_id       UUID;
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
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one item';
  END IF;

  SELECT
    COALESCE(customer_self_order_enabled, TRUE),
    COALESCE(enforce_credit_limit, FALSE),
    COALESCE(enforce_pkg_multiples, FALSE),
    COALESCE(default_gst_rate_pct, 18.00)
  INTO v_self_order_ok, v_enforce_credit, v_enforce_pkg, v_default_gst
  FROM app_settings
  LIMIT 1;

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

  -- Lock customer row to serialize concurrent credit limit checks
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

  -- Idempotent deduplication by local_draft_id
  IF p_local_draft_id IS NOT NULL AND TRIM(p_local_draft_id) <> '' THEN
    SELECT id INTO v_existing_id
    FROM orders
    WHERE local_draft_id = p_local_draft_id
    LIMIT 1;

    IF v_existing_id IS NOT NULL THEN
      RETURN jsonb_build_object('order_id', v_existing_id, 'deduplicated', TRUE);
    END IF;
  END IF;

  -- Create parent order inside this transaction
  BEGIN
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
      NULLIF(TRIM(COALESCE(p_local_draft_id, '')), ''),
      NOW()
    )
    RETURNING id INTO v_order_id;
  EXCEPTION WHEN unique_violation THEN
    SELECT id INTO v_existing_id
    FROM orders
    WHERE local_draft_id = p_local_draft_id
    LIMIT 1;
    IF v_existing_id IS NOT NULL THEN
      RETURN jsonb_build_object('order_id', v_existing_id, 'deduplicated', TRUE);
    END IF;
    RAISE;
  END;

  -- Insert each line item using authoritative server pricing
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

  -- Enforce credit limit atomically if enabled
  IF v_enforce_credit AND COALESCE(v_customer.credit_limit, 0) > 0 THEN
    SELECT COALESCE(SUM(GREATEST(order_tot - o.paid_amount, 0)), 0)
    INTO v_outstanding
    FROM orders o
    CROSS JOIN LATERAL (
      SELECT COALESCE(SUM(
        (li.mrp_snapshot * (1 - li.std_discount_rate_snapshot / 100.0)
          * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0) * li.qty)
        * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
        * (1 + COALESCE(v.gst_rate_pct, v_default_gst) / 100.0)
      ), 0) AS order_tot
      FROM order_line_items li
      JOIN variants v ON v.id = li.variant_id
      WHERE li.order_id = o.id
    ) calc
    WHERE o.customer_id = p_customer_id
      AND o.id <> v_order_id
      AND o.status <> 'DRAFT'
      AND o.payment_status <> 'PAID';

    IF (v_outstanding + v_cart_total) > v_customer.credit_limit THEN
      RAISE EXCEPTION 'Credit limit exceeded for %. Limit: Rs. %, Outstanding: Rs. %, This Order: Rs. %',
        v_customer.name,
        ROUND(v_customer.credit_limit, 0),
        ROUND(v_outstanding, 0),
        ROUND(v_cart_total, 0);
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'deduplicated', FALSE,
    'estimated_total', ROUND(v_cart_total, 2)
  );
END;
$$;

-- ── 5. Server-Side Dashboard Summary RPC ──────────────────────
-- Eliminates full-table downloads to Flutter under thousands of orders.

CREATE OR REPLACE FUNCTION get_dashboard_summary()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_submitted_count     INT := 0;
  v_chit_count          INT := 0;
  v_discounted_count    INT := 0;
  v_invoiced_orders     INT := 0;
  v_unpaid_invoices     INT := 0;
  v_total_revenue       NUMERIC(16,2) := 0;
  v_active_customers    INT := 0;
  v_pending_approvals   INT := 0;
  v_recent_orders       JSONB := '[]'::JSONB;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: admin or accountant access required';
  END IF;

  WITH order_totals AS (
    SELECT
      o.id,
      o.status::TEXT AS status,
      o.payment_status,
      o.created_at,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(SUM(
        li.mrp_snapshot
        * (1 - li.std_discount_rate_snapshot / 100.0)
        * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0)
        * li.qty
        * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
        * (1 + COALESCE(v.gst_rate_pct, 18.0) / 100.0)
      ), 0)::NUMERIC(14,2) AS approx_total
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    LEFT JOIN variants v ON v.id = li.variant_id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, o.status, o.payment_status, o.created_at, c.name
  )
  SELECT
    COUNT(*) FILTER (WHERE status = 'SUBMITTED')::INT,
    COUNT(*) FILTER (WHERE status = 'CHIT_GENERATED')::INT,
    COUNT(*) FILTER (WHERE status = 'DISCOUNTED')::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER'))::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER') AND payment_status <> 'PAID')::INT,
    COALESCE(SUM(approx_total) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER')), 0)::NUMERIC(16,2)
  INTO
    v_submitted_count,
    v_chit_count,
    v_discounted_count,
    v_invoiced_orders,
    v_unpaid_invoices,
    v_total_revenue
  FROM order_totals;

  SELECT
    COUNT(*) FILTER (WHERE is_active = TRUE)::INT,
    COUNT(*) FILTER (WHERE is_active = FALSE)::INT
  INTO v_active_customers, v_pending_approvals
  FROM customers;

  v_pending_approvals := v_pending_approvals + (
    SELECT COUNT(*)::INT FROM profiles WHERE is_active = FALSE
  );

  SELECT COALESCE(jsonb_agg(row_to_json(r)), '[]'::JSONB)
  INTO v_recent_orders
  FROM (
    SELECT
      o.id,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      o.status::TEXT AS status,
      o.payment_status,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(SUM(
        li.mrp_snapshot
        * (1 - li.std_discount_rate_snapshot / 100.0)
        * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0)
        * li.qty
        * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
        * (1 + COALESCE(v.gst_rate_pct, 18.0) / 100.0)
      ), 0)::NUMERIC(14,2) AS amount,
      o.created_at
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    LEFT JOIN variants v ON v.id = li.variant_id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, c.name, o.status, o.payment_status, o.created_at
    ORDER BY o.created_at DESC
    LIMIT 6
  ) r;

  RETURN jsonb_build_object(
    'pending_orders', v_submitted_count + v_chit_count + v_discounted_count,
    'submitted_count', v_submitted_count,
    'chit_count', v_chit_count,
    'discounted_count', v_discounted_count,
    'invoiced_orders', v_invoiced_orders,
    'unpaid_invoices', v_unpaid_invoices,
    'total_invoiced_revenue', v_total_revenue,
    'active_customers', v_active_customers,
    'pending_approvals', v_pending_approvals,
    'recent_orders', v_recent_orders
  );
END;
$$;
