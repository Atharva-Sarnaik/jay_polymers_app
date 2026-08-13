-- ============================================================
-- 003_auth_triggers.sql
-- Jay Polymers — Auth triggers + JWT custom claims
-- ============================================================

-- ── 1. Create profile on signup ───────────────────────────────
-- When admin creates an employee/accountant via Supabase Auth invite,
-- raw_user_meta_data should contain { "role": "employee" | "accountant" | "admin", "full_name": "..." }

CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_app_role TEXT;
  v_name     TEXT;
  v_phone    TEXT;
BEGIN
  v_app_role := COALESCE(NEW.raw_user_meta_data ->> 'app_role', NEW.raw_user_meta_data ->> 'role', 'employee');
  v_name     := COALESCE(NEW.raw_user_meta_data ->> 'full_name', NEW.email, '');
  v_phone    := NEW.raw_user_meta_data ->> 'phone';

  IF v_app_role = 'customer' THEN
    INSERT INTO customers (id, name, email, phone, is_active)
    VALUES (NEW.id, v_name, NEW.email, v_phone, false)
    ON CONFLICT (id) DO UPDATE
      SET name = EXCLUDED.name,
          email = EXCLUDED.email,
          phone = EXCLUDED.phone;
  ELSE
    INSERT INTO profiles (id, full_name, role)
    VALUES (NEW.id, v_name, v_app_role::app_role)
    ON CONFLICT (id) DO UPDATE
      SET full_name = EXCLUDED.full_name,
          role = EXCLUDED.role;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION handle_new_user();

-- ── 2. Inject app_role into JWT custom claims ─────────────────
-- Supabase calls this hook during token creation.
-- Enable under: Project Settings → Auth → Hooks → Custom Access Token

CREATE OR REPLACE FUNCTION custom_access_token_hook(event JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  claims    JSONB;
  v_role    TEXT;
BEGIN
  -- Fetch role from profiles
  SELECT role::TEXT INTO v_role
  FROM profiles
  WHERE id = (event -> 'claims' ->> 'sub')::UUID;
  
  IF v_role IS NULL THEN
    SELECT 'customer' INTO v_role
    FROM customers
    WHERE id = (event -> 'claims' ->> 'sub')::UUID;
  END IF;

  claims := event -> 'claims';

  IF v_role IS NOT NULL THEN
    claims := jsonb_set(claims, '{app_role}', to_jsonb(v_role));
  END IF;

  RETURN jsonb_set(event, '{claims}', claims);
END;
$$;

-- Grant execute to supabase_auth_admin so the hook can call this function
GRANT EXECUTE ON FUNCTION custom_access_token_hook TO supabase_auth_admin;

-- ── 3. Storage bucket setup ───────────────────────────────────
-- Buckets created here; policies set in 004_storage_buckets.sql

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('series-images', 'series-images', TRUE,  5242880, ARRAY['image/jpeg','image/png','image/webp']),
  ('brand-logos',   'brand-logos',   TRUE,  2097152, ARRAY['image/jpeg','image/png','image/webp']),
  ('chits',         'chits',         FALSE, 10485760, ARRAY['application/pdf']),
  ('invoices',      'invoices',      FALSE, 10485760, ARRAY['application/pdf'])
ON CONFLICT (id) DO NOTHING;
