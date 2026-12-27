-- ============================================================
-- 024_dealer_creation_assignments_and_reporting.sql
-- Jay Polymers — Phase 2: A01, A12, A13
-- Atomic Rep Create & Order, Accountant Visibility, Registration
-- ============================================================

-- ── 1. A01: Idempotent Client Operation ID on Customers ───────

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS client_operation_id TEXT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_customers_client_op_id
  ON customers (client_operation_id)
  WHERE client_operation_id IS NOT NULL;

CREATE OR REPLACE FUNCTION create_or_select_dealer_atomic(
  p_name                 TEXT,
  p_phone                TEXT DEFAULT NULL,
  p_gstin                TEXT DEFAULT NULL,
  p_address              TEXT DEFAULT NULL,
  p_tally_ledger_name    TEXT DEFAULT NULL,
  p_credit_limit         NUMERIC DEFAULT NULL,
  p_client_operation_id  TEXT DEFAULT NULL,
  p_existing_customer_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid        UUID := auth.uid();
  v_role       TEXT := get_my_role();
  v_name       TEXT := TRIM(COALESCE(p_name, ''));
  v_clean_op   TEXT := NULLIF(TRIM(COALESCE(p_client_operation_id, '')), '');
  v_cust       RECORD;
  v_new_id     UUID;
  v_state      TEXT := 'ACTIVE';
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR v_role NOT IN ('employee', 'admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: active staff role required';
  END IF;

  IF p_credit_limit IS NOT NULL AND p_credit_limit < 0 THEN
    RAISE EXCEPTION 'Credit limit cannot be negative';
  END IF;

  -- Selecting an existing approved dealer
  IF p_existing_customer_id IS NOT NULL THEN
    SELECT id, name, lifecycle_state, is_active
    INTO v_cust
    FROM customers
    WHERE id = p_existing_customer_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Selected dealer not found';
    END IF;
    IF v_cust.lifecycle_state <> 'ACTIVE' THEN
      RAISE EXCEPTION 'Selected dealer is not active (state: %)', v_cust.lifecycle_state;
    END IF;

    IF v_role = 'employee' THEN
      INSERT INTO employee_customer_assignments (employee_id, customer_id)
      VALUES (v_uid, v_cust.id)
      ON CONFLICT DO NOTHING;
    END IF;

    RETURN jsonb_build_object(
      'customer_id', v_cust.id,
      'name', v_cust.name,
      'lifecycle_state', v_cust.lifecycle_state,
      'deduplicated', TRUE
    );
  END IF;

  IF v_name = '' THEN
    RAISE EXCEPTION 'Dealer business name is required';
  END IF;

  -- Idempotency by client_operation_id (never merges by name alone)
  IF v_clean_op IS NOT NULL THEN
    SELECT id, name, lifecycle_state
    INTO v_cust
    FROM customers
    WHERE client_operation_id = v_clean_op
    LIMIT 1;
    IF FOUND THEN
      RETURN jsonb_build_object(
        'customer_id', v_cust.id,
        'name', v_cust.name,
        'lifecycle_state', v_cust.lifecycle_state,
        'deduplicated', TRUE
      );
    END IF;
  END IF;

  -- Rep-created dealers require admin approval unless created by admin
  IF v_role = 'employee' THEN
    v_state := 'PENDING';
  END IF;

  INSERT INTO customers (
    name,
    phone,
    gstin,
    address,
    tally_ledger_name,
    credit_limit,
    is_active,
    lifecycle_state,
    created_by_employee_id,
    client_operation_id
  )
  VALUES (
    v_name,
    NULLIF(TRIM(COALESCE(p_phone, '')), ''),
    NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), ''),
    NULLIF(TRIM(COALESCE(p_address, '')), ''),
    NULLIF(TRIM(COALESCE(p_tally_ledger_name, '')), ''),
    p_credit_limit,
    (v_state = 'ACTIVE'),
    v_state,
    CASE WHEN v_role = 'employee' THEN v_uid ELSE NULL END,
    v_clean_op
  )
  RETURNING id INTO v_new_id;

  IF v_role = 'employee' THEN
    INSERT INTO employee_customer_assignments (employee_id, customer_id)
    VALUES (v_uid, v_new_id);
  END IF;

  RETURN jsonb_build_object(
    'customer_id', v_new_id,
    'name', v_name,
    'lifecycle_state', v_state,
    'deduplicated', FALSE
  );
END;
$$;

-- ── 2. A13: Customer Registration & Provisioning RPC ──────────

CREATE OR REPLACE FUNCTION register_customer_account(
  p_business_name    TEXT,
  p_phone            TEXT DEFAULT NULL,
  p_gstin            TEXT DEFAULT NULL,
  p_address          TEXT DEFAULT NULL,
  p_invitation_token TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid        UUID := auth.uid();
  v_name       TEXT := TRIM(COALESCE(p_business_name, ''));
  v_token      TEXT := NULLIF(TRIM(COALESCE(p_invitation_token, '')), '');
  v_existing   RECORD;
  v_new_cust   UUID;
  v_dup_count  INT := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  -- If invitation token supplied, route to verified invitation acceptance
  IF v_token IS NOT NULL THEN
    RETURN accept_dealer_invitation(v_token);
  END IF;

  IF v_name = '' THEN
    RAISE EXCEPTION 'Business name cannot be empty or whitespace';
  END IF;

  -- Check if user already has a membership
  SELECT dm.customer_id, dm.lifecycle_state
  INTO v_existing
  FROM dealer_memberships dm
  WHERE dm.user_id = v_uid
  LIMIT 1;

  IF FOUND THEN
    IF v_existing.lifecycle_state = 'DISABLED' OR v_existing.lifecycle_state = 'REVOKED' THEN
      RAISE EXCEPTION 'Account access is disabled or revoked; contact administrator';
    END IF;
    RETURN jsonb_build_object('customer_id', v_existing.customer_id, 'status', v_existing.lifecycle_state, 'existing', TRUE);
  END IF;

  -- Check if a manual dealer with same normalized name exists -> flag for review, never auto-merge
  SELECT COUNT(*)::INT INTO v_dup_count
  FROM customers
  WHERE LOWER(TRIM(name)) = LOWER(v_name);

  INSERT INTO customers (
    name, phone, gstin, address, is_active, lifecycle_state, review_required
  )
  VALUES (
    v_name,
    NULLIF(TRIM(COALESCE(p_phone, '')), ''),
    NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), ''),
    NULLIF(TRIM(COALESCE(p_address, '')), ''),
    FALSE,
    'PENDING',
    (v_dup_count > 0)
  )
  RETURNING id INTO v_new_cust;

  INSERT INTO dealer_memberships (customer_id, user_id, lifecycle_state, is_primary)
  VALUES (v_new_cust, v_uid, 'PENDING', TRUE);

  RETURN jsonb_build_object(
    'customer_id', v_new_cust,
    'status', 'PENDING',
    'review_required', (v_dup_count > 0)
  );
END;
$$;

-- ── 3. A12: Scoped Accountant Visibility & Approval Counts ────

CREATE OR REPLACE FUNCTION get_pending_approval_counts()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_pending_customers INT := 0;
  v_pending_staff     INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;

  SELECT COUNT(*)::INT INTO v_pending_customers
  FROM customers
  WHERE lifecycle_state = 'PENDING';

  IF is_admin() THEN
    SELECT COUNT(*)::INT INTO v_pending_staff
    FROM profiles
    WHERE lifecycle_state = 'PENDING';
  END IF;

  RETURN jsonb_build_object(
    'pending_customers', v_pending_customers,
    'pending_staff', v_pending_staff
  );
END;
$$;

CREATE OR REPLACE FUNCTION get_authorized_rep_names(p_rep_ids UUID[] DEFAULT NULL)
RETURNS TABLE(id UUID, full_name TEXT, role TEXT)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant() OR is_employee()) THEN
    RAISE EXCEPTION 'Forbidden: active staff required';
  END IF;

  RETURN QUERY
  SELECT p.id, p.full_name, p.role::TEXT
  FROM profiles p
  WHERE p.role IN ('employee', 'accountant', 'admin')
    AND (p_rep_ids IS NULL OR p.id = ANY(p_rep_ids));
END;
$$;
