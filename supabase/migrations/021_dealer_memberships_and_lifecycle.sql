-- ============================================================
-- 021_dealer_memberships_and_lifecycle.sql
-- Jay Polymers — Phase 2: A02 (Dealer & Login Identity) + A06 (Account Lifecycle)
-- ============================================================

-- ── 1. A06: Explicit Lifecycle States on Profiles & Customers ──

ALTER TABLE profiles
  ADD COLUMN IF NOT EXISTS lifecycle_state TEXT NOT NULL DEFAULT 'PENDING',
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

ALTER TABLE profiles DROP CONSTRAINT IF EXISTS profiles_lifecycle_state_check;
ALTER TABLE profiles ADD CONSTRAINT profiles_lifecycle_state_check
  CHECK (lifecycle_state IN ('PENDING', 'ACTIVE', 'DISABLED'));

UPDATE profiles
SET lifecycle_state = CASE
  WHEN is_active = TRUE THEN 'ACTIVE'
  ELSE 'PENDING'
END;

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS lifecycle_state TEXT NOT NULL DEFAULT 'PENDING',
  ADD COLUMN IF NOT EXISTS review_required BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

ALTER TABLE customers DROP CONSTRAINT IF EXISTS customers_lifecycle_state_check;
ALTER TABLE customers ADD CONSTRAINT customers_lifecycle_state_check
  CHECK (lifecycle_state IN ('PENDING', 'ACTIVE', 'DISABLED'));

UPDATE customers
SET
  lifecycle_state = CASE
    WHEN is_active = TRUE THEN 'ACTIVE'
    ELSE 'PENDING'
  END,
  review_required = (is_active = FALSE);

-- Keep legacy is_active synchronized with authoritative lifecycle_state
CREATE OR REPLACE FUNCTION sync_lifecycle_is_active()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.lifecycle_state = 'ACTIVE' THEN
      NEW.is_active := TRUE;
    ELSIF NEW.is_active = TRUE AND NEW.lifecycle_state = 'PENDING' THEN
      NEW.lifecycle_state := 'ACTIVE';
    ELSIF NEW.lifecycle_state IN ('PENDING', 'DISABLED') THEN
      NEW.is_active := FALSE;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.lifecycle_state IS DISTINCT FROM OLD.lifecycle_state THEN
    NEW.is_active := (NEW.lifecycle_state = 'ACTIVE');
  ELSIF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
    NEW.lifecycle_state := CASE
      WHEN NEW.is_active = TRUE THEN 'ACTIVE'
      WHEN OLD.lifecycle_state = 'ACTIVE' THEN 'DISABLED'
      ELSE 'PENDING'
    END;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_profiles_lifecycle ON profiles;
CREATE TRIGGER trg_sync_profiles_lifecycle
  BEFORE INSERT OR UPDATE ON profiles
  FOR EACH ROW
  EXECUTE FUNCTION sync_lifecycle_is_active();

DROP TRIGGER IF EXISTS trg_sync_customers_lifecycle ON customers;
CREATE TRIGGER trg_sync_customers_lifecycle
  BEFORE INSERT OR UPDATE ON customers
  FOR EACH ROW
  EXECUTE FUNCTION sync_lifecycle_is_active();

-- Keep dealer_memberships synchronized when a customer signup is created or approved/disabled
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_raw_role TEXT := LOWER(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'app_role', 'customer')));
  v_name     TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'full_name', '')), '');
  v_phone    TEXT := NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data ->> 'phone', '')), '');
BEGIN
  IF v_raw_role = 'customer' THEN
    INSERT INTO customers (id, name, phone, is_active, lifecycle_state)
    VALUES (NEW.id, COALESCE(v_name, COALESCE(NEW.email, 'Pending Customer')), v_phone, FALSE, 'PENDING')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO dealer_memberships (customer_id, user_id, lifecycle_state, is_primary)
    VALUES (NEW.id, NEW.id, 'PENDING', TRUE)
    ON CONFLICT (customer_id, user_id) DO NOTHING;
  END IF;
  -- Staff/admin profiles are never auto-created from client signup metadata.
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION sync_customer_membership_on_customer_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.lifecycle_state = 'ACTIVE' AND OLD.lifecycle_state IS DISTINCT FROM 'ACTIVE' THEN
    UPDATE dealer_memberships
    SET lifecycle_state = 'ACTIVE', approved_at = COALESCE(approved_at, NOW()), updated_at = NOW()
    WHERE customer_id = NEW.id AND lifecycle_state = 'PENDING';
  ELSIF NEW.lifecycle_state = 'DISABLED' AND OLD.lifecycle_state IS DISTINCT FROM 'DISABLED' THEN
    UPDATE dealer_memberships
    SET lifecycle_state = 'DISABLED', updated_at = NOW()
    WHERE customer_id = NEW.id AND lifecycle_state IN ('PENDING', 'ACTIVE');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_customer_membership_state ON customers;
CREATE TRIGGER trg_sync_customer_membership_state
  AFTER UPDATE ON customers
  FOR EACH ROW
  EXECUTE FUNCTION sync_customer_membership_on_customer_change();

-- ── 2. A02: Dealer Memberships & Invitations ──────────────────

CREATE TABLE IF NOT EXISTS dealer_memberships (
  id                UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  customer_id       UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  user_id           UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  lifecycle_state   TEXT NOT NULL DEFAULT 'PENDING'
                      CHECK (lifecycle_state IN ('PENDING', 'ACTIVE', 'DISABLED', 'REVOKED')),
  is_primary        BOOLEAN NOT NULL DEFAULT FALSE,
  invited_by        UUID NULL,
  approved_by       UUID NULL,
  approved_at       TIMESTAMPTZ NULL,
  revoked_by        UUID NULL,
  revoked_at        TIMESTAMPTZ NULL,
  revocation_reason TEXT NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_dealer_memberships_customer_user_unique
  ON dealer_memberships (customer_id, user_id);

CREATE INDEX IF NOT EXISTS idx_dealer_memberships_user_active
  ON dealer_memberships (user_id, lifecycle_state);

CREATE INDEX IF NOT EXISTS idx_dealer_memberships_customer_active
  ON dealer_memberships (customer_id, lifecycle_state);

CREATE TABLE IF NOT EXISTS dealer_invitations (
  id          UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  customer_id UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  email       TEXT NOT NULL,
  token_hash  TEXT NOT NULL UNIQUE,
  expires_at  TIMESTAMPTZ NOT NULL,
  accepted_at TIMESTAMPTZ NULL,
  accepted_by UUID NULL,
  revoked_at  TIMESTAMPTZ NULL,
  created_by  UUID NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Deterministic backfill ONLY where customer.id matches an actual auth.users.id
INSERT INTO dealer_memberships (customer_id, user_id, lifecycle_state, is_primary, approved_at)
SELECT
  c.id,
  c.id,
  CASE
    WHEN c.lifecycle_state = 'ACTIVE' THEN 'ACTIVE'
    WHEN c.lifecycle_state = 'DISABLED' THEN 'DISABLED'
    ELSE 'PENDING'
  END,
  TRUE,
  CASE WHEN c.lifecycle_state = 'ACTIVE' THEN c.created_at ELSE NULL END
FROM customers c
JOIN auth.users u ON u.id = c.id
ON CONFLICT (customer_id, user_id) DO NOTHING;

-- ── 3. Membership-Aware Authorization Helpers ─────────────────

CREATE OR REPLACE FUNCTION get_my_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (
      SELECT p.role::TEXT
      FROM profiles p
      WHERE p.id = auth.uid()
        AND p.lifecycle_state = 'ACTIVE'
    ),
    (
      SELECT 'customer'
      FROM dealer_memberships dm
      JOIN customers c ON c.id = dm.customer_id
      WHERE dm.user_id = auth.uid()
        AND dm.lifecycle_state = 'ACTIVE'
        AND c.lifecycle_state = 'ACTIVE'
      LIMIT 1
    )
  )
$$;

CREATE OR REPLACE FUNCTION is_active_user()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN auth.uid() IS NULL THEN FALSE
    WHEN EXISTS (
      SELECT 1 FROM profiles p
      WHERE p.id = auth.uid() AND p.lifecycle_state = 'ACTIVE'
    ) THEN TRUE
    WHEN EXISTS (
      SELECT 1
      FROM dealer_memberships dm
      JOIN customers c ON c.id = dm.customer_id
      WHERE dm.user_id = auth.uid()
        AND dm.lifecycle_state = 'ACTIVE'
        AND c.lifecycle_state = 'ACTIVE'
    ) THEN TRUE
    ELSE FALSE
  END
$$;

CREATE OR REPLACE FUNCTION has_active_dealer_access(p_customer_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    auth.uid() IS NOT NULL
    AND p_customer_id IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM dealer_memberships dm
      JOIN customers c ON c.id = dm.customer_id
      WHERE dm.customer_id = p_customer_id
        AND dm.user_id = auth.uid()
        AND dm.lifecycle_state = 'ACTIVE'
        AND c.lifecycle_state = 'ACTIVE'
    )
$$;

-- Update custom_access_token_hook to emit app_role only for ACTIVE profiles or ACTIVE dealer memberships
CREATE OR REPLACE FUNCTION custom_access_token_hook(event JSONB)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID := (event ->> 'user_id')::UUID;
  v_role    TEXT;
  v_claims  JSONB;
BEGIN
  SELECT p.role::TEXT INTO v_role
  FROM profiles p
  WHERE p.id = v_user_id AND p.lifecycle_state = 'ACTIVE';

  IF v_role IS NULL THEN
    SELECT 'customer' INTO v_role
    FROM dealer_memberships dm
    JOIN customers c ON c.id = dm.customer_id
    WHERE dm.user_id = v_user_id
      AND dm.lifecycle_state = 'ACTIVE'
      AND c.lifecycle_state = 'ACTIVE'
    LIMIT 1;
  END IF;

  v_claims := COALESCE(event -> 'claims', '{}'::JSONB);
  IF v_role IS NOT NULL THEN
    v_claims := jsonb_set(v_claims, '{app_role}', to_jsonb(v_role));
  ELSE
    v_claims := v_claims - 'app_role';
  END IF;

  RETURN jsonb_set(event, '{claims}', v_claims);
END;
$$;

REVOKE ALL ON FUNCTION custom_access_token_hook(JSONB) FROM PUBLIC, anon, authenticated;

-- ── 4. Update RLS Policies for Dealer Memberships ─────────────

ALTER TABLE dealer_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE dealer_invitations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "dm_select" ON dealer_memberships;
CREATE POLICY "dm_select" ON dealer_memberships FOR SELECT
  USING (
    user_id = auth.uid()
    OR (is_active_user() AND (is_admin() OR is_accountant()))
  );

DROP POLICY IF EXISTS "dm_manage_admin" ON dealer_memberships;
CREATE POLICY "dm_manage_admin" ON dealer_memberships FOR ALL
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "di_admin_all" ON dealer_invitations;
CREATE POLICY "di_admin_all" ON dealer_invitations FOR ALL
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

DROP POLICY IF EXISTS "customers_select_all" ON customers;
CREATE POLICY "customers_select_all" ON customers FOR SELECT
  USING (
    id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM dealer_memberships dm
      WHERE dm.customer_id = customers.id AND dm.user_id = auth.uid()
    )
    OR (is_active_user() AND (is_admin() OR is_accountant() OR is_employee()))
  );

DROP POLICY IF EXISTS "orders_select" ON orders;
CREATE POLICY "orders_select" ON orders FOR SELECT
  USING (
    is_active_user() AND (
      is_admin() OR is_accountant()
      OR employee_id = auth.uid()
      OR has_active_dealer_access(customer_id)
    )
  );

DROP POLICY IF EXISTS "orders_insert" ON orders;
CREATE POLICY "orders_insert" ON orders FOR INSERT
  WITH CHECK (
    is_active_user() AND (
      is_admin()
      OR is_employee()
      OR (is_customer() AND has_active_dealer_access(customer_id))
    )
  );

DROP POLICY IF EXISTS "orders_update" ON orders;
CREATE POLICY "orders_update" ON orders FOR UPDATE
  USING (
    is_active_user() AND (
      is_admin()
      OR is_accountant()
      OR (is_employee() AND employee_id = auth.uid() AND status = 'DRAFT')
      OR (is_customer() AND has_active_dealer_access(customer_id) AND status = 'DRAFT')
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
          AND (orders.employee_id = auth.uid() OR has_active_dealer_access(orders.customer_id))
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
          AND (orders.employee_id = auth.uid() OR has_active_dealer_access(orders.customer_id))
          AND orders.status IN ('DRAFT', 'SUBMITTED')
      )
    )
  );

CREATE OR REPLACE FUNCTION can_access_invoice_object(p_object_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    p_object_name IS NOT NULL
    AND TRIM(p_object_name) <> ''
    AND is_active_user()
    AND (
      is_admin()
      OR is_accountant()
      OR EXISTS (
        SELECT 1 FROM orders o
        WHERE o.invoice_pdf_url IS NOT NULL
          AND normalize_invoice_object_name(o.invoice_pdf_url) = p_object_name
          AND (
            (o.employee_id IS NOT NULL AND o.employee_id = auth.uid())
            OR has_active_dealer_access(o.customer_id)
          )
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
  v_path  TEXT;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  SELECT id, customer_id, employee_id, invoice_pdf_url
  INTO v_order
  FROM orders
  WHERE id = p_order_id;

  IF NOT FOUND OR v_order.invoice_pdf_url IS NULL OR TRIM(v_order.invoice_pdf_url) = '' THEN
    RAISE EXCEPTION 'Invoice not found';
  END IF;

  IF NOT (
    is_admin()
    OR is_accountant()
    OR has_active_dealer_access(v_order.customer_id)
    OR (v_order.employee_id IS NOT NULL AND v_order.employee_id = auth.uid())
  ) THEN
    RAISE EXCEPTION 'Forbidden: you do not have access to this invoice';
  END IF;

  v_path := normalize_invoice_object_name(v_order.invoice_pdf_url);
  IF v_path IS NULL OR TRIM(v_path) = '' THEN
    RAISE EXCEPTION 'Invoice path is invalid';
  END IF;
  RETURN v_path;
END;
$$;

-- ── 5. Dealer Invitation & Membership Linking RPCs ────────────

CREATE OR REPLACE FUNCTION create_dealer_invitation(
  p_customer_id   UUID,
  p_email         TEXT,
  p_expires_hours INT DEFAULT 72
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email      TEXT := LOWER(TRIM(COALESCE(p_email, '')));
  v_raw_token  TEXT := replace(gen_random_uuid()::TEXT || gen_random_uuid()::TEXT, '-', '');
  v_token_hash TEXT := encode(sha256(convert_to(v_raw_token, 'UTF8')), 'hex');
  v_inv_id     UUID;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: active admin required';
  END IF;

  IF v_email = '' OR v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' THEN
    RAISE EXCEPTION 'Valid email address is required';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM customers WHERE id = p_customer_id) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

  -- Revoke any prior open invitation for the same customer & email
  UPDATE dealer_invitations
  SET revoked_at = NOW()
  WHERE customer_id = p_customer_id
    AND email = v_email
    AND accepted_at IS NULL
    AND revoked_at IS NULL;

  INSERT INTO dealer_invitations (customer_id, email, token_hash, expires_at, created_by)
  VALUES (
    p_customer_id,
    v_email,
    v_token_hash,
    NOW() + make_interval(hours => GREATEST(1, LEAST(720, COALESCE(p_expires_hours, 72)))),
    auth.uid()
  )
  RETURNING id INTO v_inv_id;

  RETURN jsonb_build_object(
    'invitation_id', v_inv_id,
    'token', v_raw_token,
    'customer_id', p_customer_id,
    'email', v_email
  );
END;
$$;

CREATE OR REPLACE FUNCTION accept_dealer_invitation(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid        UUID := auth.uid();
  v_user_email TEXT;
  v_token_hash TEXT := encode(sha256(convert_to(TRIM(COALESCE(p_token, '')), 'UTF8')), 'hex');
  v_inv        RECORD;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to accept dealer invitation';
  END IF;

  SELECT LOWER(email) INTO v_user_email FROM auth.users WHERE id = v_uid;
  IF v_user_email IS NULL THEN
    RAISE EXCEPTION 'Authenticated user record not found';
  END IF;

  SELECT * INTO v_inv
  FROM dealer_invitations
  WHERE token_hash = v_token_hash
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid dealer invitation token';
  END IF;

  IF v_inv.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'Dealer invitation has been revoked';
  END IF;

  IF v_inv.accepted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Dealer invitation has already been used';
  END IF;

  IF v_inv.expires_at < NOW() THEN
    RAISE EXCEPTION 'Dealer invitation has expired';
  END IF;

  IF LOWER(v_inv.email) <> v_user_email THEN
    RAISE EXCEPTION 'Invitation email does not match authenticated account';
  END IF;

  UPDATE dealer_invitations
  SET accepted_at = NOW(), accepted_by = v_uid
  WHERE id = v_inv.id;

  INSERT INTO dealer_memberships (customer_id, user_id, lifecycle_state, is_primary, invited_by, approved_by, approved_at)
  VALUES (v_inv.customer_id, v_uid, 'ACTIVE', TRUE, v_inv.created_by, v_inv.created_by, NOW())
  ON CONFLICT (customer_id, user_id) DO UPDATE
  SET lifecycle_state = 'ACTIVE', approved_by = v_inv.created_by, approved_at = NOW(), revoked_at = NULL, updated_at = NOW();

  UPDATE customers
  SET lifecycle_state = 'ACTIVE', is_active = TRUE
  WHERE id = v_inv.customer_id AND lifecycle_state = 'PENDING';

  RETURN jsonb_build_object('customer_id', v_inv.customer_id, 'status', 'ACTIVE');
END;
$$;

CREATE OR REPLACE FUNCTION revoke_dealer_membership(
  p_membership_id UUID,
  p_reason        TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: active admin required';
  END IF;

  UPDATE dealer_memberships
  SET
    lifecycle_state   = 'REVOKED',
    revoked_by        = auth.uid(),
    revoked_at        = NOW(),
    revocation_reason = NULLIF(TRIM(COALESCE(p_reason, '')), ''),
    updated_at        = NOW()
  WHERE id = p_membership_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dealer membership not found';
  END IF;
END;
$$;

-- Update submit_order_atomic to verify customer membership via has_active_dealer_access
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
  v_settings_count    INT := 0;
  v_settings          RECORD;
  v_self_order_ok     BOOLEAN;
  v_enforce_credit    BOOLEAN;
  v_enforce_pkg       BOOLEAN;
  v_default_gst       NUMERIC(5,2);
  v_customer          RECORD;
  v_existing          RECORD;
  v_existing_items    JSONB;
  v_requested_items   JSONB;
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
  v_clean_draft_id    TEXT := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_owner_matches     BOOLEAN := FALSE;
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Unauthorized: active user account required';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one item';
  END IF;

  PERFORM set_config('app.trusted_order_write', '1', TRUE);

  SELECT COUNT(*)::INT INTO v_settings_count FROM app_settings;
  IF v_settings_count <> 1 THEN
    RAISE EXCEPTION 'Business settings are missing or ambiguous (count=%). Order submission blocked.', v_settings_count;
  END IF;

  SELECT
    customer_self_order_enabled,
    enforce_credit_limit,
    enforce_pkg_multiples,
    default_gst_rate_pct
  INTO v_settings
  FROM app_settings
  LIMIT 1;

  IF v_settings.customer_self_order_enabled IS NULL
     OR v_settings.enforce_credit_limit IS NULL
     OR v_settings.enforce_pkg_multiples IS NULL
     OR v_settings.default_gst_rate_pct IS NULL
     OR v_settings.default_gst_rate_pct < 0
     OR v_settings.default_gst_rate_pct > 28 THEN
    RAISE EXCEPTION 'Business settings are incomplete or invalid. Order submission blocked.';
  END IF;

  v_self_order_ok  := v_settings.customer_self_order_enabled;
  v_enforce_credit := v_settings.enforce_credit_limit;
  v_enforce_pkg    := v_settings.enforce_pkg_multiples;
  v_default_gst    := v_settings.default_gst_rate_pct;

  IF v_role = 'customer' THEN
    IF NOT has_active_dealer_access(p_customer_id) THEN
      RAISE EXCEPTION 'Forbidden: customers can only place orders for their verified dealer account';
    END IF;
    IF NOT v_self_order_ok THEN
      RAISE EXCEPTION 'Self-service ordering is currently disabled by administrator';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant', 'employee') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot submit orders', v_role;
  END IF;

  SELECT id, name, is_active, lifecycle_state, credit_limit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF v_customer.lifecycle_state <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Customer account is not active (state: %)', v_customer.lifecycle_state;
  END IF;

  IF v_clean_draft_id IS NOT NULL THEN
    SELECT id, customer_id, employee_id
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      v_owner_matches := CASE
        WHEN v_role = 'customer'
          THEN has_active_dealer_access(v_existing.customer_id) AND v_existing.employee_id IS NULL
        WHEN v_role IN ('employee', 'accountant', 'admin')
          THEN v_existing.employee_id IS NOT NULL AND v_existing.employee_id = v_uid
        ELSE FALSE
      END;

      SELECT COALESCE(
        jsonb_agg(jsonb_build_object('variant_id', variant_id::TEXT, 'qty', qty) ORDER BY variant_id, qty),
        '[]'::JSONB
      )
      INTO v_existing_items
      FROM order_line_items
      WHERE order_id = v_existing.id;

      SELECT COALESCE(
        jsonb_agg(jsonb_build_object('variant_id', (elem ->> 'variant_id')::UUID::TEXT, 'qty', (elem ->> 'qty')::INT) ORDER BY (elem ->> 'variant_id')::UUID, (elem ->> 'qty')::INT),
        '[]'::JSONB
      )
      INTO v_requested_items
      FROM jsonb_array_elements(p_items) AS elem;

      IF NOT v_owner_matches
         OR v_existing.customer_id <> p_customer_id
         OR jsonb_array_length(v_existing_items) = 0
         OR v_existing_items <> v_requested_items THEN
        RAISE EXCEPTION 'Conflicting offline draft %: existing order does not match owner, customer, or line items', v_clean_draft_id;
      END IF;

      RETURN jsonb_build_object('order_id', v_existing.id, 'deduplicated', TRUE);
    END IF;
  END IF;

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
    v_clean_draft_id,
    NOW()
  )
  RETURNING id INTO v_order_id;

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

  IF v_enforce_credit AND COALESCE(v_customer.credit_limit, 0) > 0 THEN
    SELECT COALESCE(SUM(
      GREATEST(0, COALESCE(o.total_amount, 0) - COALESCE(o.paid_amount, 0))
    ), 0)
    INTO v_outstanding
    FROM orders o
    WHERE o.customer_id = p_customer_id
      AND o.id <> v_order_id
      AND o.payment_status <> 'PAID';

    IF (v_outstanding + v_cart_total) > v_customer.credit_limit THEN
      RAISE EXCEPTION 'Credit limit exceeded (limit: %, outstanding: %, new order: %)',
        v_customer.credit_limit, ROUND(v_outstanding, 2), ROUND(v_cart_total, 2);
    END IF;
  END IF;

  RETURN jsonb_build_object('order_id', v_order_id, 'deduplicated', FALSE);
END;
$$;
