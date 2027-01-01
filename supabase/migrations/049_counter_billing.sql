-- ============================================================
-- 049_counter_billing.sql
-- Accountant Counter Billing (POS) — additive forward-only migration:
--   1. Explicit orders.order_origin ('STANDARD' | 'COUNTER') preserving
--      existing records and reporting.
--   2. Narrowly authorized counter order submission wrapper reusing
--      submit_order_with_quote + catalog_revision + stock_notice +
--      checkout_approvals (zero parallel tax or pricing engine).
--   3. Audited walk-in customer search, duplicate review, idempotent
--      creation / verified Tally-only linking (no auth user, no invite,
--      no artificial unlimited credit), and interrupted ledger progress.
--   4. Additive order_origin in accounting_queue_page.
-- ============================================================

BEGIN;

-- ── 1. Explicit Order Origin ──────────────────────────────────

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS order_origin TEXT NOT NULL DEFAULT 'STANDARD';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'orders_order_origin_chk'
      AND conrelid = 'public.orders'::regclass
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_order_origin_chk
      CHECK (order_origin IN ('STANDARD', 'COUNTER'));
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS orders_origin_created_idx
  ON public.orders (order_origin, created_at DESC, id DESC)
  WHERE order_origin = 'COUNTER';

-- Update accounting_queue_page additively to include order_origin.
CREATE OR REPLACE FUNCTION public.accounting_queue_page(
  p_status public.order_status DEFAULT NULL,
  p_before timestamptz DEFAULT NULL,
  p_id     uuid DEFAULT NULL,
  p_limit  integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  result jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT COALESCE(public.is_active_user() AND
    (public.is_admin() OR public.is_accountant()), FALSE) THEN
    RAISE EXCEPTION 'Active accounting staff required' USING ERRCODE = '42501';
  END IF;
  IF (p_before IS NULL) <> (p_id IS NULL) THEN
    RAISE EXCEPTION 'Incomplete cursor';
  END IF;

  WITH page AS materialized (
    SELECT id, customer_id, employee_id, status, created_at, updated_at,
           invoice_number, payment_status, invoice_stage, tally_sync_status,
           credit_paise, dispatched_at, order_origin
    FROM public.orders
    WHERE status <> 'DRAFT'
      AND (p_status IS NULL OR status = p_status)
      AND (p_before IS NULL OR (created_at, id) < (p_before, p_id))
    ORDER BY created_at DESC, id DESC
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 100))
  )
  SELECT COALESCE(jsonb_agg(
    to_jsonb(q) || jsonb_build_object(
      'customers', jsonb_build_object('name', c.name),
      'profiles', jsonb_build_object('full_name', p.full_name)
    )
    ORDER BY q.created_at DESC, q.id DESC
  ), '[]'::jsonb)
  INTO result
  FROM page q
  LEFT JOIN public.customers c ON c.id = q.customer_id
  LEFT JOIN public.profiles p ON p.id = q.employee_id;

  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.accounting_queue_page(public.order_status, timestamptz, uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accounting_queue_page(public.order_status, timestamptz, uuid, integer) TO authenticated;

-- ── 2. Counter Customer Operation Idempotency & Ledger Recovery ──

CREATE TABLE IF NOT EXISTS public.counter_customer_ops (
  actor        uuid NOT NULL REFERENCES auth.users(id),
  operation_id text NOT NULL,
  fingerprint  text NOT NULL,
  customer_id  uuid NOT NULL REFERENCES public.customers(id),
  created_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (actor, operation_id)
);

ALTER TABLE public.counter_customer_ops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.counter_customer_ops FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.counter_ledger_setup_progress (
  customer_id  uuid PRIMARY KEY REFERENCES public.customers(id),
  company_name text NOT NULL,
  ledger_name  text NOT NULL,
  status       text NOT NULL CHECK (status IN ('PENDING_CREATE', 'UNCERTAIN', 'VERIFIED', 'FAILED')),
  detail       text,
  updated_by   uuid REFERENCES auth.users(id),
  updated_at   timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.counter_ledger_setup_progress ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.counter_ledger_setup_progress FROM PUBLIC, anon, authenticated;

-- ── 3. Counter Customer Search & Duplicate Review ─────────────

CREATE OR REPLACE FUNCTION public.search_counter_customers(
  p_query text,
  p_limit integer DEFAULT 30
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_term  text := LOWER(TRIM(COALESCE(p_query, '')));
  v_limit int  := GREATEST(1, LEAST(COALESCE(p_limit, 30), 50));
  v_rows  jsonb;
BEGIN
  PERFORM require_accounts();

  SELECT COALESCE(jsonb_agg(to_jsonb(r) ORDER BY LOWER(r.name), r.id), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT c.id, c.name, c.phone, c.email, c.address, c.gstin, c.state_code,
           c.gst_registration_type, c.tally_ledger_name, c.tally_guid,
           c.credit_limit, c.is_unlimited_credit, c.is_active, c.lifecycle_state
    FROM public.customers c
    WHERE c.lifecycle_state = 'ACTIVE'
      AND c.is_active IS TRUE
      AND (
        v_term = ''
        OR STRPOS(LOWER(COALESCE(c.name, '')), v_term) > 0
        OR STRPOS(LOWER(COALESCE(c.phone, '')), v_term) > 0
        OR STRPOS(LOWER(COALESCE(c.gstin, '')), v_term) > 0
        OR STRPOS(LOWER(COALESCE(c.tally_ledger_name, '')), v_term) > 0
      )
    ORDER BY LOWER(c.name), c.id
    LIMIT v_limit
  ) r;

  RETURN v_rows;
END;
$$;

CREATE OR REPLACE FUNCTION public.check_counter_customer_duplicates(
  p_name  text,
  p_phone text DEFAULT NULL,
  p_gstin text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name   text := LOWER(REGEXP_REPLACE(TRIM(COALESCE(p_name, '')), '[[:space:]]+', ' ', 'g'));
  v_digits text := REGEXP_REPLACE(COALESCE(p_phone, ''), '[^0-9]', '', 'g');
  v_gstin  text := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_rows   jsonb;
BEGIN
  PERFORM require_accounts();

  SELECT COALESCE(jsonb_agg(to_jsonb(d) ORDER BY d.match_priority, LOWER(d.name), d.id), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT c.id, c.name, c.phone, c.gstin, c.state_code,
           c.gst_registration_type, c.tally_ledger_name, c.tally_guid,
           c.lifecycle_state, c.is_active,
           CASE
             WHEN v_gstin IS NOT NULL AND UPPER(TRIM(COALESCE(c.gstin, ''))) = v_gstin THEN 'GSTIN'
             WHEN LENGTH(v_digits) >= 7 AND REGEXP_REPLACE(COALESCE(c.phone, ''), '[^0-9]', '', 'g') = v_digits THEN 'PHONE'
             ELSE 'NAME'
           END AS match_reason,
           CASE
             WHEN v_gstin IS NOT NULL AND UPPER(TRIM(COALESCE(c.gstin, ''))) = v_gstin THEN 1
             WHEN LENGTH(v_digits) >= 7 AND REGEXP_REPLACE(COALESCE(c.phone, ''), '[^0-9]', '', 'g') = v_digits THEN 2
             ELSE 3
           END AS match_priority
    FROM public.customers c
    WHERE (v_gstin IS NOT NULL AND UPPER(TRIM(COALESCE(c.gstin, ''))) = v_gstin)
       OR (LENGTH(v_digits) >= 7 AND REGEXP_REPLACE(COALESCE(c.phone, ''), '[^0-9]', '', 'g') = v_digits)
       OR (v_name <> '' AND LOWER(REGEXP_REPLACE(TRIM(COALESCE(c.name, '')), '[[:space:]]+', ' ', 'g')) = v_name)
    LIMIT 25
  ) d;

  RETURN v_rows;
END;
$$;

-- ── 4. Scoped Audited Walk-In Customer Creation / Tally Link ──

CREATE OR REPLACE FUNCTION public.create_counter_customer(
  p_operation_id            text,
  p_name                    text,
  p_gst_registration_type   text,
  p_gstin                   text DEFAULT NULL,
  p_state_code              text DEFAULT NULL,
  p_phone                   text DEFAULT NULL,
  p_email                   text DEFAULT NULL,
  p_address                 text DEFAULT NULL,
  p_tally_ledger_name       text DEFAULT NULL,
  p_tally_guid              text DEFAULT NULL,
  p_expected_config_version bigint DEFAULT NULL,
  p_expected_company_name   text DEFAULT NULL,
  p_confirm_duplicate_ack   boolean DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_op            text := NULLIF(TRIM(COALESCE(p_operation_id, '')), '');
  v_name          text := NULLIF(TRIM(COALESCE(p_name, '')), '');
  v_norm_name     text;
  v_reg           text := UPPER(TRIM(COALESCE(p_gst_registration_type, '')));
  v_gstin         text := NULLIF(UPPER(TRIM(COALESCE(p_gstin, ''))), '');
  v_state_code    text := NULLIF(TRIM(COALESCE(p_state_code, '')), '');
  v_phone         text := NULLIF(TRIM(COALESCE(p_phone, '')), '');
  v_phone_digits  text;
  v_email         text := NULLIF(TRIM(COALESCE(p_email, '')), '');
  v_address       text := NULLIF(TRIM(COALESCE(p_address, '')), '');
  v_ledger        text := NULLIF(TRIM(COALESCE(p_tally_ledger_name, '')), '');
  v_guid          text := NULLIF(TRIM(COALESCE(p_tally_guid, '')), '');
  v_comp          text := NULLIF(TRIM(COALESCE(p_expected_company_name, '')), '');
  v_valid_states  text[] := ARRAY[
    '01','02','03','04','05','06','07','08','09','10',
    '11','12','13','14','15','16','17','18','19','20',
    '21','22','23','24','26','27','29','30','31','32',
    '33','34','35','36','37','38','97'
  ];
  v_gstin_prefix  text;
  v_fingerprint   text;
  v_existing_op   public.counter_customer_ops%ROWTYPE;
  v_cfg           public.tally_config%ROWTYPE;
  v_dup_count     int := 0;
  v_new_id        uuid;
  v_cust          public.customers%ROWTYPE;
BEGIN
  PERFORM require_accounts();

  IF v_op IS NULL THEN
    RAISE EXCEPTION 'Operation ID is required';
  END IF;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Business or customer name is required';
  END IF;
  IF v_reg NOT IN ('REGISTERED', 'UNREGISTERED') THEN
    RAISE EXCEPTION 'GST registration type must be REGISTERED or UNREGISTERED';
  END IF;

  IF v_reg = 'REGISTERED' THEN
    IF v_gstin IS NULL THEN
      RAISE EXCEPTION 'GSTIN is required for GST-registered buyers';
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
    IF v_gstin IS NOT NULL THEN
      RAISE EXCEPTION 'GSTIN must be blank for unregistered buyers';
    END IF;
    IF v_state_code IS NULL OR NOT (v_state_code = ANY(v_valid_states)) THEN
      RAISE EXCEPTION 'Select a valid place-of-supply state code';
    END IF;
  END IF;

  IF (v_ledger IS NOT NULL OR v_guid IS NOT NULL) THEN
    IF v_ledger IS NULL OR v_guid IS NULL THEN
      RAISE EXCEPTION 'Both Tally ledger name and GUID are required when linking an existing ledger';
    END IF;
    IF p_expected_config_version IS NULL OR v_comp IS NULL THEN
      RAISE EXCEPTION 'Verified Tally company and config version are required for ledger linking';
    END IF;
  END IF;

  v_norm_name := LOWER(REGEXP_REPLACE(v_name, '[[:space:]]+', ' ', 'g'));
  v_phone_digits := REGEXP_REPLACE(COALESCE(v_phone, ''), '[^0-9]', '', 'g');

  v_fingerprint := encode(sha256(convert_to(
    jsonb_build_object(
      'name', v_name,
      'reg', v_reg,
      'gstin', v_gstin,
      'state', v_state_code,
      'phone', v_phone,
      'email', v_email,
      'address', v_address,
      'ledger', v_ledger,
      'guid', v_guid,
      'company', v_comp
    )::text,
    'UTF8'
  )), 'hex');

  PERFORM pg_advisory_xact_lock(hashtext('counter_cust_op:' || v_uid::text || ':' || v_op));

  SELECT * INTO v_existing_op
  FROM public.counter_customer_ops
  WHERE actor = v_uid AND operation_id = v_op
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing_op.fingerprint IS DISTINCT FROM v_fingerprint THEN
      RAISE EXCEPTION 'Operation ID already used with different customer details';
    END IF;
    SELECT * INTO STRICT v_cust FROM public.customers WHERE id = v_existing_op.customer_id;
    RETURN jsonb_build_object(
      'id', v_cust.id,
      'name', v_cust.name,
      'phone', v_cust.phone,
      'email', v_cust.email,
      'address', v_cust.address,
      'gstin', v_cust.gstin,
      'state_code', v_cust.state_code,
      'gst_registration_type', v_cust.gst_registration_type,
      'tally_ledger_name', v_cust.tally_ledger_name,
      'tally_guid', v_cust.tally_guid,
      'credit_limit', v_cust.credit_limit,
      'is_unlimited_credit', v_cust.is_unlimited_credit,
      'is_active', v_cust.is_active,
      'lifecycle_state', v_cust.lifecycle_state,
      'replayed', TRUE
    );
  END IF;

  -- Serialize competing creations on GSTIN / Tally GUID when present.
  IF v_gstin IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('counter_cust_gstin:' || v_gstin));
    IF EXISTS (SELECT 1 FROM public.customers WHERE UPPER(TRIM(COALESCE(gstin, ''))) = v_gstin) THEN
      RAISE EXCEPTION 'DUPLICATE_GSTIN: A customer with GSTIN % already exists. Select that existing customer instead.', v_gstin;
    END IF;
  END IF;

  IF v_ledger IS NOT NULL THEN
    SELECT * INTO STRICT v_cfg FROM public.tally_config FOR SHARE;
    IF v_cfg.is_enabled IS NOT TRUE
       OR v_cfg.issuer_mode IS DISTINCT FROM 'TALLY'
       OR v_cfg.config_version IS DISTINCT FROM p_expected_config_version
       OR NULLIF(TRIM(v_cfg.company_name), '') IS NULL
       OR LOWER(TRIM(v_cfg.company_name)) <> LOWER(v_comp) THEN
      RAISE EXCEPTION 'Tally configuration changed or wrong company selected';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext('counter_cust_guid:' || LOWER(v_guid)));
    IF EXISTS (SELECT 1 FROM public.customers WHERE LOWER(TRIM(COALESCE(tally_guid, ''))) = LOWER(v_guid)) THEN
      RAISE EXCEPTION 'DUPLICATE_TALLY_GUID: This Tally ledger is already linked to an app customer. Select that customer instead.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.customers WHERE LOWER(TRIM(COALESCE(tally_ledger_name, ''))) = LOWER(v_ledger)) THEN
      RAISE EXCEPTION 'DUPLICATE_TALLY_LEDGER: Tally ledger "%" is already linked to an app customer.', v_ledger;
    END IF;
  END IF;

  IF NOT COALESCE(p_confirm_duplicate_ack, FALSE) THEN
    SELECT COUNT(*)::int INTO v_dup_count
    FROM public.customers c
    WHERE (LENGTH(v_phone_digits) >= 7 AND REGEXP_REPLACE(COALESCE(c.phone, ''), '[^0-9]', '', 'g') = v_phone_digits)
       OR LOWER(REGEXP_REPLACE(TRIM(COALESCE(c.name, '')), '[[:space:]]+', ' ', 'g')) = v_norm_name;
    IF v_dup_count > 0 THEN
      RAISE EXCEPTION 'DUPLICATE_REVIEW: % possible matching customer(s) found by name or phone. Review and confirm before creating.', v_dup_count;
    END IF;
  END IF;

  -- Explicitly NO auth user, NO invitation, NO dealer membership, NO artificial unlimited credit.
  INSERT INTO public.customers (
    name, phone, email, address, gstin, state_code, gst_registration_type,
    tally_ledger_name, tally_guid,
    credit_limit, is_unlimited_credit,
    is_active, lifecycle_state, created_by_employee_id, client_operation_id
  )
  VALUES (
    v_name, v_phone, v_email, v_address, v_gstin, v_state_code, v_reg,
    v_ledger, v_guid,
    0.00, FALSE,
    TRUE, 'ACTIVE', v_uid, 'counter:' || v_op
  )
  RETURNING id INTO v_new_id;

  INSERT INTO public.counter_customer_ops (actor, operation_id, fingerprint, customer_id)
  VALUES (v_uid, v_op, v_fingerprint, v_new_id);

  IF v_ledger IS NOT NULL THEN
    INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by)
    VALUES (v_new_id, v_cfg.company_name, v_ledger, 'VERIFIED', 'Linked from verified Tally company', v_uid)
    ON CONFLICT (customer_id) DO UPDATE
      SET company_name = EXCLUDED.company_name,
          ledger_name = EXCLUDED.ledger_name,
          status = 'VERIFIED',
          detail = EXCLUDED.detail,
          updated_by = EXCLUDED.updated_by,
          updated_at = NOW();
  END IF;

  INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, new_value)
  VALUES (
    v_uid,
    'COUNTER_CUSTOMER_CREATED',
    'customer',
    v_new_id::text,
    jsonb_build_object(
      'name', v_name,
      'gst_registration_type', v_reg,
      'state_code', v_state_code,
      'has_gstin', v_gstin IS NOT NULL,
      'tally_linked', v_ledger IS NOT NULL,
      'operation_id', v_op
    )
  );

  SELECT * INTO STRICT v_cust FROM public.customers WHERE id = v_new_id;

  RETURN jsonb_build_object(
    'id', v_cust.id,
    'name', v_cust.name,
    'phone', v_cust.phone,
    'email', v_cust.email,
    'address', v_cust.address,
    'gstin', v_cust.gstin,
    'state_code', v_cust.state_code,
    'gst_registration_type', v_cust.gst_registration_type,
    'tally_ledger_name', v_cust.tally_ledger_name,
    'tally_guid', v_cust.tally_guid,
    'credit_limit', v_cust.credit_limit,
    'is_unlimited_credit', v_cust.is_unlimited_credit,
    'is_active', v_cust.is_active,
    'lifecycle_state', v_cust.lifecycle_state,
    'replayed', FALSE
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.record_counter_ledger_progress(
  p_customer_id  uuid,
  p_company_name text,
  p_ledger_name  text,
  p_status       text,
  p_detail       text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_status text := UPPER(TRIM(COALESCE(p_status, '')));
BEGIN
  PERFORM require_accounts();
  IF p_customer_id IS NULL OR NULLIF(TRIM(COALESCE(p_company_name, '')), '') IS NULL
     OR NULLIF(TRIM(COALESCE(p_ledger_name, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Customer, company, and ledger name are required';
  END IF;
  IF v_status NOT IN ('PENDING_CREATE', 'UNCERTAIN', 'VERIFIED', 'FAILED') THEN
    RAISE EXCEPTION 'Invalid ledger setup status';
  END IF;

  INSERT INTO public.counter_ledger_setup_progress (customer_id, company_name, ledger_name, status, detail, updated_by, updated_at)
  VALUES (p_customer_id, TRIM(p_company_name), TRIM(p_ledger_name), v_status, LEFT(COALESCE(p_detail, ''), 300), auth.uid(), NOW())
  ON CONFLICT (customer_id) DO UPDATE
    SET company_name = EXCLUDED.company_name,
        ledger_name = EXCLUDED.ledger_name,
        status = EXCLUDED.status,
        detail = EXCLUDED.detail,
        updated_by = EXCLUDED.updated_by,
        updated_at = NOW();
END;
$$;

CREATE OR REPLACE FUNCTION public.get_counter_ledger_progress(p_customer_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.counter_ledger_setup_progress%ROWTYPE;
BEGIN
  PERFORM require_accounts();
  SELECT * INTO v_row FROM public.counter_ledger_setup_progress WHERE customer_id = p_customer_id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'customer_id', v_row.customer_id,
    'company_name', v_row.company_name,
    'ledger_name', v_row.ledger_name,
    'status', v_row.status,
    'detail', v_row.detail,
    'updated_at', v_row.updated_at
  );
END;
$$;

-- ── 5. Counter Order Submission Wrapper ───────────────────────

CREATE OR REPLACE FUNCTION public.submit_counter_order(
  p_customer_id              uuid,
  p_items                    jsonb,
  p_local_draft_id           text,
  p_notes                    text DEFAULT NULL,
  p_client_created_at        timestamptz DEFAULT NULL,
  p_expected_payable_paise   bigint DEFAULT NULL,
  p_expected_taxable_paise   bigint DEFAULT NULL,
  p_expected_total_tax_paise bigint DEFAULT NULL,
  p_expected_round_off_paise bigint DEFAULT NULL,
  p_expected_tax_regime      text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean_draft text := NULLIF(TRIM(COALESCE(p_local_draft_id, '')), '');
  v_existing_origin text;
  v_result jsonb;
  v_order_id uuid;
  v_warning text;
BEGIN
  PERFORM require_accounts();

  IF v_clean_draft IS NULL THEN
    RAISE EXCEPTION 'Counter draft ID is required';
  END IF;

  -- Coherent catalog snapshot across quote check and order creation.
  PERFORM 1 FROM public.catalog_revision WHERE singleton IS TRUE FOR SHARE;

  -- Reject attempting to replay a non-counter draft through the counter endpoint.
  SELECT order_origin INTO v_existing_origin
  FROM public.orders
  WHERE local_draft_id = v_clean_draft
  LIMIT 1;
  IF FOUND AND v_existing_origin IS DISTINCT FROM 'COUNTER' THEN
    RAISE EXCEPTION 'Conflicting draft %: belongs to standard order workflow', v_clean_draft;
  END IF;

  v_result := public.submit_order_with_quote(
    p_customer_id,
    p_items,
    v_clean_draft,
    p_notes,
    p_client_created_at,
    p_expected_payable_paise,
    p_expected_taxable_paise,
    p_expected_total_tax_paise,
    p_expected_round_off_paise,
    p_expected_tax_regime
  );

  v_order_id := (v_result ->> 'order_id')::uuid;

  IF COALESCE((v_result ->> 'deduplicated')::boolean, FALSE) IS NOT TRUE THEN
    PERFORM set_config('app.trusted_order_write', '1', TRUE);
    UPDATE public.orders
       SET order_origin = 'COUNTER'
     WHERE id = v_order_id
       AND order_origin = 'STANDARD';
    PERFORM set_config('app.trusted_order_write', '0', TRUE);

    INSERT INTO public.audit_logs (actor_id, operation, entity_type, entity_id, new_value)
    VALUES (
      auth.uid(),
      'COUNTER_ORDER_CREATED',
      'order',
      v_order_id::text,
      jsonb_build_object(
        'customer_id', p_customer_id,
        'local_draft_id', v_clean_draft,
        'payable_paise', v_result -> 'payable_paise'
      )
    );
  END IF;

  SELECT CASE
    WHEN BOOL_OR(stock_notice = 'SHORT') THEN 'SHORT'
    WHEN BOOL_OR(stock_notice IS NOT NULL) THEN 'UNKNOWN'
  END
  INTO v_warning
  FROM public.order_line_items
  WHERE order_id = v_order_id;

  RETURN v_result || jsonb_build_object(
    'stock_notice', v_warning,
    'order_origin', 'COUNTER'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.search_counter_customers(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.check_counter_customer_duplicates(text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_counter_customer(text, text, text, text, text, text, text, text, text, text, bigint, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.record_counter_ledger_progress(uuid, text, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_counter_ledger_progress(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.submit_counter_order(uuid, jsonb, text, text, timestamptz, bigint, bigint, bigint, bigint, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.search_counter_customers(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.check_counter_customer_duplicates(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_counter_customer(text, text, text, text, text, text, text, text, text, text, bigint, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_counter_ledger_progress(uuid, text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_counter_ledger_progress(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_counter_order(uuid, jsonb, text, text, timestamptz, bigint, bigint, bigint, bigint, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
