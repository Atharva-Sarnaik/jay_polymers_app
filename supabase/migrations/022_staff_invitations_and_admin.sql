-- ============================================================
-- 022_staff_invitations_and_admin.sql
-- Jay Polymers — Phase 2: A03 (Staff Onboarding, Invitations, Last-Admin & Audit)
-- ============================================================

-- ── 1. Immutable Audit Log Table ──────────────────────────────

CREATE TABLE IF NOT EXISTS audit_logs (
  id             UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  actor_id       UUID NULL,
  operation      TEXT NOT NULL,
  entity_type    TEXT NOT NULL,
  entity_id      TEXT NULL,
  previous_value JSONB NULL,
  new_value      JSONB NULL,
  reason         TEXT NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE audit_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "audit_logs_select_admin" ON audit_logs;
CREATE POLICY "audit_logs_select_admin" ON audit_logs FOR SELECT
  USING (is_active_user() AND is_admin());

-- Prevent any client UPDATE or DELETE on audit_logs
REVOKE UPDATE, DELETE ON audit_logs FROM PUBLIC, anon, authenticated;

-- ── 2. Staff Invitations ──────────────────────────────────────

CREATE TABLE IF NOT EXISTS staff_invitations (
  id          UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  email       TEXT NOT NULL,
  full_name   TEXT NOT NULL,
  role        TEXT NOT NULL CHECK (role IN ('admin', 'accountant', 'employee')),
  token_hash  TEXT NOT NULL UNIQUE,
  expires_at  TIMESTAMPTZ NOT NULL,
  accepted_at TIMESTAMPTZ NULL,
  accepted_by UUID NULL,
  revoked_at  TIMESTAMPTZ NULL,
  invited_by  UUID NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE staff_invitations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "staff_invitations_admin" ON staff_invitations;
CREATE POLICY "staff_invitations_admin" ON staff_invitations FOR ALL
  USING (is_active_user() AND is_admin())
  WITH CHECK (is_active_user() AND is_admin());

-- ── 3. Concurrent-Safe Last Active Admin Protection ───────────

CREATE OR REPLACE FUNCTION guard_last_active_admin()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_remaining_admins INT := 0;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.role = 'admin' AND OLD.lifecycle_state = 'ACTIVE' THEN
      PERFORM pg_advisory_xact_lock(hashtext('jay_polymers_admin_guard'));
      SELECT COUNT(*)::INT INTO v_remaining_admins
      FROM profiles
      WHERE role = 'admin' AND lifecycle_state = 'ACTIVE' AND id <> OLD.id;
      IF v_remaining_admins < 1 THEN
        RAISE EXCEPTION 'Cannot delete the last active administrator';
      END IF;
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF OLD.role = 'admin' AND OLD.lifecycle_state = 'ACTIVE'
       AND (NEW.role <> 'admin' OR NEW.lifecycle_state <> 'ACTIVE') THEN
      PERFORM pg_advisory_xact_lock(hashtext('jay_polymers_admin_guard'));
      SELECT COUNT(*)::INT INTO v_remaining_admins
      FROM profiles
      WHERE role = 'admin' AND lifecycle_state = 'ACTIVE' AND id <> OLD.id;
      IF v_remaining_admins < 1 THEN
        RAISE EXCEPTION 'Cannot demote or deactivate the last active administrator';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_last_active_admin ON profiles;
CREATE TRIGGER trg_guard_last_active_admin
  BEFORE UPDATE OR DELETE ON profiles
  FOR EACH ROW
  EXECUTE FUNCTION guard_last_active_admin();

-- ── 4. Controlled First-Admin Bootstrap & Staff Management RPCs ──

CREATE OR REPLACE FUNCTION bootstrap_first_admin(
  p_user_id   UUID,
  p_full_name TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_count INT := 0;
  v_name        TEXT := TRIM(COALESCE(p_full_name, ''));
BEGIN
  IF COALESCE(current_setting('role', true), 'none') IN ('authenticated', 'anon') THEN
    RAISE EXCEPTION 'Forbidden: bootstrap_first_admin must be executed via trusted backend';
  END IF;

  IF v_name = '' THEN
    RAISE EXCEPTION 'Administrator full name is required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('jay_polymers_admin_guard'));

  SELECT COUNT(*)::INT INTO v_admin_count
  FROM profiles
  WHERE role = 'admin' AND lifecycle_state = 'ACTIVE';

  IF v_admin_count > 0 THEN
    RAISE EXCEPTION 'Bootstrap rejected: an active administrator already exists';
  END IF;

  INSERT INTO profiles (id, full_name, role, is_active, lifecycle_state)
  VALUES (p_user_id, v_name, 'admin', TRUE, 'ACTIVE')
  ON CONFLICT (id) DO UPDATE
  SET full_name = v_name, role = 'admin', is_active = TRUE, lifecycle_state = 'ACTIVE', updated_at = NOW();

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (p_user_id, 'BOOTSTRAP_FIRST_ADMIN', 'profiles', p_user_id::TEXT, jsonb_build_object('role', 'admin', 'lifecycle_state', 'ACTIVE'));

  RETURN jsonb_build_object('bootstrapped', TRUE, 'admin_id', p_user_id);
END;
$$;

REVOKE ALL ON FUNCTION bootstrap_first_admin(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION bootstrap_first_admin(UUID, TEXT) TO service_role;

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
  v_email      TEXT := LOWER(TRIM(COALESCE(p_email, '')));
  v_name       TEXT := TRIM(COALESCE(p_full_name, ''));
  v_role       TEXT := LOWER(TRIM(COALESCE(p_role, '')));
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

  IF v_name = '' THEN
    RAISE EXCEPTION 'Staff full name is required';
  END IF;

  IF v_role NOT IN ('admin', 'accountant', 'employee') THEN
    RAISE EXCEPTION 'Invalid staff role: %', p_role;
  END IF;

  UPDATE staff_invitations
  SET revoked_at = NOW()
  WHERE email = v_email AND accepted_at IS NULL AND revoked_at IS NULL;

  INSERT INTO staff_invitations (email, full_name, role, token_hash, expires_at, invited_by)
  VALUES (
    v_email,
    v_name,
    v_role,
    v_token_hash,
    NOW() + make_interval(hours => GREATEST(1, LEAST(720, COALESCE(p_expires_hours, 72)))),
    auth.uid()
  )
  RETURNING id INTO v_inv_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (auth.uid(), 'INVITE_STAFF', 'staff_invitations', v_inv_id::TEXT, jsonb_build_object('email', v_email, 'role', v_role));

  RETURN jsonb_build_object('invitation_id', v_inv_id, 'token', v_raw_token, 'email', v_email, 'role', v_role);
END;
$$;

CREATE OR REPLACE FUNCTION accept_staff_invitation(p_token TEXT)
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
    RAISE EXCEPTION 'Authentication required to accept staff invitation';
  END IF;

  SELECT LOWER(email) INTO v_user_email FROM auth.users WHERE id = v_uid;
  IF v_user_email IS NULL THEN
    RAISE EXCEPTION 'Authenticated user record not found';
  END IF;

  SELECT * INTO v_inv FROM staff_invitations WHERE token_hash = v_token_hash FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid staff invitation token';
  END IF;
  IF v_inv.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'Staff invitation has been revoked';
  END IF;
  IF v_inv.accepted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Staff invitation has already been used';
  END IF;
  IF v_inv.expires_at < NOW() THEN
    RAISE EXCEPTION 'Staff invitation has expired';
  END IF;
  IF LOWER(v_inv.email) <> v_user_email THEN
    RAISE EXCEPTION 'Invitation email does not match authenticated account';
  END IF;

  UPDATE staff_invitations SET accepted_at = NOW(), accepted_by = v_uid WHERE id = v_inv.id;

  INSERT INTO profiles (id, full_name, role, is_active, lifecycle_state)
  VALUES (v_uid, v_inv.full_name, v_inv.role::app_role, TRUE, 'ACTIVE')
  ON CONFLICT (id) DO UPDATE
  SET full_name = v_inv.full_name, role = v_inv.role::app_role, is_active = TRUE, lifecycle_state = 'ACTIVE', updated_at = NOW();

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (v_uid, 'ACCEPT_STAFF_INVITATION', 'profiles', v_uid::TEXT, jsonb_build_object('role', v_inv.role, 'lifecycle_state', 'ACTIVE'));

  RETURN jsonb_build_object('role', v_inv.role, 'lifecycle_state', 'ACTIVE');
END;
$$;

CREATE OR REPLACE FUNCTION manage_staff_account(
  p_target_user_id UUID,
  p_action         TEXT,
  p_new_role       TEXT DEFAULT NULL,
  p_reason         TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_action TEXT := UPPER(TRIM(COALESCE(p_action, '')));
  v_target RECORD;
  v_role   TEXT := LOWER(TRIM(COALESCE(p_new_role, '')));
  v_prev   JSONB;
  v_next   JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() OR NOT is_admin() THEN
    RAISE EXCEPTION 'Forbidden: active admin required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('jay_polymers_admin_guard'));

  SELECT * INTO v_target FROM profiles WHERE id = p_target_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Staff profile not found';
  END IF;

  v_prev := jsonb_build_object('role', v_target.role::TEXT, 'lifecycle_state', v_target.lifecycle_state);

  IF v_action = 'APPROVE' OR v_action = 'REACTIVATE' THEN
    UPDATE profiles SET lifecycle_state = 'ACTIVE', is_active = TRUE, updated_at = NOW() WHERE id = p_target_user_id;
  ELSIF v_action = 'DISABLE' OR v_action = 'REVOKE' THEN
    UPDATE profiles SET lifecycle_state = 'DISABLED', is_active = FALSE, updated_at = NOW() WHERE id = p_target_user_id;
  ELSIF v_action IN ('PROMOTE', 'DEMOTE', 'SET_ROLE') THEN
    IF v_role NOT IN ('admin', 'accountant', 'employee') THEN
      RAISE EXCEPTION 'Invalid staff role: %', p_new_role;
    END IF;
    UPDATE profiles SET role = v_role::app_role, updated_at = NOW() WHERE id = p_target_user_id;
  ELSE
    RAISE EXCEPTION 'Unsupported staff action: %', p_action;
  END IF;

  SELECT jsonb_build_object('role', role::TEXT, 'lifecycle_state', lifecycle_state) INTO v_next FROM profiles WHERE id = p_target_user_id;

  INSERT INTO audit_logs (actor_id, operation, entity_type, entity_id, previous_value, new_value, reason)
  VALUES (auth.uid(), 'STAFF_' || v_action, 'profiles', p_target_user_id::TEXT, v_prev, v_next, NULLIF(TRIM(COALESCE(p_reason, '')), ''));

  RETURN v_next;
END;
$$;
