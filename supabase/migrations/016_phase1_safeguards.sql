-- ============================================================
-- 016_phase1_safeguards.sql
-- Phase 1 Immediate Safeguards:
--   B02: Authoritative active membership & role enforcement
--   A05: Restrict tally_config, discount_rate_history & customer projections
--   B03: Private invoice storage isolation & legacy path resolution
--   F03/B06: Server-side discount/workflow validation & UNCERTAIN Tally state
-- ============================================================

-- ── 1. B02: Live Membership & Role Resolution (No Stale JWT Trust) ──

CREATE OR REPLACE FUNCTION get_my_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN auth.uid() IS NULL THEN ''
    WHEN EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND is_active = TRUE) THEN
      (SELECT role::TEXT FROM profiles WHERE id = auth.uid() AND is_active = TRUE LIMIT 1)
    WHEN EXISTS (SELECT 1 FROM customers WHERE id = auth.uid() AND is_active = TRUE) THEN
      'customer'
    ELSE ''
  END
$$;

CREATE OR REPLACE FUNCTION is_active_user()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT get_my_role() <> ''
$$;

-- Never trust client-supplied staff/admin roles during public signup.
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name  TEXT;
  v_phone TEXT;
BEGIN
  v_name  := COALESCE(NULLIF(TRIM(NEW.raw_user_meta_data ->> 'full_name'), ''), NEW.email, '');
  v_phone := NEW.raw_user_meta_data ->> 'phone';

  INSERT INTO customers (id, name, email, phone, is_active)
  VALUES (NEW.id, v_name, NEW.email, v_phone, FALSE)
  ON CONFLICT (id) DO UPDATE
    SET name  = EXCLUDED.name,
        email = EXCLUDED.email,
        phone = EXCLUDED.phone;

  RETURN NEW;
END;
$$;

-- Only issue app_role claim when the user is currently active.
CREATE OR REPLACE FUNCTION custom_access_token_hook(event JSONB)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  claims JSONB;
  v_role TEXT;
  v_uid  UUID;
BEGIN
  v_uid := (event -> 'claims' ->> 'sub')::UUID;

  SELECT role::TEXT INTO v_role
  FROM profiles
  WHERE id = v_uid AND is_active = TRUE;

  IF v_role IS NULL THEN
    SELECT 'customer' INTO v_role
    FROM customers
    WHERE id = v_uid AND is_active = TRUE;
  END IF;

  claims := event -> 'claims';

  IF v_role IS NOT NULL THEN
    claims := jsonb_set(claims, '{app_role}', to_jsonb(v_role));
  ELSE
    claims := claims - 'app_role';
  END IF;

  RETURN jsonb_set(event, '{claims}', claims);
END;
$$;

REVOKE ALL ON FUNCTION custom_access_token_hook(JSONB) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION custom_access_token_hook(JSONB) TO supabase_auth_admin;

-- ── 2. B02 & A05: Harden Remaining RLS Policies ──────────────

DROP POLICY IF EXISTS "profiles_select" ON profiles;
CREATE POLICY "profiles_select" ON profiles FOR SELECT
  USING (id = auth.uid() OR (is_active_user() AND is_admin()));

DROP POLICY IF EXISTS "profiles_update" ON profiles;
CREATE POLICY "profiles_update" ON profiles FOR UPDATE
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "brands_select_all" ON brands;
CREATE POLICY "brands_select_all" ON brands FOR SELECT
  USING (is_active_user());

DROP POLICY IF EXISTS "brands_insert_admin" ON brands;
CREATE POLICY "brands_insert_admin" ON brands FOR INSERT
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "brands_update_admin" ON brands;
CREATE POLICY "brands_update_admin" ON brands FOR UPDATE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "brands_delete_admin" ON brands;
CREATE POLICY "brands_delete_admin" ON brands FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "series_select_all" ON series;
CREATE POLICY "series_select_all" ON series FOR SELECT
  USING (is_active_user());

DROP POLICY IF EXISTS "series_insert_admin" ON series;
CREATE POLICY "series_insert_admin" ON series FOR INSERT
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "series_update_admin" ON series;
CREATE POLICY "series_update_admin" ON series FOR UPDATE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "series_delete_admin" ON series;
CREATE POLICY "series_delete_admin" ON series FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "variants_select_all" ON variants;
CREATE POLICY "variants_select_all" ON variants FOR SELECT
  USING (is_active_user());

DROP POLICY IF EXISTS "variants_insert_admin" ON variants;
CREATE POLICY "variants_insert_admin" ON variants FOR INSERT
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "variants_update_admin" ON variants;
CREATE POLICY "variants_update_admin" ON variants FOR UPDATE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "variants_delete_admin" ON variants;
CREATE POLICY "variants_delete_admin" ON variants FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "spec_select_all" ON variant_spec_attributes;
CREATE POLICY "spec_select_all" ON variant_spec_attributes FOR SELECT
  USING (is_active_user());

DROP POLICY IF EXISTS "spec_insert_admin" ON variant_spec_attributes;
CREATE POLICY "spec_insert_admin" ON variant_spec_attributes FOR INSERT
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "spec_update_admin" ON variant_spec_attributes;
CREATE POLICY "spec_update_admin" ON variant_spec_attributes FOR UPDATE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "spec_delete_admin" ON variant_spec_attributes;
CREATE POLICY "spec_delete_admin" ON variant_spec_attributes FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "assignments_select" ON employee_customer_assignments;
CREATE POLICY "assignments_select" ON employee_customer_assignments FOR SELECT
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant() OR employee_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "assignments_insert_admin" ON employee_customer_assignments;
CREATE POLICY "assignments_insert_admin" ON employee_customer_assignments FOR INSERT
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "assignments_delete_admin" ON employee_customer_assignments;
CREATE POLICY "assignments_delete_admin" ON employee_customer_assignments FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "customers_update_admin" ON customers;
CREATE POLICY "customers_update_admin" ON customers FOR UPDATE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "customers_delete_admin" ON customers;
CREATE POLICY "customers_delete_admin" ON customers FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "orders_delete_admin" ON orders;
CREATE POLICY "orders_delete_admin" ON orders FOR DELETE
  USING (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "line_items_update" ON order_line_items;
CREATE POLICY "line_items_update" ON order_line_items FOR UPDATE
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant()
      OR EXISTS (
        SELECT 1 FROM orders
        WHERE orders.id = order_line_items.order_id
          AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
          AND orders.status = 'DRAFT'
      )
    )
  );

DROP POLICY IF EXISTS "line_items_delete" ON order_line_items;
CREATE POLICY "line_items_delete" ON order_line_items FOR DELETE
  USING (
    is_active_user() AND (
      is_admin()
      OR EXISTS (
        SELECT 1 FROM orders
        WHERE orders.id = order_line_items.order_id
          AND (orders.employee_id = auth.uid() OR orders.customer_id = auth.uid())
          AND orders.status = 'DRAFT'
      )
    )
  );

-- A05: Restrict tally_config, discount_rate_history, and app_settings
DROP POLICY IF EXISTS "tally_config_select_auth" ON tally_config;
CREATE POLICY "tally_config_select_admin_acct" ON tally_config FOR SELECT
  USING (is_active_user() AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "tally_config_manage_admin_acct" ON tally_config;
CREATE POLICY "tally_config_manage_admin_acct" ON tally_config FOR ALL
  USING (is_active_user() AND (is_admin() OR is_accountant()))
  WITH CHECK (is_active_user() AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "discount_rate_select_all" ON discount_rate_history;
CREATE POLICY "discount_rate_select_staff" ON discount_rate_history FOR SELECT
  USING (is_active_user() AND (is_admin() OR is_accountant() OR is_employee()));

DROP POLICY IF EXISTS "discount_rate_insert_admin_acct" ON discount_rate_history;
CREATE POLICY "discount_rate_insert_admin_acct" ON discount_rate_history FOR INSERT
  WITH CHECK (is_active_user() AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "app_settings_select_auth" ON app_settings;
CREATE POLICY "app_settings_select_active" ON app_settings FOR SELECT
  USING (is_active_user());

DROP POLICY IF EXISTS "app_settings_update_admin_acct" ON app_settings;
CREATE POLICY "app_settings_update_admin_acct" ON app_settings FOR UPDATE
  USING (is_active_user() AND (is_admin() OR is_accountant()))
  WITH CHECK (is_active_user() AND (is_admin() OR is_accountant()));

-- Customer-safe pricing projection: hides discounts when customer_show_discounts is FALSE
-- and hides all rows from pending/disabled users.
DROP VIEW IF EXISTS variants_with_current_discount;
CREATE VIEW variants_with_current_discount AS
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
  CASE
    WHEN NOT is_active_user() THEN 0::NUMERIC(5,2)
    WHEN get_my_role() = 'customer' AND NOT COALESCE((SELECT customer_show_discounts FROM app_settings LIMIT 1), TRUE)
      THEN 0::NUMERIC(5,2)
    ELSE COALESCE(d.rate_pct, 0)::NUMERIC(5,2)
  END AS current_discount_rate
FROM variants v
LEFT JOIN LATERAL (
  SELECT rate_pct
  FROM discount_rate_history
  WHERE variant_id = v.id
  ORDER BY effective_from DESC
  LIMIT 1
) d ON TRUE
WHERE is_active_user();

GRANT SELECT ON variants_with_current_discount TO authenticated;

-- Harden bulk RPCs from migration 011
CREATE OR REPLACE FUNCTION apply_bulk_discount_rate(
  p_brand_id  UUID DEFAULT NULL,
  p_series_id UUID DEFAULT NULL,
  p_category  TEXT DEFAULT NULL,
  p_rate_pct  NUMERIC DEFAULT 0
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INT := 0;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF p_rate_pct < 0 OR p_rate_pct > 100 THEN
    RAISE EXCEPTION 'Discount rate must be between 0 and 100';
  END IF;

  INSERT INTO discount_rate_history (variant_id, rate_pct, effective_from, set_by)
  SELECT v.id, p_rate_pct, NOW(), auth.uid()
  FROM variants v
  JOIN series s ON s.id = v.series_id
  WHERE v.is_active = TRUE
    AND (p_brand_id IS NULL OR s.brand_id = p_brand_id)
    AND (p_series_id IS NULL OR v.series_id = p_series_id)
    AND (p_category IS NULL OR p_category = 'All' OR s.category = p_category);

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION apply_bulk_gst_hsn(
  p_brand_id     UUID DEFAULT NULL,
  p_series_id    UUID DEFAULT NULL,
  p_category     TEXT DEFAULT NULL,
  p_gst_rate_pct NUMERIC DEFAULT NULL,
  p_hsn_code     TEXT DEFAULT NULL
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INT := 0;
  v_hsn   TEXT := NULLIF(TRIM(COALESCE(p_hsn_code, '')), '');
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  IF p_gst_rate_pct IS NOT NULL AND (p_gst_rate_pct < 0 OR p_gst_rate_pct > 28) THEN
    RAISE EXCEPTION 'GST rate must be between 0 and 28';
  END IF;

  IF p_gst_rate_pct IS NULL AND v_hsn IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE variants v
  SET
    gst_rate_pct = COALESCE(p_gst_rate_pct, v.gst_rate_pct),
    hsn_code     = COALESCE(v_hsn, v.hsn_code)
  FROM series s
  WHERE s.id = v.series_id
    AND v.is_active = TRUE
    AND (p_brand_id IS NULL OR s.brand_id = p_brand_id)
    AND (p_series_id IS NULL OR v.series_id = p_series_id)
    AND (p_category IS NULL OR p_category = 'All' OR s.category = p_category);

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

-- ── 3. B03: Private Invoice Storage Isolation & Legacy Path Helper ──

CREATE OR REPLACE FUNCTION normalize_invoice_object_name(p_ref TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  v_clean TEXT;
  v_idx   INT;
BEGIN
  IF p_ref IS NULL OR TRIM(p_ref) = '' THEN
    RETURN NULL;
  END IF;
  v_clean := SPLIT_PART(TRIM(p_ref), '?', 1);
  v_idx := STRPOS(v_clean, '/object/sign/invoices/');
  IF v_idx > 0 THEN
    RETURN SUBSTRING(v_clean FROM v_idx + LENGTH('/object/sign/invoices/'));
  END IF;
  v_idx := STRPOS(v_clean, '/object/authenticated/invoices/');
  IF v_idx > 0 THEN
    RETURN SUBSTRING(v_clean FROM v_idx + LENGTH('/object/authenticated/invoices/'));
  END IF;
  RETURN v_clean;
END;
$$;

CREATE OR REPLACE FUNCTION can_access_invoice_object(p_object_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT is_active_user() AND (
    is_admin()
    OR is_accountant()
    OR EXISTS (
      SELECT 1 FROM orders o
      WHERE normalize_invoice_object_name(o.invoice_pdf_url) = p_object_name
        AND (o.customer_id = auth.uid() OR o.employee_id = auth.uid())
    )
  )
$$;

CREATE OR REPLACE FUNCTION get_authorized_invoice_path(p_order_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
BEGIN
  IF NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  SELECT id, customer_id, employee_id, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id;

  IF NOT FOUND OR v_order.invoice_pdf_url IS NULL THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  IF NOT (
    is_admin()
    OR is_accountant()
    OR v_order.customer_id = auth.uid()
    OR v_order.employee_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Forbidden: you do not have access to this invoice';
  END IF;

  RETURN normalize_invoice_object_name(v_order.invoice_pdf_url);
END;
$$;

DROP POLICY IF EXISTS "invoices_auth_read" ON storage.objects;
CREATE POLICY "invoices_auth_read" ON storage.objects FOR SELECT
  USING (
    bucket_id = 'invoices'
    AND can_access_invoice_object(storage.objects.name)
  );

DROP POLICY IF EXISTS "chits_edge_insert" ON storage.objects;
CREATE POLICY "chits_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'chits' AND is_active_user() AND (is_admin() OR is_accountant()));

DROP POLICY IF EXISTS "invoices_edge_insert" ON storage.objects;
CREATE POLICY "invoices_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'invoices' AND is_active_user() AND (is_admin() OR is_accountant()));

-- ── 4. F03 & B06: Server-Side Discount Validation & UNCERTAIN Tally State ──

ALTER TABLE orders DROP CONSTRAINT IF EXISTS orders_tally_sync_status_check;
ALTER TABLE orders ADD CONSTRAINT orders_tally_sync_status_check
  CHECK (tally_sync_status IN ('NOT_POSTED', 'UNCERTAIN', 'POSTED', 'FAILED'));

CREATE OR REPLACE FUNCTION apply_discounts_atomic(
  p_order_id           UUID,
  p_use_order_flat     BOOLEAN,
  p_order_discount_pct NUMERIC DEFAULT 0,
  p_line_discounts     JSONB DEFAULT '[]'::JSONB
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order         RECORD;
  v_max_disc      NUMERIC(5,2) := 100.00;
  v_allow_stack   BOOLEAN := FALSE;
  v_require_chit  BOOLEAN := TRUE;
  v_line_count    INT := 0;
  v_entry         JSONB;
  v_line_id       UUID;
  v_rate          NUMERIC(5,2);
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant role required';
  END IF;

  SELECT
    COALESCE(max_accountant_discount_pct, 100.00),
    COALESCE(allow_discount_stacking, FALSE),
    COALESCE(require_chit_before_invoice, TRUE)
  INTO v_max_disc, v_allow_stack, v_require_chit
  FROM app_settings
  LIMIT 1;

  SELECT id, status::TEXT AS status
  INTO v_order
  FROM orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF v_order.status IN ('INVOICED', 'SENT_TO_CUSTOMER', 'DRAFT') THEN
    RAISE EXCEPTION 'Cannot apply discounts to order in status %', v_order.status;
  END IF;

  IF v_require_chit AND v_order.status = 'SUBMITTED' THEN
    RAISE EXCEPTION 'Warehouse chit is required before applying discounts';
  END IF;

  SELECT COUNT(*)::INT INTO v_line_count
  FROM order_line_items
  WHERE order_id = p_order_id;

  IF v_line_count = 0 THEN
    RAISE EXCEPTION 'Cannot discount an empty order';
  END IF;

  IF p_use_order_flat THEN
    IF p_order_discount_pct < 0 OR p_order_discount_pct > v_max_disc THEN
      RAISE EXCEPTION 'Order discount exceeds configured limit of % %%', v_max_disc;
    END IF;

    IF NOT v_allow_stack THEN
      UPDATE order_line_items
      SET additional_discount_rate = 0
      WHERE order_id = p_order_id;
    END IF;

    UPDATE orders
    SET
      order_discount_pct = p_order_discount_pct,
      status = 'DISCOUNTED',
      discounted_at = NOW()
    WHERE id = p_order_id;
  ELSE
    FOR v_entry IN SELECT * FROM jsonb_array_elements(COALESCE(p_line_discounts, '[]'::JSONB)) LOOP
      v_line_id := (v_entry ->> 'id')::UUID;
      v_rate := COALESCE((v_entry ->> 'rate')::NUMERIC, 0);
      IF v_rate < 0 OR v_rate > v_max_disc THEN
        RAISE EXCEPTION 'Line discount exceeds configured limit of % %%', v_max_disc;
      END IF;
      UPDATE order_line_items
      SET additional_discount_rate = v_rate
      WHERE id = v_line_id AND order_id = p_order_id;
    END LOOP;

    UPDATE orders
    SET
      order_discount_pct = NULL,
      status = 'DISCOUNTED',
      discounted_at = NOW()
    WHERE id = p_order_id;
  END IF;
END;
$$;
