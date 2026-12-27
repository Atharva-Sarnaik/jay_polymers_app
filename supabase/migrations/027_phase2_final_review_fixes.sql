-- ============================================================
-- 027_phase2_final_review_fixes.sql
-- Jay Polymers — Phase 2 Final Independent Review Corrections
-- ============================================================

-- ── 1. A02 & A03: Fix Invitation Listing, Revocation, Reissue & Type Resolution ──

CREATE OR REPLACE FUNCTION list_dealer_invitations()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', di.id,
        'customer_id', di.customer_id,
        'customer_name', c.name,
        'invited_email', di.email,
        'status', CASE
          WHEN di.accepted_at IS NOT NULL THEN 'ACCEPTED'
          WHEN di.revoked_at IS NOT NULL THEN 'REVOKED'
          WHEN di.expires_at <= NOW() THEN 'EXPIRED'
          ELSE 'PENDING'
        END,
        'expires_at', di.expires_at,
        'accepted_by', di.accepted_by,
        'accepted_at', di.accepted_at,
        'revoked_at', di.revoked_at,
        'created_at', di.created_at
      )
      ORDER BY di.created_at DESC
    )
    FROM dealer_invitations di
    JOIN customers c ON c.id = di.customer_id
  ), '[]'::JSONB);
END;
$$;

CREATE OR REPLACE FUNCTION revoke_dealer_invitation(p_invitation_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_inv RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;

  SELECT id, accepted_at, revoked_at, expires_at
  INTO v_inv
  FROM dealer_invitations
  WHERE id = p_invitation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dealer invitation not found';
  END IF;
  IF v_inv.accepted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cannot revoke an already accepted dealer invitation';
  END IF;
  IF v_inv.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'Dealer invitation is already revoked';
  END IF;
  IF v_inv.expires_at <= NOW() THEN
    RAISE EXCEPTION 'Cannot revoke an already expired dealer invitation';
  END IF;

  UPDATE dealer_invitations
  SET revoked_at = NOW()
  WHERE id = p_invitation_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id)
  VALUES (auth.uid(), 'REVOKE_DEALER_INVITATION', 'dealer_invitations', p_invitation_id::TEXT);

  RETURN jsonb_build_object('revoked', TRUE, 'invitation_id', p_invitation_id);
END;
$$;

CREATE OR REPLACE FUNCTION list_staff_invitations()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', si.id,
        'invited_email', si.email,
        'full_name', si.full_name,
        'role', si.role,
        'status', CASE
          WHEN si.accepted_at IS NOT NULL THEN 'ACCEPTED'
          WHEN si.revoked_at IS NOT NULL THEN 'REVOKED'
          WHEN si.expires_at <= NOW() THEN 'EXPIRED'
          ELSE 'PENDING'
        END,
        'expires_at', si.expires_at,
        'accepted_by', si.accepted_by,
        'accepted_at', si.accepted_at,
        'revoked_at', si.revoked_at,
        'created_at', si.created_at
      )
      ORDER BY si.created_at DESC
    )
    FROM staff_invitations si
  ), '[]'::JSONB);
END;
$$;

CREATE OR REPLACE FUNCTION revoke_staff_invitation(p_invitation_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_inv RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;

  SELECT id, accepted_at, revoked_at, expires_at
  INTO v_inv
  FROM staff_invitations
  WHERE id = p_invitation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Staff invitation not found';
  END IF;
  IF v_inv.accepted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cannot revoke an already accepted staff invitation';
  END IF;
  IF v_inv.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'Staff invitation is already revoked';
  END IF;
  IF v_inv.expires_at <= NOW() THEN
    RAISE EXCEPTION 'Cannot revoke an already expired staff invitation';
  END IF;

  UPDATE staff_invitations
  SET revoked_at = NOW()
  WHERE id = p_invitation_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id)
  VALUES (auth.uid(), 'REVOKE_STAFF_INVITATION', 'staff_invitations', p_invitation_id::TEXT);

  RETURN jsonb_build_object('revoked', TRUE, 'invitation_id', p_invitation_id);
END;
$$;

-- Reissue invalidates prior unused PENDING invitations for the same target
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
  v_email TEXT := LOWER(TRIM(COALESCE(p_email, '')));
  v_raw   TEXT := REPLACE(gen_random_uuid()::TEXT || gen_random_uuid()::TEXT, '-', '');
  v_hash  TEXT := encode(sha256(convert_to(v_raw, 'UTF8')), 'hex');
  v_exp   TIMESTAMPTZ := NOW() + make_interval(hours => GREATEST(1, LEAST(COALESCE(p_expires_hours, 72), 720)));
  v_id    UUID;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;

  IF v_email = '' OR position('@' IN v_email) = 0 THEN
    RAISE EXCEPTION 'Valid invitation email is required';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM customers WHERE id = p_customer_id) THEN
    RAISE EXCEPTION 'Dealer not found';
  END IF;

  UPDATE dealer_invitations
  SET revoked_at = NOW()
  WHERE customer_id = p_customer_id
    AND LOWER(TRIM(email)) = v_email
    AND accepted_at IS NULL
    AND revoked_at IS NULL;

  INSERT INTO dealer_invitations (customer_id, email, token_hash, expires_at, created_by)
  VALUES (p_customer_id, v_email, v_hash, v_exp, auth.uid())
  RETURNING id INTO v_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (auth.uid(), 'CREATE_DEALER_INVITATION', 'dealer_invitations', v_id::TEXT, jsonb_build_object('customer_id', p_customer_id, 'email', v_email));

  RETURN jsonb_build_object('id', v_id, 'token', v_raw, 'expires_at', v_exp);
END;
$$;

CREATE OR REPLACE FUNCTION invite_staff_member(
  p_email         TEXT,
  p_full_name     TEXT,
  p_role          TEXT,
  p_expires_hours INT DEFAULT 72
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email TEXT := LOWER(TRIM(COALESCE(p_email, '')));
  v_name  TEXT := TRIM(COALESCE(p_full_name, ''));
  v_role  TEXT := LOWER(TRIM(COALESCE(p_role, '')));
  v_raw   TEXT := REPLACE(gen_random_uuid()::TEXT || gen_random_uuid()::TEXT, '-', '');
  v_hash  TEXT := encode(sha256(convert_to(v_raw, 'UTF8')), 'hex');
  v_exp   TIMESTAMPTZ := NOW() + make_interval(hours => GREATEST(1, LEAST(COALESCE(p_expires_hours, 72), 720)));
  v_id    UUID;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only administrators can invite staff';
  END IF;

  IF v_email = '' OR position('@' IN v_email) = 0 THEN
    RAISE EXCEPTION 'Valid staff email is required';
  END IF;
  IF v_name = '' THEN
    RAISE EXCEPTION 'Staff full name is required';
  END IF;
  IF v_role NOT IN ('admin', 'accountant', 'employee') THEN
    RAISE EXCEPTION 'Invalid staff role: %', p_role;
  END IF;

  UPDATE staff_invitations
  SET revoked_at = NOW()
  WHERE LOWER(TRIM(email)) = v_email
    AND accepted_at IS NULL
    AND revoked_at IS NULL;

  INSERT INTO staff_invitations (email, full_name, role, token_hash, expires_at, invited_by)
  VALUES (v_email, v_name, v_role, v_hash, v_exp, auth.uid())
  RETURNING id INTO v_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (auth.uid(), 'INVITE_STAFF', 'staff_invitations', v_id::TEXT, jsonb_build_object('email', v_email, 'role', v_role));

  RETURN jsonb_build_object('id', v_id, 'token', v_raw, 'expires_at', v_exp);
END;
$$;

CREATE OR REPLACE FUNCTION accept_invitation_by_token(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   UUID := auth.uid();
  v_tok   TEXT := TRIM(COALESCE(p_token, ''));
  v_hash  TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to accept an invitation';
  END IF;
  IF v_tok = '' THEN
    RAISE EXCEPTION 'Invitation token is required';
  END IF;

  v_hash := encode(sha256(convert_to(v_tok, 'UTF8')), 'hex');

  IF EXISTS (SELECT 1 FROM dealer_invitations WHERE token_hash = v_hash) THEN
    RETURN jsonb_build_object('kind', 'dealer') || accept_dealer_invitation(v_tok);
  ELSIF EXISTS (SELECT 1 FROM staff_invitations WHERE token_hash = v_hash) THEN
    RETURN jsonb_build_object('kind', 'staff') || accept_staff_invitation(v_tok);
  ELSE
    RAISE EXCEPTION 'Invalid invitation token';
  END IF;
END;
$$;

-- ── 2. A06: Dealer Reactivation Differentiating Dealer Suspension vs Revocation/Direct Disable ──

ALTER TABLE dealer_memberships
  ADD COLUMN IF NOT EXISTS suspended_by_dealer BOOLEAN NOT NULL DEFAULT FALSE;

CREATE OR REPLACE FUNCTION sync_customer_membership_on_customer_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.lifecycle_state = 'ACTIVE' AND OLD.lifecycle_state IS DISTINCT FROM 'ACTIVE' THEN
    UPDATE dealer_memberships
    SET
      lifecycle_state = 'ACTIVE',
      suspended_by_dealer = FALSE,
      approved_at = COALESCE(approved_at, NOW()),
      updated_at = NOW()
    WHERE customer_id = NEW.id
      AND (
        lifecycle_state = 'PENDING'
        OR (lifecycle_state = 'DISABLED' AND suspended_by_dealer = TRUE)
      );
  ELSIF NEW.lifecycle_state = 'DISABLED' AND OLD.lifecycle_state IS DISTINCT FROM 'DISABLED' THEN
    UPDATE dealer_memberships
    SET
      lifecycle_state = 'DISABLED',
      suspended_by_dealer = TRUE,
      updated_at = NOW()
    WHERE customer_id = NEW.id
      AND lifecycle_state = 'ACTIVE';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION review_legacy_customer(
  p_customer_id UUID,
  p_decision    TEXT,
  p_note        TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dec  TEXT := UPPER(TRIM(COALESCE(p_decision, '')));
  v_cust RECORD;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: administrator access required';
  END IF;
  IF v_dec NOT IN ('APPROVE', 'DISABLE') THEN
    RAISE EXCEPTION 'Invalid review decision: %', p_decision;
  END IF;

  SELECT id, lifecycle_state, review_required INTO v_cust
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;

  UPDATE customers
  SET
    lifecycle_state = CASE WHEN v_dec = 'APPROVE' THEN 'ACTIVE' ELSE 'DISABLED' END,
    is_active = (v_dec = 'APPROVE'),
    review_required = FALSE,
    updated_at = NOW()
  WHERE id = p_customer_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value, reason)
  VALUES (
    auth.uid(),
    'REVIEW_LEGACY_CUSTOMER',
    'customers',
    p_customer_id::TEXT,
    jsonb_build_object('lifecycle_state', v_cust.lifecycle_state, 'review_required', v_cust.review_required),
    jsonb_build_object('lifecycle_state', CASE WHEN v_dec = 'APPROVE' THEN 'ACTIVE' ELSE 'DISABLED' END, 'review_required', FALSE),
    NULLIF(TRIM(COALESCE(p_note, '')), '')
  );

  RETURN jsonb_build_object('customer_id', p_customer_id, 'decision', v_dec);
END;
$$;

-- ── 3. A01: Complete Payload Fingerprint Idempotency ──────────

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS payload_fingerprint TEXT NULL;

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
  v_uid         UUID := auth.uid();
  v_role        TEXT := get_my_role();
  v_name        TEXT := TRIM(COALESCE(p_name, ''));
  v_phone       TEXT := NULLIF(TRIM(COALESCE(p_phone, '')), '');
  v_gstin       TEXT := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_address     TEXT := NULLIF(TRIM(COALESCE(p_address, '')), '');
  v_clean_op    TEXT := NULLIF(TRIM(COALESCE(p_client_operation_id, '')), '');
  v_fingerprint TEXT;
  v_cust        RECORD;
  v_new_id      UUID;
  v_state       TEXT := 'ACTIVE';
BEGIN
  IF v_uid IS NULL OR NOT is_active_user() OR v_role NOT IN ('employee', 'admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: active staff role required';
  END IF;

  IF p_credit_limit IS NOT NULL AND p_credit_limit < 0 THEN
    RAISE EXCEPTION 'Credit limit cannot be negative';
  END IF;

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
      IF NOT EXISTS (
        SELECT 1 FROM employee_customer_assignments
        WHERE employee_id = v_uid AND customer_id = v_cust.id
      ) THEN
        RAISE EXCEPTION 'Forbidden: you are not assigned to dealer %', v_cust.name;
      END IF;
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

  v_fingerprint := encode(
    sha256(convert_to(
      LOWER(v_name) || '|' ||
      COALESCE(v_phone, '') || '|' ||
      COALESCE(v_gstin, '') || '|' ||
      COALESCE(v_address, '') || '|' ||
      COALESCE(p_credit_limit::TEXT, ''),
      'UTF8'
    )),
    'hex'
  );

  IF v_clean_op IS NOT NULL THEN
    SELECT id, name, lifecycle_state, created_by_employee_id, payload_fingerprint
    INTO v_cust
    FROM customers
    WHERE client_operation_id = v_clean_op
    LIMIT 1;
    IF FOUND THEN
      IF v_cust.created_by_employee_id IS DISTINCT FROM v_uid AND v_role NOT IN ('admin', 'accountant') THEN
        RAISE EXCEPTION 'Conflicting operation ID: owned by another actor';
      END IF;
      IF v_cust.payload_fingerprint IS DISTINCT FROM v_fingerprint THEN
        RAISE EXCEPTION 'Conflicting retry payload for operation ID %', v_clean_op;
      END IF;
      RETURN jsonb_build_object(
        'customer_id', v_cust.id,
        'name', v_cust.name,
        'lifecycle_state', v_cust.lifecycle_state,
        'deduplicated', TRUE
      );
    END IF;
  END IF;

  IF v_role = 'employee' THEN
    v_state := 'PENDING';
  END IF;

  BEGIN
    INSERT INTO customers (
      name,
      phone,
      gstin,
      address,
      tally_ledger_name,
      credit_limit,
      is_unlimited_credit,
      is_active,
      lifecycle_state,
      created_by_employee_id,
      client_operation_id,
      payload_fingerprint
    )
    VALUES (
      v_name,
      v_phone,
      v_gstin,
      v_address,
      CASE WHEN v_role = 'employee' THEN NULL ELSE NULLIF(TRIM(COALESCE(p_tally_ledger_name, '')), '') END,
      COALESCE(p_credit_limit, 0),
      (p_credit_limit IS NULL OR p_credit_limit <= 0),
      (v_state = 'ACTIVE'),
      v_state,
      v_uid,
      v_clean_op,
      v_fingerprint
    )
    RETURNING id INTO v_new_id;
  EXCEPTION
    WHEN unique_violation THEN
      IF v_clean_op IS NOT NULL THEN
        SELECT id, name, lifecycle_state, created_by_employee_id, payload_fingerprint
        INTO v_cust
        FROM customers
        WHERE client_operation_id = v_clean_op
        LIMIT 1;
        IF FOUND THEN
          IF v_cust.created_by_employee_id IS DISTINCT FROM v_uid AND v_role NOT IN ('admin', 'accountant') THEN
            RAISE EXCEPTION 'Conflicting operation ID: owned by another actor';
          END IF;
          IF v_cust.payload_fingerprint IS DISTINCT FROM v_fingerprint THEN
            RAISE EXCEPTION 'Conflicting retry payload for operation ID %', v_clean_op;
          END IF;
          RETURN jsonb_build_object(
            'customer_id', v_cust.id,
            'name', v_cust.name,
            'lifecycle_state', v_cust.lifecycle_state,
            'deduplicated', TRUE
          );
        END IF;
      END IF;
      RAISE;
  END;

  IF v_role = 'employee' THEN
    INSERT INTO employee_customer_assignments (employee_id, customer_id)
    VALUES (v_uid, v_new_id)
    ON CONFLICT DO NOTHING;
  END IF;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid,
    'CREATE_DEALER',
    'customers',
    v_new_id::TEXT,
    jsonb_build_object('name', v_name, 'lifecycle_state', v_state, 'client_operation_id', v_clean_op)
  );

  RETURN jsonb_build_object(
    'customer_id', v_new_id,
    'name', v_name,
    'lifecycle_state', v_state,
    'deduplicated', FALSE
  );
END;
$$;

-- ── 4. A10: Explicit Unlimited vs Zero Credit Representation ──

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS is_unlimited_credit BOOLEAN NOT NULL DEFAULT TRUE;

UPDATE customers
SET is_unlimited_credit = (credit_limit IS NULL OR credit_limit <= 0);

ALTER TABLE customers DROP CONSTRAINT IF EXISTS customers_credit_mode_check;
ALTER TABLE customers ADD CONSTRAINT customers_credit_mode_check
  CHECK (
    (is_unlimited_credit = TRUE AND COALESCE(credit_limit, 0) = 0)
    OR (is_unlimited_credit = FALSE AND credit_limit IS NOT NULL AND credit_limit >= 0)
  );

-- Update submit_order_atomic to enforce explicit zero credit when is_unlimited_credit = FALSE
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
  ELSIF v_role = 'employee' THEN
    IF NOT EXISTS (
      SELECT 1 FROM employee_customer_assignments
      WHERE employee_id = v_uid AND customer_id = p_customer_id
    ) THEN
      RAISE EXCEPTION 'Forbidden: employee is not assigned to this dealer';
    END IF;
  ELSIF v_role NOT IN ('admin', 'accountant') THEN
    RAISE EXCEPTION 'Forbidden: role % cannot submit orders', v_role;
  END IF;

  SELECT id, name, is_active, lifecycle_state, credit_limit, is_unlimited_credit
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF v_customer.lifecycle_state <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Customer % is not active (state: %)', v_customer.name, v_customer.lifecycle_state;
  END IF;

  IF v_clean_draft_id IS NOT NULL THEN
    SELECT jsonb_agg(
      jsonb_build_object('variant_id', (elem ->> 'variant_id')::UUID, 'qty', (elem ->> 'qty')::INT)
      ORDER BY (elem ->> 'variant_id')::UUID
    )
    INTO v_requested_items
    FROM jsonb_array_elements(p_items) AS elem;

    SELECT id, customer_id, employee_id, status
    INTO v_existing
    FROM orders
    WHERE local_draft_id = v_clean_draft_id
    LIMIT 1;

    IF FOUND THEN
      v_owner_matches := CASE
        WHEN v_role = 'customer' THEN has_active_dealer_access(v_existing.customer_id) AND v_existing.employee_id IS NULL
        ELSE v_existing.employee_id IS NOT DISTINCT FROM v_uid
      END;

      IF NOT v_owner_matches THEN
        RAISE EXCEPTION 'Conflicting offline draft %: belongs to another user or dealer', v_clean_draft_id;
      END IF;
      IF v_existing.customer_id <> p_customer_id THEN
        RAISE EXCEPTION 'Conflicting offline draft %: was created for a different customer', v_clean_draft_id;
      END IF;

      SELECT jsonb_agg(
        jsonb_build_object('variant_id', oli.variant_id, 'qty', oli.qty)
        ORDER BY oli.variant_id
      )
      INTO v_existing_items
      FROM order_line_items oli
      WHERE oli.order_id = v_existing.id;

      IF v_existing_items IS DISTINCT FROM v_requested_items THEN
        RAISE EXCEPTION 'Conflicting offline draft %: already exists with different line items', v_clean_draft_id;
      END IF;

      RETURN jsonb_build_object(
        'order_id', v_existing.id,
        'status', v_existing.status,
        'deduplicated', TRUE
      );
    END IF;
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_variant_id := (v_item ->> 'variant_id')::UUID;
    v_qty := (v_item ->> 'qty')::INT;
    IF v_variant_id IS NULL OR v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid item variant_id or quantity';
    END IF;

    SELECT id, name, mrp, std_pkg_qty, is_active, gst_rate_pct
    INTO v_variant
    FROM variants
    WHERE id = v_variant_id;

    IF NOT FOUND OR NOT v_variant.is_active THEN
      RAISE EXCEPTION 'Variant % is missing or inactive', v_variant_id;
    END IF;

    IF v_enforce_pkg AND v_variant.std_pkg_qty > 0 AND (v_qty % v_variant.std_pkg_qty) <> 0 THEN
      RAISE EXCEPTION 'Quantity % for % must be a multiple of standard packing %', v_qty, v_variant.name, v_variant.std_pkg_qty;
    END IF;

    SELECT COALESCE(d.rate_pct, 0) INTO v_std_disc
    FROM discount_rate_history d
    WHERE d.variant_id = v_variant_id
    ORDER BY d.effective_from DESC
    LIMIT 1;
    v_std_disc := COALESCE(v_std_disc, 0);

    v_gst_pct := COALESCE(v_variant.gst_rate_pct, v_default_gst);
    v_cart_total := v_cart_total + ROUND(
      (v_variant.mrp * (1 - v_std_disc / 100.0) * v_qty * (1 + v_gst_pct / 100.0))::NUMERIC,
      2
    );
    v_item_count := v_item_count + 1;
  END LOOP;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'Order must contain at least one valid item';
  END IF;

  IF v_enforce_credit AND NOT COALESCE(v_customer.is_unlimited_credit, FALSE) THEN
    SELECT COALESCE(SUM(
      (SELECT COALESCE(SUM(
        oli.mrp_snapshot * (1 - oli.std_discount_rate_snapshot / 100.0)
        * (1 - COALESCE(oli.additional_discount_rate, 0) / 100.0)
        * oli.qty * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
        * (1 + COALESCE(vv.gst_rate_pct, v_default_gst) / 100.0)
      ), 0)
      FROM order_line_items oli
      LEFT JOIN variants vv ON vv.id = oli.variant_id
      WHERE oli.order_id = o.id) - COALESCE(o.paid_amount, 0)
    ), 0)
    INTO v_outstanding
    FROM orders o
    WHERE o.customer_id = p_customer_id
      AND o.status IN ('SUBMITTED', 'CHIT_GENERATED', 'DISCOUNTED', 'INVOICED', 'SENT_TO_CUSTOMER')
      AND o.payment_status <> 'PAID';

    IF (v_outstanding + v_cart_total) > COALESCE(v_customer.credit_limit, 0) THEN
      RAISE EXCEPTION 'Credit limit exceeded: outstanding (%) + order (%) > limit (%)',
        ROUND(v_outstanding, 2), ROUND(v_cart_total, 2), COALESCE(v_customer.credit_limit, 0);
    END IF;
  END IF;

  INSERT INTO orders (
    customer_id,
    employee_id,
    status,
    local_draft_id,
    notes
  )
  VALUES (
    p_customer_id,
    CASE WHEN v_role = 'customer' THEN NULL ELSE v_uid END,
    'SUBMITTED',
    v_clean_draft_id,
    NULLIF(TRIM(COALESCE(p_notes, '')), '')
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_variant_id := (v_item ->> 'variant_id')::UUID;
    v_qty := (v_item ->> 'qty')::INT;

    SELECT mrp INTO v_variant FROM variants WHERE id = v_variant_id;
    SELECT COALESCE(d.rate_pct, 0) INTO v_std_disc
    FROM discount_rate_history d
    WHERE d.variant_id = v_variant_id
    ORDER BY d.effective_from DESC
    LIMIT 1;
    v_std_disc := COALESCE(v_std_disc, 0);

    INSERT INTO order_line_items (
      order_id,
      variant_id,
      qty,
      mrp_snapshot,
      std_discount_rate_snapshot
    )
    VALUES (
      v_order_id,
      v_variant_id,
      v_qty,
      v_variant.mrp,
      v_std_disc
    );
  END LOOP;

  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'status', 'SUBMITTED',
    'deduplicated', FALSE
  );
END;
$$;

-- ── 5. T06: Mandatory Config Version & Company on All Tally Mapping & Stock RPCs ──

DROP FUNCTION IF EXISTS map_customer_tally_ledger(UUID, TEXT, TEXT, BIGINT, TEXT);
CREATE OR REPLACE FUNCTION map_customer_tally_ledger(
  p_customer_id             UUID,
  p_ledger_name             TEXT,
  p_expected_config_version BIGINT,
  p_expected_company_name   TEXT,
  p_guid                    TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ledger TEXT := TRIM(COALESCE(p_ledger_name, ''));
  v_comp   TEXT := TRIM(COALESCE(p_expected_company_name, ''));
  v_guid   TEXT := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cfg    RECORD;
  v_cnt    INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;
  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;
  IF v_comp = '' THEN
    RAISE EXCEPTION 'Expected company_name is required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name INTO v_cfg FROM tally_config LIMIT 1 FOR SHARE;
  IF NOT v_cfg.is_enabled OR v_cfg.issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Tally mapping blocked: issuer mode is %', v_cfg.issuer_mode;
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version (expected %, current %)', p_expected_config_version, v_cfg.config_version;
  END IF;
  IF TRIM(COALESCE(v_cfg.company_name, '')) = '' OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)', p_expected_company_name, v_cfg.company_name;
  END IF;

  IF v_ledger = '' THEN
    RAISE EXCEPTION 'Tally ledger name cannot be empty';
  END IF;

  UPDATE customers
  SET
    tally_ledger_name = v_ledger,
    tally_guid        = COALESCE(v_guid, tally_guid),
    tally_synced_at   = NOW(),
    updated_at        = NOW()
  WHERE id = p_customer_id;

  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  IF v_cnt = 0 THEN
    RAISE EXCEPTION 'Customer % not found; 0 rows updated', p_customer_id;
  END IF;

  RETURN jsonb_build_object(
    'updated_count', v_cnt,
    'customer_id', p_customer_id,
    'tally_ledger_name', v_ledger
  );
END;
$$;

DROP FUNCTION IF EXISTS map_variant_tally_stock_item(UUID, TEXT, TEXT, BIGINT, TEXT);
CREATE OR REPLACE FUNCTION map_variant_tally_stock_item(
  p_variant_id              UUID,
  p_stock_item_name         TEXT,
  p_expected_config_version BIGINT,
  p_expected_company_name   TEXT,
  p_guid                    TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_item TEXT := TRIM(COALESCE(p_stock_item_name, ''));
  v_comp TEXT := TRIM(COALESCE(p_expected_company_name, ''));
  v_guid TEXT := NULLIF(TRIM(COALESCE(p_guid, '')), '');
  v_cfg  RECORD;
  v_cnt  INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;
  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;
  IF v_comp = '' THEN
    RAISE EXCEPTION 'Expected company_name is required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name INTO v_cfg FROM tally_config LIMIT 1 FOR SHARE;
  IF NOT v_cfg.is_enabled OR v_cfg.issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Tally mapping blocked: issuer mode is %', v_cfg.issuer_mode;
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version (expected %, current %)', p_expected_config_version, v_cfg.config_version;
  END IF;
  IF TRIM(COALESCE(v_cfg.company_name, '')) = '' OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)', p_expected_company_name, v_cfg.company_name;
  END IF;

  IF v_item = '' THEN
    RAISE EXCEPTION 'Tally stock item name cannot be empty';
  END IF;

  UPDATE variants
  SET
    tally_stock_item_name = v_item,
    tally_guid            = COALESCE(v_guid, tally_guid)
  WHERE id = p_variant_id;

  GET DIAGNOSTICS v_cnt = ROW_COUNT;
  IF v_cnt = 0 THEN
    RAISE EXCEPTION 'Variant % not found; 0 rows updated', p_variant_id;
  END IF;

  RETURN jsonb_build_object(
    'updated_count', v_cnt,
    'variant_id', p_variant_id,
    'tally_stock_item_name', v_item
  );
END;
$$;

DROP FUNCTION IF EXISTS sync_variant_stock_quantities(JSONB, BIGINT, TEXT);
CREATE OR REPLACE FUNCTION sync_variant_stock_quantities(
  p_updates                 JSONB,
  p_expected_config_version BIGINT,
  p_expected_company_name   TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_comp      TEXT := TRIM(COALESCE(p_expected_company_name, ''));
  v_cfg       RECORD;
  v_cnt       INT := 0;
  v_item      JSONB;
  v_vid       UUID;
  v_qty       NUMERIC;
  v_row_cnt   INT := 0;
  v_updated   INT := 0;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: active admin or accountant required';
  END IF;
  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;
  IF v_comp = '' THEN
    RAISE EXCEPTION 'Expected company_name is required';
  END IF;

  SELECT COUNT(*)::INT INTO v_cnt FROM tally_config;
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'Tally configuration is missing or ambiguous';
  END IF;
  SELECT issuer_mode, is_enabled, config_version, company_name INTO v_cfg FROM tally_config LIMIT 1 FOR SHARE;
  IF NOT v_cfg.is_enabled OR v_cfg.issuer_mode <> 'TALLY' THEN
    RAISE EXCEPTION 'Tally stock sync blocked: issuer mode is %', v_cfg.issuer_mode;
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration version (expected %, current %)', p_expected_config_version, v_cfg.config_version;
  END IF;
  IF TRIM(COALESCE(v_cfg.company_name, '')) = '' OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
    RAISE EXCEPTION 'Wrong Tally company (expected %, configured %)', p_expected_company_name, v_cfg.company_name;
  END IF;

  IF p_updates IS NULL OR jsonb_typeof(p_updates) <> 'array' THEN
    RAISE EXCEPTION 'Updates payload must be a JSON array';
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_updates) LOOP
    v_vid := (v_item ->> 'variant_id')::UUID;
    v_qty := (v_item ->> 'stock_qty')::NUMERIC;
    IF v_vid IS NULL OR v_qty IS NULL OR v_qty < 0 THEN
      RAISE EXCEPTION 'Invalid stock sync entry: %', v_item;
    END IF;

    UPDATE variants
    SET
      tally_stock_qty = v_qty,
      tally_synced_at = NOW()
    WHERE id = v_vid;

    GET DIAGNOSTICS v_row_cnt = ROW_COUNT;
    IF v_row_cnt = 0 THEN
      RAISE EXCEPTION 'Variant % not found during stock sync', v_vid;
    END IF;
    v_updated := v_updated + v_row_cnt;
  END LOOP;

  RETURN jsonb_build_object('updated_count', v_updated);
END;
$$;

-- ── 6. A12: Consistent Approval Counts (total_pending + same admin/accountant policy) ──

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
  WHERE lifecycle_state = 'PENDING' AND COALESCE(review_required, FALSE) = FALSE;

  IF is_admin() THEN
    SELECT COUNT(*)::INT INTO v_pending_staff
    FROM profiles
    WHERE lifecycle_state = 'PENDING';
  END IF;

  RETURN jsonb_build_object(
    'pending_customers', v_pending_customers,
    'pending_staff', v_pending_staff,
    'total_pending', v_pending_customers + v_pending_staff
  );
END;
$$;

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
    COUNT(*) FILTER (WHERE lifecycle_state = 'ACTIVE')::INT,
    COUNT(*) FILTER (WHERE lifecycle_state = 'PENDING' AND COALESCE(review_required, FALSE) = FALSE)::INT
  INTO v_active_customers, v_pending_approvals
  FROM customers;

  IF is_admin() THEN
    v_pending_approvals := v_pending_approvals + (
      SELECT COUNT(*)::INT FROM profiles WHERE lifecycle_state = 'PENDING'
    );
  END IF;

  SELECT COALESCE(jsonb_agg(row_to_json(r)), '[]'::JSONB)
  INTO v_recent_orders
  FROM (
    SELECT
      o.id,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      o.status::TEXT AS status,
      o.payment_status,
      o.created_at,
      COALESCE((SELECT SUM(qty) FROM order_line_items WHERE order_id = o.id), 0)::INT AS item_count,
      COALESCE((
        SELECT SUM(
          li.mrp_snapshot
          * (1 - li.std_discount_rate_snapshot / 100.0)
          * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0)
          * li.qty
          * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
          * (1 + COALESCE(v.gst_rate_pct, 18.0) / 100.0)
        )
        FROM order_line_items li
        LEFT JOIN variants v ON v.id = li.variant_id
        WHERE li.order_id = o.id
      ), 0)::NUMERIC(14,2) AS amount
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    WHERE o.status <> 'DRAFT'
    ORDER BY o.created_at DESC
    LIMIT 10
  ) r;

  RETURN jsonb_build_object(
    'pending_orders', v_submitted_count + v_chit_count + v_discounted_count,
    'submitted_count', v_submitted_count,
    'chit_count', v_chit_count,
    'discounted_count', v_discounted_count,
    'invoiced_orders', v_invoiced_orders,
    'unpaid_invoices', v_unpaid_invoices,
    'active_customers', v_active_customers,
    'pending_approvals', v_pending_approvals,
    'total_invoiced_revenue', v_total_revenue,
    'recent_orders', v_recent_orders
  );
END;
$$;

-- ── 7. A04/A11: Retire Unversioned set_tally_issuer_mode ──────

DROP FUNCTION IF EXISTS set_tally_issuer_mode(TEXT);
CREATE OR REPLACE FUNCTION set_tally_issuer_mode(
  p_mode                    TEXT,
  p_expected_config_version BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_mode TEXT := UPPER(TRIM(COALESCE(p_mode, '')));
  v_cfg  RECORD;
  v_prev JSONB;
  v_next JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: only administrators can modify Tally issuer mode';
  END IF;
  IF p_expected_config_version IS NULL THEN
    RAISE EXCEPTION 'Expected config_version is required';
  END IF;
  IF v_mode NOT IN ('TALLY', 'STANDALONE', 'DISABLED', 'MAINTENANCE') THEN
    RAISE EXCEPTION 'Invalid issuer mode: %', p_mode;
  END IF;

  SELECT * INTO v_cfg FROM tally_config LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tally configuration not found';
  END IF;
  IF v_cfg.config_version <> p_expected_config_version THEN
    RAISE EXCEPTION 'Stale Tally configuration conflict (expected version %, current version %)',
      p_expected_config_version, v_cfg.config_version;
  END IF;
  IF v_mode = 'TALLY' AND TRIM(COALESCE(v_cfg.company_name, '')) = '' THEN
    RAISE EXCEPTION 'Company name is required before enabling TALLY mode';
  END IF;

  v_prev := to_jsonb(v_cfg);
  PERFORM set_config('app.trusted_tally_config_write', '1', TRUE);

  UPDATE tally_config
  SET
    issuer_mode = v_mode,
    is_enabled  = (v_mode = 'TALLY'),
    standalone_authorized_by = CASE WHEN v_mode = 'STANDALONE' THEN auth.uid() ELSE NULL END,
    standalone_authorized_at = CASE WHEN v_mode = 'STANDALONE' THEN NOW() ELSE NULL END
  WHERE id = v_cfg.id;

  SELECT to_jsonb(t) INTO v_next FROM tally_config t WHERE t.id = v_cfg.id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value)
  VALUES (auth.uid(), 'SET_TALLY_ISSUER_MODE', 'tally_config', v_cfg.id::TEXT, v_prev, v_next);

  RETURN jsonb_build_object('issuer_mode', v_mode, 'config_version', (v_next ->> 'config_version')::BIGINT);
END;
$$;
