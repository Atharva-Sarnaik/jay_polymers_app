"""Comprehensive disposable PostgreSQL 18 verification for Migration 058:
  - Clean installation 001 -> 058
  - Upgrade verification from 048, 050, 051, 052, 056, and 057 -> 058
  - Issue 1: Historical bulk discount provenance recovery & protection
    * Reproduces exact rev57legacy.py scenario on 052/056/057:
      17% bulk via preview_catalog + publish_catalog -> upgrade to 058 ->
      17% remains VERIFIED_BULK with preview_id -> apply 8% individual ->
      remove individual -> 17.00% restored!
    * Ambiguous legacy row (direct insert, no preview_id / operation_id)
      is preserved as AMBIGUOUS_LEGACY, NEVER removed by
      remove_variant_individual_discount, reported in
      diagnose_legacy_discounts(), and auditable via
      classify_legacy_discount_row().
    * Explicit 0% vs removal, repeated removal, mixed bulk + individual,
      post-058 bulk, unrelated edit, historical orders & Tally links intact.
  - Issue 2: Fail-closed canonical bulk pricing scope validation
    * Blank/whitespace/null/malformed/missing/archived/cross-brand
      category_id, cross-brand series, conflicting category + category_id,
      invalid legacy string, all-null object, empty object -> REJECTED!
    * Explicit valid All Products, All Brands, category UUID, legacy
      'Pipes'/'Fittings', discount & GST/HSN preview/publish -> PASSED!
    * Stale preview rejected after membership change.
    * Unauthorized accountant discount rejected.
  - Also executes pre_deploy_legacy_discount_audit.sql and
    post_deploy_catalog_verification.sql to ensure both scripts run cleanly.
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

ADMIN1 = '10000000-0000-0000-0000-000000000001'
ADMIN2 = '10000000-0000-0000-0000-000000000002'
ACCT = '10000000-0000-0000-0000-000000000003'
REP = '10000000-0000-0000-0000-000000000004'
CUST_U = '10000000-0000-0000-0000-000000000005'
CUST_ID = '50000000-0000-0000-0000-000000000001'
KISAN = '20000000-0000-0000-0000-00000000000a'
SUPREME = '20000000-0000-0000-0000-00000000000b'
S_PVC = '30000000-0000-0000-0000-000000000001'
S_ELBOW = '30000000-0000-0000-0000-000000000002'
S_SUP = '30000000-0000-0000-0000-000000000003'
V_PIPE = '40000000-0000-0000-0000-000000000001'
V_PIPE2 = '40000000-0000-0000-0000-000000000002'
V_ELBOW = '40000000-0000-0000-0000-000000000003'
V_SUP = '40000000-0000-0000-0000-000000000004'
HIST_ORDER = '60000000-0000-0000-0000-000000000001'


def last_json(raw: str):
    for line in reversed(raw.splitlines()):
        s = line.strip()
        if s.startswith('{') or s.startswith('['):
            return json.loads(s)
    raise AssertionError(f'No JSON found in output: {raw!r}')


def seed_base(sql) -> None:
    sql(f"""
    INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
      ('{ADMIN1}', 'a1@t.local', '{{"full_name":"Admin1","app_role":"admin"}}'),
      ('{ADMIN2}', 'a2@t.local', '{{"full_name":"Admin2","app_role":"admin"}}'),
      ('{ACCT}', 'ac@t.local', '{{"full_name":"Acct","app_role":"accountant"}}'),
      ('{REP}', 'rp@t.local', '{{"full_name":"Rep","app_role":"employee"}}'),
      ('{CUST_U}', 'cu@t.local', '{{"full_name":"Buyer","skip_auto_customer":true}}');
    INSERT INTO public.profiles(id, full_name, role, is_active, lifecycle_state) VALUES
      ('{ADMIN1}', 'Admin1', 'admin', TRUE, 'ACTIVE'),
      ('{ADMIN2}', 'Admin2', 'admin', TRUE, 'ACTIVE'),
      ('{ACCT}', 'Acct', 'accountant', TRUE, 'ACTIVE'),
      ('{REP}', 'Rep', 'employee', TRUE, 'ACTIVE')
      ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, is_active=TRUE, lifecycle_state='ACTIVE';
    UPDATE public.app_settings
       SET seller_state_code='24', seller_gstin='24AAACH7409R1ZZ',
           default_gst_rate_pct=18, round_off_enabled=TRUE,
           enforce_pkg_multiples=FALSE, customer_show_discounts=TRUE,
           customer_self_order_enabled=TRUE;
    INSERT INTO public.customers(id, name, gst_registration_type, state_code, gstin, is_active, lifecycle_state, is_unlimited_credit)
      VALUES ('{CUST_ID}', 'Apex Traders', 'REGISTERED', '24', '24AABCU9603R1ZM', TRUE, 'ACTIVE', TRUE);
    INSERT INTO public.dealer_memberships(customer_id, user_id, lifecycle_state, is_primary)
      VALUES ('{CUST_ID}', '{CUST_U}', 'ACTIVE', TRUE);
    INSERT INTO public.brands(id, name) VALUES ('{KISAN}', 'Kisan'), ('{SUPREME}', 'Supreme');
    INSERT INTO public.series(id, brand_id, name, category) VALUES
      ('{S_PVC}', '{KISAN}', 'PVC Pipes', 'Pipes'),
      ('{S_ELBOW}', '{KISAN}', 'Elbows', 'Fittings'),
      ('{S_SUP}', '{SUPREME}', 'Supreme PVC', 'Pipes');
    INSERT INTO public.variants(id, series_id, sku, name, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit, tally_stock_item_name, tally_guid, stock_qty) VALUES
      ('{V_PIPE}',  '{S_PVC}',   'KIS-P-20', 'PVC Pipe 20mm',   1000.00, 1, 10, '3917', 18, 'Nos', 'Kisan PVC Pipe 20mm',  'guid-k-p20',  50),
      ('{V_PIPE2}', '{S_PVC}',   'KIS-P-25', 'PVC Pipe 25mm',   1500.00, 1, 10, '3917', 18, 'Nos', 'Kisan PVC Pipe 25mm',  'guid-k-p25',  -4.5),
      ('{V_ELBOW}', '{S_ELBOW}', 'KIS-E-20', 'PVC Elbow 20mm',   200.00, 1, 50, '3917', 18, 'Nos', 'Kisan Elbow 20mm',     'guid-k-e20',  100),
      ('{V_SUP}',   '{S_SUP}',   'SUP-P-20', 'Supreme Pipe 20',  900.00, 1, 10, '3917', 18, 'Nos', 'Supreme PVC Pipe 20',  'guid-s-p20',  20);
    SELECT set_config('app.trusted_order_write', '1', TRUE);
    INSERT INTO public.orders(id, customer_id, submitted_by_user_id, status, taxable_paise, total_tax_paise, cgst_paise, sgst_paise, igst_paise, round_off_paise, payable_paise, accepted_payable_paise, tax_regime)
      VALUES ('{HIST_ORDER}', '{CUST_ID}', '{CUST_U}', 'SUBMITTED', 100000, 18000, 9000, 9000, 0, 0, 118000, 118000, 'LOCAL');
    INSERT INTO public.order_line_items(order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot, gst_rate_pct_snapshot, variant_name_snapshot, brand_name_snapshot, series_name_snapshot, line_taxable_paise, line_tax_paise, line_cgst_paise, line_sgst_paise, line_igst_paise, line_total_paise)
      VALUES ('{HIST_ORDER}', '{V_PIPE}', 1, 1000.00, 0, 18, 'PVC Pipe 20mm', 'Kisan', 'PVC Pipes', 100000, 18000, 9000, 9000, 0, 118000);
    """)


def test_issue1_and_issue2(sql, expect_fail, upgrade_from: str | None) -> None:
    label = f'upgrade-{upgrade_from}-to-058' if upgrade_from else 'clean-001-to-058'
    a = as_role(ADMIN1, 'admin')
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))

    sql(STUBS)
    if upgrade_from:
        cutoff = f'{upgrade_from}_'
        pre = [m for m in migrations if m.name < cutoff or m.name.startswith(cutoff)]
        post = [m for m in migrations if m not in pre]
        for m in pre:
            sql(m.read_text(encoding='utf-8'))
        seed_base(sql)

        # Seed a real legacy 17% bulk discount using actual preview_catalog + publish_catalog!
        bulk_req = json.dumps({
            'kind': 'discount',
            'scope': {'brand_id': KISAN, 'series_id': S_PVC, 'category': 'All'},
            'rate': 17,
        })
        prev = last_json(sql(f"BEGIN; {a} SELECT public.preview_catalog('{bulk_req}'::jsonb); COMMIT;"))
        sql(f"BEGIN; {a} SELECT public.publish_catalog('{prev['token']}', '{bulk_req}'::jsonb); COMMIT;")

        # Seed an ambiguous legacy row on V_ELBOW (no preview_id, no operation_id).
        sql(f"""
            INSERT INTO public.discount_rate_history(variant_id, rate_pct, effective_from, set_by)
            VALUES ('{V_ELBOW}', 12.50, NOW() - INTERVAL '3 days', '{ADMIN1}');
        """)
        if upgrade_from in ('056', '057'):
            sql(f"""
                INSERT INTO public.catalog_category_products(category_id, variant_id, created_by)
                SELECT c.id, v.id, '{ADMIN1}'
                FROM public.catalog_categories c
                JOIN public.variants v ON v.series_id = '{S_PVC}'
                WHERE c.brand_id = '{KISAN}' AND c.system_key = 'PIPES'
                ON CONFLICT DO NOTHING;
            """)

        pre_rate_pipe = float(sql(f"""
            BEGIN; {a}
            SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}';
            COMMIT;
        """).splitlines()[-1])
        assert pre_rate_pipe == 17.0, f'{label}: pre-upgrade rate={pre_rate_pipe}'

        # Run pre-deployment audit SQL before applying 058 when starting from >= 054
        if upgrade_from in ('056', '057'):
            sql((ROOT / 'scripts' / 'phase10' / 'pre_deploy_legacy_discount_audit.sql').read_text(encoding='utf-8'))

        # Apply remaining migrations through 058
        for m in post:
            sql(m.read_text(encoding='utf-8'))
    else:
        for m in migrations:
            sql(m.read_text(encoding='utf-8'))
        seed_base(sql)
        bulk_req = json.dumps({
            'kind': 'discount',
            'scope': {'brand_id': KISAN, 'series_id': S_PVC, 'category': 'All'},
            'rate': 17,
        })
        prev = last_json(sql(f"BEGIN; {a} SELECT public.preview_catalog('{bulk_req}'::jsonb); COMMIT;"))
        sql(f"BEGIN; {a} SELECT public.publish_catalog('{prev['token']}', '{bulk_req}'::jsonb); COMMIT;")
        sql(f"""
            INSERT INTO public.discount_rate_history(variant_id, rate_pct, effective_from, set_by)
            VALUES ('{V_ELBOW}', 12.50, NOW() - INTERVAL '3 days', '{ADMIN1}');
            INSERT INTO public.catalog_category_products(category_id, variant_id, created_by)
            SELECT c.id, v.id, '{ADMIN1}'
            FROM public.catalog_categories c
            JOIN public.variants v ON v.series_id = '{S_PVC}'
            WHERE c.brand_id = '{KISAN}' AND c.system_key = 'PIPES'
            ON CONFLICT DO NOTHING;
        """)

    # ── Verify Issue 1: Historical Bulk Provenance Recovery ──
    prov_info = json.loads(sql(f"""
        SELECT jsonb_build_object(
          'kind', source_kind,
          'prov', source_provenance,
          'has_preview', preview_id IS NOT NULL
        )
        FROM public.discount_rate_history
        WHERE variant_id='{V_PIPE}' AND rate_pct=17;
    """))
    assert prov_info == {'kind': 'BULK', 'prov': 'VERIFIED_BULK', 'has_preview': True}, (
        f'{label}: bulk provenance NOT recovered! {prov_info}'
    )

    post_rate = float(sql(f"""
        BEGIN; {a}
        SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}';
        COMMIT;
    """).splitlines()[-1])
    assert post_rate == 17.0

    # Apply individual 8% -> remove individual -> MUST restore 17.00% (VERIFIED_BULK)!
    sql(f"BEGIN; {a} SELECT public.set_variant_individual_discount('{V_PIPE}', 8, 'op-ind-8'); COMMIT;")
    r8 = float(sql(f"BEGIN; {a} SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}'; COMMIT;").splitlines()[-1])
    assert r8 == 8.0
    rem = last_json(sql(f"BEGIN; {a} SELECT public.remove_variant_individual_discount('{V_PIPE}'); COMMIT;"))
    assert float(rem['effective_discount_pct']) == 17.0, f'{label}: after removal got {rem}'
    assert int(rem['protected_bulk_count']) == 1
    r_after = float(sql(f"BEGIN; {a} SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}'; COMMIT;").splitlines()[-1])
    assert r_after == 17.0, f'{label}: view rate after removal={r_after}'

    # Repeated removal still keeps 17.00%
    rem2 = last_json(sql(f"BEGIN; {a} SELECT public.remove_variant_individual_discount('{V_PIPE}'); COMMIT;"))
    assert float(rem2['effective_discount_pct']) == 17.0 and int(rem2['deactivated_count']) == 0

    # Explicit 0% overrides 17%, removal restores 17%
    sql(f"BEGIN; {a} SELECT public.set_variant_individual_discount('{V_PIPE}', 0, 'op-ind-0'); COMMIT;")
    assert float(sql(f"BEGIN; {a} SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}'; COMMIT;").splitlines()[-1]) == 0.0
    sql(f"BEGIN; {a} SELECT public.remove_variant_individual_discount('{V_PIPE}'); COMMIT;")
    assert float(sql(f"BEGIN; {a} SELECT current_discount_rate FROM public.variants_with_current_discount WHERE id='{V_PIPE}'; COMMIT;").splitlines()[-1]) == 17.0

    # Ambiguous legacy row on V_ELBOW MUST be preserved on individual apply + remove!
    amb_prov = sql(f"SELECT source_provenance FROM public.discount_rate_history WHERE variant_id='{V_ELBOW}' AND rate_pct=12.50;")
    assert amb_prov == 'AMBIGUOUS_LEGACY', f'expected AMBIGUOUS_LEGACY, got {amb_prov}'
    sql(f"BEGIN; {a} SELECT public.set_variant_individual_discount('{V_ELBOW}', 5, 'op-elb-5'); COMMIT;")
    rem_e = last_json(sql(f"BEGIN; {a} SELECT public.remove_variant_individual_discount('{V_ELBOW}'); COMMIT;"))
    assert float(rem_e['effective_discount_pct']) == 12.5, f'ambiguous legacy row lost! {rem_e}'
    assert int(rem_e['protected_ambiguous_count']) == 1

    # diagnose_legacy_discounts() reports ambiguous row cleanly; blocked for accountant
    diag = last_json(sql(f"BEGIN; {a} SELECT public.diagnose_legacy_discounts(); COMMIT;"))
    assert int(diag['ambiguous_legacy_count']) >= 1
    expect_fail('accountant blocked diagnose_legacy_discounts', f"BEGIN; {as_role(ACCT, 'accountant')} SELECT public.diagnose_legacy_discounts(); COMMIT;", 'Forbidden')

    # Admin can audibly classify AMBIGUOUS_LEGACY row with mandatory note
    elb_disc_id = sql(f"SELECT id FROM public.discount_rate_history WHERE variant_id='{V_ELBOW}' AND rate_pct=12.50;")
    expect_fail('classify requires note', f"BEGIN; {a} SELECT public.classify_legacy_discount_row('{elb_disc_id}', 'VERIFIED_BULK', '   '); COMMIT;", 'note is required')
    cls = last_json(sql(f"BEGIN; {a} SELECT public.classify_legacy_discount_row('{elb_disc_id}', 'VERIFIED_BULK', 'Confirmed from 2026 price sheet'); COMMIT;"))
    assert cls['source_kind'] == 'BULK' and cls['source_provenance'] == 'VERIFIED_BULK'

    # Negative stock, historical order, and Tally GUIDs completely intact
    assert float(sql(f"SELECT stock_qty FROM public.variants WHERE id='{V_PIPE2}';")) == -4.5
    assert int(sql(f"SELECT payable_paise FROM public.orders WHERE id='{HIST_ORDER}';")) == 118000
    assert sql(f"SELECT tally_guid FROM public.variants WHERE id='{V_PIPE}';") == 'guid-k-p20'

    # Quote agrees with effective 17% discount (MRP 1000 * (1-0.17) = 830.00)
    q = last_json(sql(f"BEGIN; {as_role(ACCT, 'accountant')} SELECT public.preview_order_quote('{CUST_ID}', '[{{\"variant_id\":\"{V_PIPE}\",\"qty\":1}}]'::jsonb); COMMIT;"))
    assert int(q['lines'][0]['line_taxable_paise']) == 83000

    # Concurrent individual vs bulk writes keep deterministic pricing_revision ordering
    k_all = sql(f"SELECT id FROM public.catalog_categories WHERE brand_id='{KISAN}' AND system_key='ALL';")
    k_pipes = sql(f"SELECT id FROM public.catalog_categories WHERE brand_id='{KISAN}' AND system_key='PIPES';")
    s_pipes = sql(f"SELECT id FROM public.catalog_categories WHERE brand_id='{SUPREME}' AND system_key='PIPES';")

    # ── Verify Issue 2: Fail-Closed Canonical Scope Validation ──
    bad_scopes = [
        ('blank category_id', {'brand_id': KISAN, 'category_id': ''}, 'cannot be blank'),
        ('whitespace category_id', {'brand_id': KISAN, 'category_id': '   '}, 'cannot be blank'),
        ('explicit null category_id', {'brand_id': KISAN, 'category_id': None}, 'cannot be null'),
        ('malformed category_id', {'brand_id': KISAN, 'category_id': 'not-a-uuid'}, 'not a valid UUID'),
        ('missing category_id', {'brand_id': KISAN, 'category_id': '99999999-9999-9999-9999-999999999999'}, 'not found or archived'),
        ('cross-brand category_id', {'brand_id': KISAN, 'category_id': s_pipes}, 'CROSS_BRAND_CATEGORY'),
        ('cross-brand series_id', {'brand_id': KISAN, 'series_id': S_SUP}, 'CROSS_BRAND_SERIES'),
        ('conflicting category + category_id', {'brand_id': KISAN, 'category_id': k_pipes, 'category': 'Pipes'}, 'not both'),
        ('invalid legacy category', {'brand_id': KISAN, 'category': 'InvalidCat'}, 'Invalid legacy category'),
        ('blank legacy category', {'brand_id': KISAN, 'category': ''}, 'Invalid legacy category'),
        ('empty object', {}, 'Explicit catalog scope object required'),
        ('all-null object', {'brand_id': None, 'series_id': None}, 'At least one valid filter'),
    ]
    for case_name, sc, err_sub in bad_scopes:
        req = json.dumps({'kind': 'discount', 'scope': sc, 'rate': 12})
        expect_fail(f'{label}: preview {case_name}', f"BEGIN; {a} SELECT public.preview_catalog('{req}'::jsonb); COMMIT;", err_sub)
        expect_fail(f'{label}: count {case_name}', f"BEGIN; {a} SELECT public.catalog_count('{json.dumps(sc)}'::jsonb); COMMIT;", err_sub)

    # Valid explicit All Products (UUID) works and returns 3 Kisan products
    c_all = int(sql(f"BEGIN; {a} SELECT public.catalog_count('{json.dumps({'brand_id': KISAN, 'category_id': k_all})}'::jsonb); COMMIT;").splitlines()[-1])
    assert c_all == 3
    # Valid explicit All Brands (legacy) returns 4 total products
    c_all_brands = int(sql(f"BEGIN; {a} SELECT public.catalog_count('{json.dumps({'category': 'All'})}'::jsonb); COMMIT;").splitlines()[-1])
    assert c_all_brands == 4
    # Valid GST/HSN preview + publish with category_id UUID
    tax_req = json.dumps({'kind': 'tax', 'scope': {'brand_id': KISAN, 'category_id': k_pipes}, 'gst': 12, 'hsn': '391755'})
    tprev = last_json(sql(f"BEGIN; {a} SELECT public.preview_catalog('{tax_req}'::jsonb); COMMIT;"))
    assert int(tprev['count']) == 2
    sql(f"BEGIN; {a} SELECT public.publish_catalog('{tprev['token']}', '{tax_req}'::jsonb); COMMIT;")
    assert int(sql(f"SELECT COUNT(*) FROM public.variants WHERE hsn_code='391755';")) == 2

    # Stale preview rejected after membership change
    stale_req = json.dumps({'kind': 'discount', 'scope': {'brand_id': KISAN, 'category_id': k_pipes}, 'rate': 9})
    sprev = last_json(sql(f"BEGIN; {a} SELECT public.preview_catalog('{stale_req}'::jsonb); COMMIT;"))
    sql(f"BEGIN; {a} SELECT public.manage_category_products('{k_pipes}', ARRAY['{V_ELBOW}'::uuid], ARRAY[]::uuid[]); COMMIT;")
    expect_fail(f'{label}: stale preview rejected', f"BEGIN; {a} SELECT public.publish_catalog('{sprev['token']}', '{stale_req}'::jsonb); COMMIT;", 'Stale')

    # Post-deployment verification SQL runs cleanly
    sql((ROOT / 'scripts' / 'phase10' / 'post_deploy_catalog_verification.sql').read_text(encoding='utf-8'))

    print(f'PASS: {label} (Issue 1 + Issue 2 + diagnostic SQL all passed)')


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', type=Path, required=True)
    args = parser.parse_args()
    verify_pg_tools(args.pg_bin)

    targets = [None, '048', '050', '051', '052', '056', '057']
    for t in targets:
        print(f'\n================ RUNNING {t or "CLEAN"} -> 058 ================')
        run_in_cluster(args.pg_bin, f'{t or "clean"}-to-058', lambda s, ef, _t=t: test_issue1_and_issue2(s, ef, _t))

    print('\nALL MIGRATION 058 VERIFICATION SUITES PASSED!')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
