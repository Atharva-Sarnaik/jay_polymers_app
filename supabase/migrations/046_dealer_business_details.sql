-- ============================================================
-- 046_dealer_business_details.sql
-- Allows an authenticated active customer/dealer user to update
-- their own linked dealer's GST registration, GSTIN, place-of-supply
-- state code, phone, and address through a strictly scoped RPC.
-- Forward-only migration preserving 001-045 and all server GST guards.
-- ============================================================

BEGIN;

CREATE OR REPLACE FUNCTION update_my_dealer_business_details(
  p_customer_id           UUID,
  p_gst_registration_type TEXT,
  p_gstin                 TEXT DEFAULT NULL,
  p_state_code            TEXT DEFAULT NULL,
  p_address               TEXT DEFAULT NULL,
  p_phone                 TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_reg          TEXT := UPPER(TRIM(COALESCE(p_gst_registration_type, '')));
  v_gstin        TEXT := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_state_code   TEXT := NULLIF(TRIM(COALESCE(p_state_code, '')), '');
  v_address      TEXT := NULLIF(TRIM(COALESCE(p_address, '')), '');
  v_phone        TEXT := NULLIF(TRIM(COALESCE(p_phone, '')), '');
  v_valid_states TEXT[] := ARRAY[
    '01','02','03','04','05','06','07','08','09','10',
    '11','12','13','14','15','16','17','18','19','20',
    '21','22','23','24','26','27','29','30','31','32',
    '33','34','35','36','37','38','97'
  ];
  v_gstin_prefix TEXT;
  v_customer     customers%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT is_active_user() THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF get_my_role() IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'Only customer/dealer accounts can use this endpoint';
  END IF;

  IF p_customer_id IS NULL OR NOT has_active_dealer_access(p_customer_id) THEN
    RAISE EXCEPTION 'Access denied for this dealer account';
  END IF;

  SELECT *
  INTO v_customer
  FROM customers
  WHERE id = p_customer_id
  FOR UPDATE;

  IF NOT FOUND OR v_customer.lifecycle_state IS DISTINCT FROM 'ACTIVE' THEN
    RAISE EXCEPTION 'Dealer account is not active';
  END IF;

  IF v_reg NOT IN ('REGISTERED', 'UNREGISTERED') THEN
    RAISE EXCEPTION 'GST registration type must be REGISTERED or UNREGISTERED';
  END IF;

  IF v_reg = 'REGISTERED' THEN
    IF v_gstin IS NULL THEN
      RAISE EXCEPTION 'GSTIN is required for GST-registered businesses';
    END IF;
    IF v_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' THEN
      RAISE EXCEPTION 'Enter a valid 15-character GSTIN';
    END IF;
    v_gstin_prefix := SUBSTRING(v_gstin, 1, 2);
    IF NOT (v_gstin_prefix = ANY(v_valid_states)) THEN
      RAISE EXCEPTION 'GSTIN starts with an invalid Indian state code (%)', v_gstin_prefix;
    END IF;
    IF v_state_code IS NOT NULL AND v_state_code <> v_gstin_prefix THEN
      RAISE EXCEPTION 'State code (%) conflicts with GSTIN prefix (%)', v_state_code, v_gstin_prefix;
    END IF;
    v_state_code := v_gstin_prefix;
  ELSE
    -- UNREGISTERED: must clear GSTIN and provide explicit place-of-supply state code.
    IF v_gstin IS NOT NULL THEN
      RAISE EXCEPTION 'GSTIN must be blank for unregistered businesses';
    END IF;
    IF v_state_code IS NULL OR NOT (v_state_code = ANY(v_valid_states)) THEN
      RAISE EXCEPTION 'Select a valid place-of-supply state code';
    END IF;
  END IF;

  UPDATE customers
  SET
    gst_registration_type = v_reg,
    gstin = v_gstin,
    state_code = v_state_code,
    address = v_address,
    phone = v_phone
  WHERE id = p_customer_id;

  RETURN jsonb_build_object(
    'id', p_customer_id,
    'gst_registration_type', v_reg,
    'gstin', v_gstin,
    'state_code', v_state_code,
    'address', v_address,
    'phone', v_phone
  );
END;
$$;

REVOKE ALL ON FUNCTION update_my_dealer_business_details(UUID, TEXT, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION update_my_dealer_business_details(UUID, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated;

COMMIT;
