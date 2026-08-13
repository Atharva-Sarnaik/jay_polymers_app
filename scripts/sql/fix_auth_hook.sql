-- Run this in your Supabase SQL Editor to fix the Token Hook!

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
