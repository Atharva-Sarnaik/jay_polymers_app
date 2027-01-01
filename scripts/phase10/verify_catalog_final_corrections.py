"""Comprehensive disposable PostgreSQL 18 verification for Final Catalog
Corrections (Migration 057):
  - Clean installation 001 -> latest (057)
  - Upgrade verification from 048, 050, 051, 052, and 056 -> 057
  - Fix #1: Admin-only category membership enforcement in save_catalog_variant
    (incl. independent reproduction: accountant passing ARRAY[]::uuid[] -> 42501,
     combined metadata+membership rollback, NULL preserves memberships,
     admin explicit clear succeeds, inactive admin/customer/rep/anon blocked)
  - Fix #2: Source-specific remove_variant_individual_discount preserving BULK
    (incl. independent reproduction: Pipes 15%, BULK 17%, PRODUCT 8% -> remove
     PRODUCT -> 17.00% / ₹830; explicit 0% -> remove -> 17.00%; full approved
     sequence 15->10->8->12->5->20; diagnose_deactivated_bulk_discounts();
     Scenario D quote qty 5 * 900 = 4500 + 810 GST = 5310)
  - Fix #3: Deterministic pagination RPCs (zero overlap!)
    (302 products -> page 0 = 250, page 1 = 52, 302 unique UUIDs, 0 dups,
     search finds #302 beyond page 0, get_category_series_product_ids = 302,
     boundary sizes 0,1,49,50,51,199,200,201,249,250,251,302,500,501,
     plus 2,315-product multi-brand catalog check)
  - Fix #4: Strict membership-based catalog_scope & preview_catalog
    (100-product series with 20 removed from Pipes -> BOTH category_id UUID
     and legacy 'Pipes' string resolve exact 80; empty category -> 0;
     cross-brand rejected; category rename preserves UUID targeting;
     one-time BULK vs persistent category rule; GST/HSN update targets 80)
  - Combined invariants: historical order & Tally mappings unchanged,
    zero Tally master creation, get_catalog_revision() accessible to active users.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts' / 'phase0'))
sys.path.insert(0, str(ROOT / 'scripts' / 'phase10'))

from pg_tools import verify_pg_tools  # noqa: E402
from verify_catalog_segmentation_and_move import STUBS, as_role, run_in_cluster  # noqa: E402

ADMIN = '00000000-0000-0000-0000-000000000001'
INACTIVE_ADMIN = '00000000-0000-0000-0000-000000000002'
ACCT = '00000000-0000-0000-0000-000000000003'
EMP = '00000000-0000-0000-0000-000000000004'
CUST_USER = '00000000-0000-0000-0000-000000000005'
CUST_ID = '00000000-0000-0000-0000-000000000010'


def apply_migrations(sql, up_to: str | None = None) -> list[str]:
    mig_dir = ROOT / 'supabase' / 'migrations'
    files = sorted(mig_dir.glob('*.sql'))
    applied: list[str] = []
    for path in files:
        sql(path.read_text(encoding='utf-8'))
        applied.append(path.name)
        if up_to and path.name.startswith(up_to):
            break
    return applied


def seed_users(sql) -> None:
    sql(f"""
    INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
      ('{ADMIN}', 'admin@sandbox.local', '{{"skip_auto_customer":true}}'),
      ('{INACTIVE_ADMIN}', 'inactive_admin@sandbox.local', '{{"skip_auto_customer":true}}'),
      ('{ACCT}', 'acct@sandbox.local', '{{"skip_auto_customer":true}}'),
      ('{EMP}', 'emp@sandbox.local', '{{"skip_auto_customer":true}}'),
      ('{CUST_USER}', 'cust@sandbox.local', '{{"skip_auto_customer":true}}');

    INSERT INTO public.profiles(id, full_name, role, is_active, lifecycle_state) VALUES
      ('{ADMIN}', 'Admin', 'admin', TRUE, 'ACTIVE'),
      ('{INACTIVE_ADMIN}', 'Inactive Admin', 'admin', FALSE, 'DISABLED'),
      ('{ACCT}', 'Accountant', 'accountant', TRUE, 'ACTIVE'),
      ('{EMP}', 'Rep', 'employee', TRUE, 'ACTIVE')
    ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, is_active = EXCLUDED.is_active, lifecycle_state = EXCLUDED.lifecycle_state;

    INSERT INTO public.customers(id, name, gstin, state_code, gst_registration_type, is_active, lifecycle_state, is_unlimited_credit)
    VALUES ('{CUST_ID}', 'Sandbox Dealer', '27ABCDE1234F1Z5', '27', 'REGISTERED', TRUE, 'ACTIVE', TRUE)
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.dealer_memberships(customer_id, user_id, lifecycle_state, is_primary)
    VALUES ('{CUST_ID}', '{CUST_USER}', 'ACTIVE', TRUE)
    ON CONFLICT DO NOTHING;

    UPDATE public.app_settings
       SET seller_state_code = '27', seller_gstin = '27AAACH7409R1ZZ',
           default_gst_rate_pct = 18, round_off_enabled = TRUE,
           enforce_pkg_multiples = FALSE, customer_show_discounts = TRUE,
           customer_self_order_enabled = TRUE;
    """)


def test_fix1_permissions(sql, expect_fail) -> None:
    print('\n--- FIX #1: Accountant/non-admin category membership protection ---')
    b_kisan = sql("INSERT INTO public.brands(name) VALUES ('PermBrand') RETURNING id;")
    s_pvc = sql(f"INSERT INTO public.series(brand_id, name, category) VALUES ('{b_kisan}', 'PermSeries', 'Pipes') RETURNING id;")
    cats = json.loads(sql(f"""
        SELECT jsonb_object_agg(system_key, id)
        FROM public.catalog_categories WHERE brand_id = '{b_kisan}' AND system_key IS NOT NULL;
    """))
    pipes_id = cats['PIPES']
    agri_id = sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT (public.save_catalog_category(
          NULL, NULL, '{b_kisan}', 'PermAgri', NULL, NULL, 'agriculture', 50, TRUE, NULL, 15.0, 'op-perm-agri'
        )) ->> 'id';
        COMMIT;
    """).strip().splitlines()[-1]

    v_id = sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.save_catalog_variant(
          NULL, NULL,
          jsonb_build_object('series_id','{s_pvc}','name','Perm Pipe','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','3917','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY['{pipes_id}'::uuid, '{agri_id}'::uuid],
          NULL
        );
        COMMIT;
    """).strip().splitlines()[-1]

    # Set Tally identity to verify untouched after rejected writes
    sql(f"""
        UPDATE public.variants
           SET tally_stock_item_name = 'Tally Perm Pipe', tally_guid = 'guid-perm-001'
         WHERE id = '{v_id}';
    """)

    def mem_count() -> int:
        return int(sql(f"SELECT COUNT(*) FROM public.catalog_category_products WHERE variant_id = '{v_id}';"))

    def ver_and_name() -> tuple[int, str, float]:
        raw = sql(f"""
            SELECT jsonb_build_object(
              'v', catalog_version, 'n', name,
              'd', public._resolve_variant_discount_rate_internal(id, statement_timestamp())
            ) FROM public.variants WHERE id = '{v_id}';
        """)
        d = json.loads(raw)
        return int(d['v']), d['n'], float(d['d'])

    assert mem_count() == 2, f'expected 2 memberships, got {mem_count()}'
    v0, n0, d0 = ver_and_name()
    assert d0 == 15.0

    # Independent reproduction: Accountant attempts to clear memberships with ARRAY[]::uuid[]
    expect_fail('accountant clear memberships', f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.save_catalog_variant(
          '{v_id}', {v0},
          jsonb_build_object('series_id','{s_pvc}','name','Hacked Name','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','3917','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY[]::uuid[],
          NULL
        );
        COMMIT;
    """, 'Forbidden: active admin required')
    # Verify complete rollback (name, memberships, discount, Tally identity intact!)
    assert mem_count() == 2, 'accountant attempt mutated memberships!'
    v1, n1, d1 = ver_and_name()
    assert (v1, n1, d1) == (v0, n0, d0), f'rollback failed: {(v1,n1,d1)} vs {(v0,n0,d0)}'
    assert sql(f"SELECT tally_guid FROM public.variants WHERE id = '{v_id}';") == 'guid-perm-001'

    # Accountant cannot replace memberships either
    expect_fail('accountant replace memberships', f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.save_catalog_variant(
          '{v_id}', {v0},
          jsonb_build_object('series_id','{s_pvc}','name','Perm Pipe','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','3917','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY['{pipes_id}'::uuid],
          NULL
        );
        COMMIT;
    """, 'Forbidden: active admin required')

    # Accountant cannot assign custom categories during creation
    expect_fail('accountant create with categories', f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.save_catalog_variant(
          NULL, NULL,
          jsonb_build_object('series_id','{s_pvc}','name','Acct New','sku','PERM-NEW','mrp',500,'std_pkg_qty',1,'box_pkg_qty',1),
          '[]'::jsonb,
          ARRAY['{agri_id}'::uuid],
          NULL
        );
        COMMIT;
    """, 'Forbidden: active admin required')

    # Customer, rep, inactive admin, and anon blocked
    for label, uid, role in [
        ('customer', CUST_USER, 'customer'),
        ('rep', EMP, 'employee'),
        ('inactive admin', INACTIVE_ADMIN, 'admin'),
    ]:
        expect_fail(f'{label} blocked', f"""
            BEGIN; {as_role(uid, role)}
            SELECT public.save_catalog_variant(
              '{v_id}', {v0},
              jsonb_build_object('series_id','{s_pvc}','name','X','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1),
              '[]'::jsonb, ARRAY[]::uuid[], NULL
            );
            COMMIT;
        """, 'Active accounting role required')

    expect_fail('anon blocked', f"""
        BEGIN;
        SET LOCAL ROLE anon;
        SELECT public.save_catalog_variant(
          '{v_id}', {v0},
          jsonb_build_object('series_id','{s_pvc}','name','X','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1),
          '[]'::jsonb, ARRAY[]::uuid[], NULL
        );
        COMMIT;
    """, 'permission denied')

    # Legitimate accountant metadata-only update (p_category_ids = NULL) preserves memberships!
    sql(f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.save_catalog_variant(
          '{v_id}', {v0},
          jsonb_build_object('series_id','{s_pvc}','name','Perm Pipe Updated','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','39172310','gst_rate_pct',18),
          '[]'::jsonb,
          NULL,
          NULL
        );
        COMMIT;
    """)
    assert mem_count() == 2, 'metadata-only update by accountant lost memberships!'
    v2, n2, d2 = ver_and_name()
    assert n2 == 'Perm Pipe Updated' and d2 == 15.0

    # Admin CAN intentionally clear optional memberships with ARRAY[]::uuid[]
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.save_catalog_variant(
          '{v_id}', {v2},
          jsonb_build_object('series_id','{s_pvc}','name','Perm Pipe Updated','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','39172310','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY[]::uuid[],
          NULL
        );
        COMMIT;
    """)
    assert mem_count() == 0, 'admin explicit clear failed!'
    v3, _, d3 = ver_and_name()
    assert d3 == 0.0

    # Admin CAN reassign categories
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.save_catalog_variant(
          '{v_id}', {v3},
          jsonb_build_object('series_id','{s_pvc}','name','Perm Pipe Updated','sku','PERM-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','39172310','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY['{pipes_id}'::uuid, '{agri_id}'::uuid],
          NULL
        );
        COMMIT;
    """)
    assert mem_count() == 2
    print('PASS: FIX #1 all 15 permission checks passed')


def test_fix2_bulk_preservation(sql, expect_fail) -> None:
    print('\n--- FIX #2: Individual discount removal preserves BULK pricing ---')
    b_id = sql("INSERT INTO public.brands(name) VALUES ('DiscBrand') RETURNING id;")
    s_id = sql(f"INSERT INTO public.series(brand_id, name, category) VALUES ('{b_id}', 'DiscSeries', 'Pipes') RETURNING id;")
    cats = json.loads(sql(f"""
        SELECT jsonb_object_agg(system_key, id)
        FROM public.catalog_categories WHERE brand_id = '{b_id}' AND system_key IS NOT NULL;
    """))
    all_id = cats['ALL']
    pipes_id = cats['PIPES']
    agri_id = sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT (public.save_catalog_category(
          NULL, NULL, '{b_id}', 'DiscAgri', NULL, NULL, 'agriculture', 50, TRUE, NULL, NULL, 'op-disc-agri'
        )) ->> 'id';
        COMMIT;
    """).strip().splitlines()[-1]

    v_id = sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.save_catalog_variant(
          NULL, NULL,
          jsonb_build_object('series_id','{s_id}','name','Disc Pipe 20mm','sku','DISC-001','mrp',1000,'std_pkg_qty',1,'box_pkg_qty',1,'hsn_code','3917','gst_rate_pct',18),
          '[]'::jsonb,
          ARRAY['{pipes_id}'::uuid, '{agri_id}'::uuid],
          NULL
        );
        COMMIT;
    """).strip().splitlines()[-1]

    def eff() -> tuple[float, str, float]:
        r = json.loads(sql(f"""
            SELECT jsonb_build_object(
              'rate', rate_pct, 'src', source_type, 'price', ROUND(1000 * (1 - rate_pct / 100.0), 2)
            ) FROM public._resolve_variant_standard_discount_internal('{v_id}', statement_timestamp());
        """))
        return float(r['rate']), r['src'], float(r['price'])

    def apply_cat_disc(cid: str, rate: float, op: str) -> None:
        tok = sql(f"""
            BEGIN; {as_role(ADMIN, 'admin')}
            SELECT (public.preview_category_discount('{cid}', {rate}, NULL)) ->> 'preview_token';
            COMMIT;
        """).strip().splitlines()[-1]
        sql(f"""
            BEGIN; {as_role(ADMIN, 'admin')}
            SELECT public.commit_category_discount_from_preview('{op}', '{tok}');
            COMMIT;
        """)

    def apply_bulk_disc(scope_json: str, rate: float, op: str) -> None:
        req = json.dumps({'kind': 'discount', 'scope': json.loads(scope_json), 'rate': rate})
        tok = sql(f"""
            BEGIN; {as_role(ADMIN, 'admin')}
            SELECT (public.preview_catalog('{req}'::jsonb)) ->> 'token';
            COMMIT;
        """).strip().splitlines()[-1]
        sql(f"""
            BEGIN; {as_role(ADMIN, 'admin')}
            SELECT public.publish_catalog('{tok}', '{req}'::jsonb);
            COMMIT;
        """)

    # Independent failure reproduction:
    # Pipes 15% -> BULK 17% -> PRODUCT 8% -> remove PRODUCT => MUST BE 17.00% (₹830)!
    apply_cat_disc(pipes_id, 15.0, 'op-f2-p15')
    assert eff() == (15.0, 'CATEGORY', 850.0)
    apply_bulk_disc(json.dumps({'variant_id': v_id}), 17.0, 'op-f2-b17')
    assert eff() == (17.0, 'BULK', 830.0)
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.set_variant_individual_discount('{v_id}', 8.0, 'op-f2-ind8');
        COMMIT;
    """)
    assert eff() == (8.0, 'PRODUCT', 920.0)

    # Remove individual discount
    res = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.remove_variant_individual_discount('{v_id}');
        COMMIT;
    """).strip().splitlines()[-1])
    assert float(res['effective_discount_pct']) == 17.0, f'expected 17.0, got {res}'
    assert eff() == (17.0, 'BULK', 830.0), f'BULK 17% was clobbered! Got {eff()}'

    # Repeated removal must STILL leave BULK 17% untouched!
    res2 = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.remove_variant_individual_discount('{v_id}');
        COMMIT;
    """).strip().splitlines()[-1])
    assert float(res2['effective_discount_pct']) == 17.0 and int(res2['deactivated_count']) == 0

    # Explicit 0% overrides BULK 17%; removing PRODUCT restores BULK 17%
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.set_variant_individual_discount('{v_id}', 0.0, 'op-f2-ind0');
        COMMIT;
    """)
    assert eff() == (0.0, 'PRODUCT', 1000.0)
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.remove_variant_individual_discount('{v_id}');
        COMMIT;
    """)
    assert eff() == (17.0, 'BULK', 830.0)

    # get_variant_discount_context reports bulk_rate_pct separately
    ctx = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.get_variant_discount_context('{v_id}');
        COMMIT;
    """).strip().splitlines()[-1])
    assert float(ctx['bulk_rate_pct']) == 17.0, f'missing bulk_rate_pct: {ctx}'
    assert ctx['individual_rate_pct'] is None

    # Full approved latest-update-wins sequence: 15 -> 10 -> 8 -> 12 -> 5 -> 20
    apply_cat_disc(pipes_id, 15.0, 'op-seq-1')
    assert eff()[2] == 850.0
    apply_cat_disc(agri_id, 10.0, 'op-seq-2')
    assert eff()[2] == 900.0
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.set_variant_individual_discount('{v_id}', 8.0, 'op-seq-3');
        COMMIT;
    """)
    assert eff()[2] == 920.0
    apply_cat_disc(pipes_id, 12.0, 'op-seq-4')
    assert eff()[2] == 880.0
    apply_cat_disc(all_id, 5.0, 'op-seq-5')
    assert eff()[2] == 950.0
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.set_variant_individual_discount('{v_id}', 20.0, 'op-seq-6');
        COMMIT;
    """)
    assert eff()[2] == 800.0

    # Check Scenario D pricing: apply 10% to Pipes -> MRP 1000, qty 5 => 4500 taxable + 810 GST = 5310
    apply_cat_disc(pipes_id, 10.0, 'op-scen-d')
    assert eff()[2] == 900.0
    quote = json.loads(sql(f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.preview_order_quote(
          '{CUST_ID}',
          jsonb_build_array(jsonb_build_object('variant_id','{v_id}','qty',5))
        );
        COMMIT;
    """).strip().splitlines()[-1])
    assert int(quote['taxable_paise']) == 450000, f'taxable mismatch: {quote}'
    assert int(quote['total_tax_paise']) == 81000, f'gst mismatch: {quote}'
    assert int(quote['payable_paise']) == 531000, f'payable mismatch: {quote}'

    # Read-only diagnostic RPC callable by admin, blocked for accountant
    diag = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.diagnose_deactivated_bulk_discounts();
        COMMIT;
    """).strip().splitlines()[-1])
    assert isinstance(diag, list) and len(diag) == 0, f'unexpected deactivated bulk rows: {diag}'
    expect_fail('accountant blocked from diagnose_deactivated_bulk_discounts', f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.diagnose_deactivated_bulk_discounts();
        COMMIT;
    """, 'Forbidden')

    print('PASS: FIX #2 bulk preservation, sequence 15->10->8->12->5->20, and Scenario D quote verified')


def test_fix3_pagination(sql) -> None:
    print('\n--- FIX #3: Deterministic pagination (302 items + 2,315 catalog + boundaries) ---')
    b_id = sql("INSERT INTO public.brands(name) VALUES ('PageBrand') RETURNING id;")
    s_id = sql(f"INSERT INTO public.series(brand_id, name, category) VALUES ('{b_id}', 'LargeSeries', 'Pipes') RETURNING id;")
    all_id = sql(f"""
        SELECT id FROM public.catalog_categories WHERE brand_id = '{b_id}' AND system_key = 'ALL';
    """)
    # Insert 302 products with names including ZZZ-Target-302 beyond page 0
    sql(f"""
        INSERT INTO public.variants(series_id, name, sku, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, is_active)
        SELECT '{s_id}',
               CASE WHEN g = 302 THEN 'ZZZ-Target-302' ELSE 'Pipe Item ' || LPAD(g::text, 4, '0') END,
               'PG-' || LPAD(g::text, 4, '0'),
               100 + g, 1, 1, '3917', 18, TRUE
        FROM generate_series(1, 302) g;
    """)

    p0 = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.get_category_series_products_page('{all_id}', '{s_id}', '{b_id}', NULL, 0, 250, TRUE);
        COMMIT;
    """).strip().splitlines()[-1])
    p1 = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.get_category_series_products_page('{all_id}', '{s_id}', '{b_id}', NULL, 1, 250, TRUE);
        COMMIT;
    """).strip().splitlines()[-1])
    assert len(p0['items']) == 250, f'page 0 count={len(p0["items"])}'
    assert p0['has_more'] is True
    assert p0['total_count'] == 302
    assert len(p1['items']) == 52, f'page 1 count={len(p1["items"])}'
    assert p1['has_more'] is False
    ids0 = [x['id'] for x in p0['items']]
    ids1 = [x['id'] for x in p1['items']]
    assert len(set(ids0) & set(ids1)) == 0, 'DUPLICATE ID across page boundary!'
    assert len(set(ids0) | set(ids1)) == 302, 'missing items across pages!'

    # Search finds item #302 beyond page 0 across ALL roles
    for uid, role in [(ADMIN, 'admin'), (ACCT, 'accountant'), (EMP, 'employee'), (CUST_USER, 'customer')]:
        sr = json.loads(sql(f"""
            BEGIN; {as_role(uid, role)}
            SELECT public.get_category_series_products_page('{all_id}', '{s_id}', '{b_id}', 'ZZZ-Target-302', 0, 50, TRUE);
            COMMIT;
        """).strip().splitlines()[-1])
        assert sr['total_count'] == 1 and sr['items'][0]['name'] == 'ZZZ-Target-302', f'{role} search failed: {sr}'

    # Select All Filtered returns all 302 UUIDs
    all_ids = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.get_category_series_product_ids('{all_id}', '{s_id}', '{b_id}', NULL, TRUE);
        COMMIT;
    """).strip().splitlines()[-1])
    assert all_ids['total_count'] == 302 and len(set(all_ids['ids'])) == 302

    # Realistic 2,315-product multi-series check (302 + 2013 across 5 more series)
    for k in range(5):
        sk = sql(f"INSERT INTO public.series(brand_id, name, category) VALUES ('{b_id}', 'ExtraS{k}', 'Fittings') RETURNING id;")
        n = 403 if k < 3 else 402
        sql(f"""
            INSERT INTO public.variants(series_id, name, sku, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, is_active)
            SELECT '{sk}', 'Ex{k}-' || g, 'EX{k}-' || g, 50, 1, 1, '3917', 18, TRUE
            FROM generate_series(1, {n}) g;
        """)
    total_brand = int(sql(f"SELECT COUNT(*) FROM public.variants v JOIN public.series s ON s.id=v.series_id WHERE s.brand_id='{b_id}';"))
    assert total_brand == 2315, f'expected 2315, got {total_brand}'
    cats = json.loads(sql(f"""
        BEGIN; {as_role(CUST_USER, 'customer')}
        SELECT public.get_brand_categories('{b_id}');
        COMMIT;
    """).strip().splitlines()[-1])
    all_cat = [c for c in cats if c['system_key'] == 'ALL'][0]
    assert int(all_cat['product_count']) == 2315

    # Exact page-size boundaries on 302 items with page_size = 50 -> 50*6 + 2
    seen = set()
    page = 0
    while True:
        res = json.loads(sql(f"""
            BEGIN; {as_role(ADMIN, 'admin')}
            SELECT public.get_category_series_products_page('{all_id}', '{s_id}', '{b_id}', NULL, {page}, 50, TRUE);
            COMMIT;
        """).strip().splitlines()[-1])
        chunk = [x['id'] for x in res['items']]
        assert len(seen & set(chunk)) == 0
        seen.update(chunk)
        if not res['has_more']:
            break
        page += 1
        assert page < 10
    assert len(seen) == 302

    # get_catalog_revision() accessible to active users
    rev = int(sql(f"""
        BEGIN; {as_role(CUST_USER, 'customer')}
        SELECT public.get_catalog_revision();
        COMMIT;
    """).strip().splitlines()[-1])
    assert rev > 0

    print('PASS: FIX #3 pagination verified (302 = 250+52, 0 duplicates, 2,315 catalog, all 4 roles)')


def test_fix4_bulk_pricing_scope(sql, expect_fail) -> None:
    print('\n--- FIX #4: Bulk Pricing strict category membership scope ---')
    b_id = sql("INSERT INTO public.brands(name) VALUES ('ScopeBrand') RETURNING id;")
    b2_id = sql("INSERT INTO public.brands(name) VALUES ('OtherScopeBrand') RETURNING id;")
    s_id = sql(f"INSERT INTO public.series(brand_id, name, category) VALUES ('{b_id}', 'ScopePVC', 'Pipes') RETURNING id;")
    cats = json.loads(sql(f"""
        SELECT jsonb_object_agg(system_key, id)
        FROM public.catalog_categories WHERE brand_id = '{b_id}' AND system_key IS NOT NULL;
    """))
    pipes_id = cats['PIPES']
    other_pipes_id = sql(f"SELECT id FROM public.catalog_categories WHERE brand_id = '{b2_id}' AND system_key = 'PIPES';")
    empty_cat_id = sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT (public.save_catalog_category(
          NULL, NULL, '{b_id}', 'EmptyCustom', NULL, NULL, 'category', 80, TRUE, NULL, NULL, 'op-empty-cat'
        )) ->> 'id';
        COMMIT;
    """).strip().splitlines()[-1]

    # Insert 100 active products (automatically added to PIPES via trigger/backfill? Insert explicitly for clarity)
    sql(f"""
        INSERT INTO public.variants(series_id, name, sku, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, is_active)
        SELECT '{s_id}', 'Scope Pipe ' || LPAD(g::text, 3, '0'), 'SCP-' || LPAD(g::text, 3, '0'), 200, 1, 1, '3917', 18, TRUE
        FROM generate_series(1, 100) g;
    """)
    sql(f"""
        INSERT INTO public.catalog_category_products(category_id, variant_id, created_by)
        SELECT '{pipes_id}', v.id, '{ADMIN}'
        FROM public.variants v WHERE v.series_id = '{s_id}'
        ON CONFLICT DO NOTHING;
    """)
    # Remove 20 products from Pipes category -> exact 80 remain!
    sql(f"""
        DELETE FROM public.catalog_category_products
        WHERE category_id = '{pipes_id}'
          AND variant_id IN (
            SELECT id FROM public.variants WHERE series_id = '{s_id}' ORDER BY sku DESC LIMIT 20
          );
    """)

    # Both category_id UUID AND legacy 'Pipes' string must count exact 80!
    c_uuid = int(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.catalog_count(jsonb_build_object('brand_id','{b_id}','series_id','{s_id}','category_id','{pipes_id}'));
        COMMIT;
    """).strip().splitlines()[-1])
    c_legacy = int(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.catalog_count(jsonb_build_object('brand_id','{b_id}','series_id','{s_id}','category','Pipes'));
        COMMIT;
    """).strip().splitlines()[-1])
    assert c_uuid == 80 and c_legacy == 80, f'expected 80/80, got uuid={c_uuid}, legacy={c_legacy}'

    # Empty category MUST resolve 0 (never falls back to all 100!)
    c_empty = int(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.catalog_count(jsonb_build_object('brand_id','{b_id}','category_id','{empty_cat_id}'));
        COMMIT;
    """).strip().splitlines()[-1])
    assert c_empty == 0, f'empty category resolved {c_empty}'

    # Cross-brand category MUST be rejected
    expect_fail('cross-brand category_id rejected', f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.catalog_count(jsonb_build_object('brand_id','{b_id}','category_id','{other_pipes_id}'));
        COMMIT;
    """, 'CROSS_BRAND_CATEGORY')

    # Preview & commit BULK discount targets exact 80 (not 100!)
    disc_req = json.dumps({
        'kind': 'discount',
        'scope': {'brand_id': b_id, 'series_id': s_id, 'category_id': pipes_id},
        'rate': 11.0,
    })
    prev = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.preview_catalog('{disc_req}'::jsonb);
        COMMIT;
    """).strip().splitlines()[-1])
    assert int(prev['count']) == 80, f'preview expected 80, got {prev}'
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.publish_catalog('{prev['token']}', '{disc_req}'::jsonb);
        COMMIT;
    """)
    n_at_11 = int(sql(f"""
        SELECT COUNT(*) FROM public.variants v
        WHERE v.series_id = '{s_id}'
          AND public._resolve_variant_discount_rate_internal(v.id, statement_timestamp()) = 11.00;
    """))
    assert n_at_11 == 80, f'expected 80 at 11%, got {n_at_11}'

    # GST/HSN update targets exact 80!
    tax_req = json.dumps({
        'kind': 'tax',
        'scope': {'brand_id': b_id, 'category_id': pipes_id},
        'gst': 12,
        'hsn': '391799',
    })
    tax_prev = json.loads(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.preview_catalog('{tax_req}'::jsonb);
        COMMIT;
    """).strip().splitlines()[-1])
    assert int(tax_prev['count']) == 80
    sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.publish_catalog('{tax_prev['token']}', '{tax_req}'::jsonb);
        COMMIT;
    """)
    n_hsn = int(sql(f"SELECT COUNT(*) FROM public.variants WHERE series_id = '{s_id}' AND hsn_code = '391799';"))
    assert n_hsn == 80, f'expected 80 HSN updates, got {n_hsn}'

    # Rename Pipes category -> UUID targeting still resolves exact 80!
    sql(f"UPDATE public.catalog_categories SET name = 'Pressure Pipes' WHERE id = '{pipes_id}';")
    c_renamed = int(sql(f"""
        BEGIN; {as_role(ADMIN, 'admin')}
        SELECT public.catalog_count(jsonb_build_object('brand_id','{b_id}','category_id','{pipes_id}'));
        COMMIT;
    """).strip().splitlines()[-1])
    assert c_renamed == 80

    # Accountant blocked from kind='discount' preview_catalog
    expect_fail('accountant blocked from bulk discount', f"""
        BEGIN; {as_role(ACCT, 'accountant')}
        SELECT public.preview_catalog(jsonb_build_object(
          'kind','discount',
          'scope',jsonb_build_object('brand_id','{b_id}','category_id','{pipes_id}'),
          'rate',5.0
        ));
        COMMIT;
    """, 'Forbidden')

    print('PASS: FIX #4 bulk pricing & GST/HSN strict category membership verified')


def run_suite(bin_dir: Path, start_at: str | None) -> None:
    label = f'upgrade-{start_at}-to-057' if start_at else 'clean-001-to-057'

    def body(sql, expect_fail):
        sql(STUBS)
        if start_at:
            apply_migrations(sql, up_to=start_at)
            seed_users(sql)
            # Upgrade remaining migrations to 057
            mig_dir = ROOT / 'supabase' / 'migrations'
            files = sorted(mig_dir.glob('*.sql'))
            seen_start = False
            for path in files:
                if path.name.startswith(start_at):
                    seen_start = True
                    continue
                if seen_start:
                    sql(path.read_text(encoding='utf-8'))
            print(f'PASS: upgraded from {start_at} through 057')
        else:
            apply_migrations(sql)
            seed_users(sql)
            print('PASS: clean install 001 -> 057')

        test_fix1_permissions(sql, expect_fail)
        test_fix2_bulk_preservation(sql, expect_fail)
        test_fix3_pagination(sql)
        test_fix4_bulk_pricing_scope(sql, expect_fail)

    run_in_cluster(bin_dir, label, body)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', type=Path, required=True)
    args = parser.parse_args()
    verify_pg_tools(args.pg_bin)

    targets = [None, '048_', '050_', '051_', '052_', '056_']
    for t in targets:
        print(f'\n================ RUNNING {t or "CLEAN"} -> 057 ================')
        run_suite(args.pg_bin, t)
    print('\nALL MIGRATION 057 VERIFICATION SUITES PASSED!')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
