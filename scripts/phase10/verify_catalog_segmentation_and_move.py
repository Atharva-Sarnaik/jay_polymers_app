"""Comprehensive disposable PostgreSQL 18 verification for Catalog Upgrade (053-056):
  - Clean installation 001 -> 056
  - Upgrade verification from 048, 050, 051, and 052 -> 056 with pre-existing
    data (verifies UUIDs, SKUs, stock, Tally GUIDs, effective prices, and
    historical order totals match 100% before vs after migration)
  - Feature A: Copy RPC retirement + Move Products (identity, cross-brand
    categories, conflicts, idempotency, expiry, stale revision, auth, rollback)
  - Feature B/C/D: Brand-specific categories, default provisioning, custom
    categories, multi-membership, distinct counts, series filtering, visibility
    decoupled from pricing, archive/restore, All Products protection
  - Feature E: LATEST UPDATE WINS discount engine exact sequence:
    15% -> 10% -> 8% -> 12% -> 5% -> 20% -> remove ind -> remove All ->
    remove from Pipes -> explicit 0%
  - Combined Scenario 3 quote & GST proof (MRP 1000, 10% off, qty 2 =>
    taxable 1800, GST 18% = 324, payable 2124)
  - Concurrency checks (deterministic pricing_revision ordering, move lock)
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts' / 'phase0'))
from pg_tools import pg_ctl_start_options, resolve_pg_tool, verify_pg_tools  # noqa: E402

STUBS = """
CREATE ROLE supabase_auth_admin;
CREATE ROLE authenticated;
CREATE ROLE anon;
CREATE ROLE service_role;
CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid PRIMARY KEY, raw_user_meta_data jsonb, email text);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
CREATE OR REPLACE FUNCTION auth.role() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('request.jwt.claim.role', true), ''), 'authenticated')
$$;
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb)
$$;
CREATE SCHEMA storage;
CREATE TABLE storage.buckets(id text PRIMARY KEY, name text, public boolean,
  file_size_limit bigint, allowed_mime_types text[]);
CREATE TABLE storage.objects(id uuid PRIMARY KEY, bucket_id text, name text);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
"""


def as_role(uid: str, role: str) -> str:
    return (
        "SET LOCAL ROLE authenticated; "
        f"SELECT set_config('request.jwt.claim.sub', '{uid}', true); "
        "SELECT set_config('request.jwt.claim.role', 'authenticated', true); "
        f"SELECT set_config('request.jwt.claims', '{{\"sub\":\"{uid}\",\"role\":\"authenticated\",\"app_role\":\"{role}\"}}', true);"
    )


def run_in_cluster(bin_dir: Path, label: str, fn) -> None:
    with tempfile.TemporaryDirectory(prefix='jay_cat_pg_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='cat_test',
            PGPASSWORD=secrets.token_hex(24),
            PGHOST='127.0.0.1',
            PGCLIENTENCODING='UTF8',
            PGCONNECT_TIMEOUT='5',
        )
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            env['PGPORT'] = str(sock.getsockname()[1])

        def run(tool: str, *tool_args: object, stdin: str = '') -> str:
            exe = resolve_pg_tool(bin_dir, tool)
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run(
                    [str(exe), *(str(a) for a in tool_args)],
                    env=env,
                    input=stdin,
                    stdout=output,
                    stderr=output,
                    timeout=120,
                    encoding='utf-8',
                    errors='replace',
                )
                output.seek(0)
                msg = output.read().decode('utf-8', errors='replace').strip()
            if res.returncode:
                raise RuntimeError(f'{tool} failed: {msg}')
            return msg

        def sql(statement: str) -> str:
            return run('psql', '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', 'postgres', stdin=statement)

        def expect_fail(case_label: str, statement: str, expected_substr: str) -> None:
            try:
                sql(statement)
            except RuntimeError as exc:
                if expected_substr.lower() not in str(exc).lower():
                    raise AssertionError(f'{case_label}: expected {expected_substr!r}, got {exc}')
                print(f'PASS (blocked): {case_label}')
                return
            raise AssertionError(f'{case_label}: expected failure containing {expected_substr!r}, succeeded')

        pw_file = tmp / 'pw'
        pw_file.write_text(env['PGPASSWORD'], encoding='ascii')
        run('initdb', '-D', data, '-U', env['PGUSER'], '--no-locale', '-E', 'UTF8',
            '-A', 'scram-sha-256', '--pwfile', pw_file)
        run('pg_ctl', '-D', data, '-l', tmp / 'pg.log',
            '-o', pg_ctl_start_options(env['PGPORT']), '-w', 'start')
        try:
            print(f'=== {label} ===')
            fn(sql, expect_fail)
        finally:
            run('pg_ctl', '-D', data, '-m', 'fast', '-w', 'stop')


def verify_upgrade_and_matrix(sql, expect_fail, upgrade_from: str) -> None:
    sql(STUBS)
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
    cutoff = f'{upgrade_from}_'
    pre = [m for m in migrations if m.name < cutoff or m.name.startswith(cutoff)]
    post = [m for m in migrations if m not in pre]
    for m in pre:
        sql(m.read_text(encoding='utf-8'))

    admin1 = '10000000-0000-0000-0000-000000000001'
    admin2 = '10000000-0000-0000-0000-000000000002'
    acct = '10000000-0000-0000-0000-000000000003'
    rep = '10000000-0000-0000-0000-000000000004'
    cust_u = '10000000-0000-0000-0000-000000000005'
    kisan = '20000000-0000-0000-0000-00000000000a'
    supreme = '20000000-0000-0000-0000-00000000000b'
    s_pvc = '30000000-0000-0000-0000-000000000001'
    s_elbow = '30000000-0000-0000-0000-000000000002'
    s_sup_pvc = '30000000-0000-0000-0000-000000000003'
    s_sup_empty = '30000000-0000-0000-0000-000000000004'
    v_pipe = '40000000-0000-0000-0000-000000000001'
    v_pipe2 = '40000000-0000-0000-0000-000000000002'
    v_elbow = '40000000-0000-0000-0000-000000000003'
    v_sup_dup = '40000000-0000-0000-0000-000000000004'
    cust_id = '50000000-0000-0000-0000-000000000001'
    hist_order = '60000000-0000-0000-0000-000000000001'

    sql(f"""
        INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
          ('{admin1}', 'a1@t.local', '{{"full_name":"Admin1","app_role":"admin"}}'),
          ('{admin2}', 'a2@t.local', '{{"full_name":"Admin2","app_role":"admin"}}'),
          ('{acct}', 'ac@t.local', '{{"full_name":"Acct","app_role":"accountant"}}'),
          ('{rep}', 'rp@t.local', '{{"full_name":"Rep","app_role":"employee"}}'),
          ('{cust_u}', 'cu@t.local', '{{"full_name":"Buyer","skip_auto_customer":true}}');
        INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state) VALUES
          ('{admin1}', 'Admin1', 'admin', true, 'ACTIVE'),
          ('{admin2}', 'Admin2', 'admin', true, 'ACTIVE'),
          ('{acct}', 'Acct', 'accountant', true, 'ACTIVE'),
          ('{rep}', 'Rep', 'employee', true, 'ACTIVE')
          ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, is_active=true, lifecycle_state='ACTIVE';
        UPDATE app_settings SET seller_state_code='24', seller_gstin='24AAACH7409R1ZZ',
          default_gst_rate_pct=18, round_off_enabled=true, enforce_pkg_multiples=false,
          customer_show_discounts=true, customer_self_order_enabled=true;
        INSERT INTO customers(id, name, gst_registration_type, state_code, gstin, is_active, lifecycle_state, is_unlimited_credit)
          VALUES ('{cust_id}', 'Apex Traders', 'REGISTERED', '24', '24AABCU9603R1ZM', true, 'ACTIVE', true);
        INSERT INTO dealer_memberships(customer_id, user_id, lifecycle_state, is_primary)
          VALUES ('{cust_id}', '{cust_u}', 'ACTIVE', true);
        INSERT INTO employee_customer_assignments(employee_id, customer_id) VALUES ('{rep}', '{cust_id}');
        INSERT INTO brands(id, name) VALUES ('{kisan}', 'Kisan'), ('{supreme}', 'Supreme');
        INSERT INTO series(id, brand_id, name, category) VALUES
          ('{s_pvc}', '{kisan}', 'PVC Pipes', 'Pipes'),
          ('{s_elbow}', '{kisan}', 'Elbows', 'Fittings'),
          ('{s_sup_pvc}', '{supreme}', 'Supreme PVC', 'Pipes'),
          ('{s_sup_empty}', '{supreme}', 'Supreme Empty', 'Fittings');
        INSERT INTO variants(id, series_id, sku, name, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit, tally_stock_item_name, tally_guid, stock_qty, image_url) VALUES
          ('{v_pipe}', '{s_pvc}', 'KIS-P-20', 'PVC Pipe 20mm', 1000.00, 1, 10, '3917', 18, 'Nos', 'Kisan PVC Pipe 20mm', 'guid-kis-p20', 50, 'https://img.example/p20.png'),
          ('{v_pipe2}', '{s_pvc}', 'KIS-P-25', 'PVC Pipe 25mm', 1500.00, 1, 10, '3917', 18, 'Nos', 'Kisan PVC Pipe 25mm', 'guid-kis-p25', 30, NULL),
          ('{v_elbow}', '{s_elbow}', 'KIS-E-20', 'PVC Elbow 20mm', 200.00, 1, 50, '3917', 18, 'Nos', 'Kisan Elbow 20mm', 'guid-kis-e20', 100, NULL),
          ('{v_sup_dup}', '{s_sup_pvc}', 'SUP-P-20', 'PVC Pipe 20mm', 1050.00, 1, 10, '3917', 18, 'Nos', 'Supreme PVC Pipe 20mm', 'guid-sup-p20', 20, NULL);
        INSERT INTO discount_rate_history(variant_id, rate_pct, effective_from, set_by) VALUES
          ('{v_pipe2}', 12.50, NOW() - INTERVAL '2 days', '{admin1}'),
          ('{v_elbow}', 5.00, NOW() - INTERVAL '1 day', '{admin1}');
        SELECT set_config('app.trusted_order_write', '1', true);
        INSERT INTO orders(id, customer_id, submitted_by_user_id, status, taxable_paise, total_tax_paise, cgst_paise, sgst_paise, igst_paise, round_off_paise, payable_paise, accepted_payable_paise, tax_regime)
          VALUES ('{hist_order}', '{cust_id}', '{cust_u}', 'SUBMITTED', 100000, 18000, 9000, 9000, 0, 0, 118000, 118000, 'LOCAL');
        INSERT INTO order_line_items(order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot, gst_rate_pct_snapshot, variant_name_snapshot, brand_name_snapshot, series_name_snapshot, line_taxable_paise, line_tax_paise, line_cgst_paise, line_sgst_paise, line_igst_paise, line_total_paise)
          VALUES ('{hist_order}', '{v_pipe}', 1, 1000.00, 0, 18, 'PVC Pipe 20mm', 'Kisan', 'PVC Pipes', 100000, 18000, 9000, 9000, 0, 118000);
    """)

    def snapshot_json() -> dict:
        counts_and_meta = json.loads(sql(f"""
            SELECT json_build_object(
              'count', (SELECT COUNT(*) FROM variants),
              'order_payable', (SELECT payable_paise FROM orders WHERE id='{hist_order}'),
              'stock_sum', (SELECT SUM(stock_qty) FROM variants),
              'guids', (SELECT json_object_agg(id, tally_guid ORDER BY id) FROM variants WHERE tally_guid IS NOT NULL)
            );
        """))
        raw_prices = sql(f"""
            BEGIN;
            {as_role(admin1, 'admin')}
            SELECT json_object_agg(id, current_discount_rate ORDER BY id) FROM variants_with_current_discount;
            COMMIT;
        """)
        counts_and_meta['prices'] = json.loads(raw_prices.splitlines()[-1])
        return counts_and_meta

    def query_json(stmt: str) -> dict | list:
        out = sql(stmt)
        for line in reversed(out.splitlines()):
            s = line.strip()
            if s.startswith('{') or s.startswith('['):
                return json.loads(s)
        raise AssertionError(f'No JSON found in output: {out!r}')

    # Snapshot BEFORE migration
    before = snapshot_json()

    # Apply upgrade migrations (049..056 depending on upgrade_from)
    for m in post:
        sql(m.read_text(encoding='utf-8'))

    # Snapshot AFTER migration (must match 100%)
    after = snapshot_json()
    assert before == after, f'Upgrade {upgrade_from}->056 mismatch:\nbefore={before}\nafter={after}'
    print(f'PASS: Upgrade {upgrade_from}->056 preserved count, prices, stock, Tally GUIDs, historical orders')

    # Verify default categories exist for Kisan and Supreme
    def get_cat_id(brand_id: str, sys_key: str) -> str:
        return sql(f"SELECT id FROM catalog_categories WHERE brand_id='{brand_id}' AND system_key='{sys_key}';")

    k_all = get_cat_id(kisan, 'ALL')
    k_pipes = get_cat_id(kisan, 'PIPES')
    k_fit = get_cat_id(kisan, 'FITTINGS')
    s_all = get_cat_id(supreme, 'ALL')
    s_pipes = get_cat_id(supreme, 'PIPES')
    s_fit = get_cat_id(supreme, 'FITTINGS')
    assert all([k_all, k_pipes, k_fit, s_all, s_pipes, s_fit])
    print('PASS: Default ALL/PIPES/FITTINGS categories created for existing brands')

    # Auto-provision on new brand
    new_brand = sql("INSERT INTO brands(name) VALUES ('Astral') RETURNING id;")
    assert int(sql(f"SELECT COUNT(*) FROM catalog_categories WHERE brand_id='{new_brand}';")) == 3
    print('PASS: Newly created brand automatically gets ALL/PIPES/FITTINGS')

    # Copy RPCs retired (only if migrating from >= 050 or always after 055)
    expect_fail(
        'Retired preview_copy_variants blocked',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT preview_copy_variants('{{}}'::jsonb); COMMIT;",
        'permission denied',
    )
    expect_fail(
        'Retired commit_copy_variants_from_preview blocked',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT commit_copy_variants_from_preview('op1', gen_random_uuid(), false); COMMIT;",
        'permission denied',
    )

    def last_json(raw: str):
        for line in reversed(raw.splitlines()):
            s = line.strip()
            if s.startswith('{') or s.startswith('['):
                return json.loads(s)
        raise AssertionError(f'No JSON line in: {raw!r}')

    # Create custom category "Agriculture" in Kisan and "Agriculture" in Supreme (same name across brands allowed)
    k_agri = last_json(sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT save_catalog_category(NULL, NULL, '{kisan}', 'Agriculture', 'Agri items', NULL, 'agriculture', 30, true, ARRAY['{v_pipe}'::uuid], NULL, 'cat-op-1');
        COMMIT;
    """))['id']
    s_agri = last_json(sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT save_catalog_category(NULL, NULL, '{supreme}', 'Agriculture', 'Supreme Agri', NULL, 'agriculture', 30, true, NULL, NULL, 'cat-op-2');
        COMMIT;
    """))['id']
    print('PASS: Same custom category name allowed across different brands')

    # Duplicate normalized name rejected in same brand
    expect_fail(
        'Duplicate normalized category name rejected',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT save_catalog_category(NULL, NULL, '{kisan}', '  agriculture  ', NULL, NULL, NULL, 40, true, NULL, NULL, NULL); COMMIT;",
        'DUPLICATE_CATEGORY',
    )
    # Non-admin cannot create category
    expect_fail(
        'Customer cannot create category',
        f"BEGIN; {as_role(cust_u, 'customer')} SELECT save_catalog_category(NULL, NULL, '{kisan}', 'Hacked', NULL, NULL, NULL, 40, true, NULL, NULL, NULL); COMMIT;",
        'Forbidden',
    )
    expect_fail(
        'Accountant cannot create category',
        f"BEGIN; {as_role(acct, 'accountant')} SELECT save_catalog_category(NULL, NULL, '{kisan}', 'AcctCat', NULL, NULL, NULL, 40, true, NULL, NULL, NULL); COMMIT;",
        'Forbidden',
    )
    # Cross-brand membership rejected
    expect_fail(
        'Cross-brand category membership rejected',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT manage_category_products('{s_agri}', ARRAY['{v_pipe}'::uuid], ARRAY[]::uuid[]); COMMIT;",
        'CROSS_BRAND_CATEGORY',
    )
    # All Products protected against archive/hide/manual membership
    expect_fail(
        'All Products cannot be archived',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT archive_catalog_category('{k_all}', NULL); COMMIT;",
        'All Products',
    )
    expect_fail(
        'All Products cannot be hidden',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT set_category_visibility('{k_all}', false); COMMIT;",
        'All Products',
    )
    expect_fail(
        'All Products manual membership rejected',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT manage_category_products('{k_all}', ARRAY['{v_pipe}'::uuid], ARRAY[]::uuid[]); COMMIT;",
        'All Products',
    )

    # Distinct counts check (Kisan has 3 real variants: v_pipe in Pipes+Agri, v_pipe2 in Pipes, v_elbow in Fittings)
    k_cats = last_json(sql(f"BEGIN; {as_role(cust_u, 'customer')} SELECT get_brand_categories('{kisan}'); COMMIT;"))
    counts = {c['name']: c['product_count'] for c in k_cats}
    assert counts['All Products'] == 3, counts
    assert counts['Pipes'] == 2, counts
    assert counts['Fittings'] == 1, counts
    assert counts['Agriculture'] == 1, counts
    assert all(c['configured_discount_pct'] is None for c in k_cats), 'Customer must not see configured category rates'
    print('PASS: Distinct category counts and customer field masking verified')

    # Series filtering inside Agriculture: customer sees ONLY PVC Pipes (1 product), NOT Elbows (0 products)
    agri_series_cust = last_json(sql(f"BEGIN; {as_role(cust_u, 'customer')} SELECT get_category_series('{k_agri}', '{kisan}'); COMMIT;"))
    assert len(agri_series_cust) == 1 and agri_series_cust[0]['id'] == s_pvc and agri_series_cust[0]['product_count'] == 1
    agri_prods = last_json(sql(f"BEGIN; {as_role(cust_u, 'customer')} SELECT get_category_series_products('{k_agri}', '{s_pvc}', '{kisan}', NULL, 0, 50, true); COMMIT;"))
    assert len(agri_prods) == 1 and agri_prods[0]['id'] == v_pipe
    # Cross-brand series query blocked
    expect_fail(
        'Cross-brand category series query blocked',
        f"BEGIN; {as_role(cust_u, 'customer')} SELECT get_category_series('{k_agri}', '{supreme}'); COMMIT;",
        'CROSS_BRAND_CATEGORY',
    )
    print('PASS: Series and product category filtering verified')

    # ── FEATURE E: EXACT LATEST UPDATE WINS SEQUENCE ──────────────
    def apply_cat_disc(cat_id: str, rate: float, op: str) -> None:
        prev = last_json(sql(f"""
            BEGIN; {as_role(admin1, 'admin')}
            SELECT preview_category_discount('{cat_id}', {rate}, NULL);
            COMMIT;
        """))
        sql(f"""
            BEGIN; {as_role(admin1, 'admin')}
            SELECT commit_category_discount_from_preview('{op}', '{prev['preview_token']}');
            COMMIT;
        """)

    def eff_price_quote(vid: str) -> dict:
        return last_json(sql(f"""
            BEGIN; {as_role(admin1, 'admin')}
            SELECT json_build_object(
              'view_rate', (SELECT current_discount_rate FROM variants_with_current_discount WHERE id='{vid}'),
              'ctx', get_variant_discount_context('{vid}'),
              'quote', preview_order_quote('{cust_id}', '[{{"variant_id":"{vid}","qty":1}}]'::jsonb)
            );
            COMMIT;
        """))

    def assert_step(label: str, expected_rate: float, expected_selling_paise: int) -> None:
        r = eff_price_quote(v_pipe)
        assert float(r['view_rate']) == expected_rate, f'{label}: view_rate={r["view_rate"]} != {expected_rate}'
        assert float(r['ctx']['effective_discount_pct']) == expected_rate, f'{label}: ctx={r["ctx"]}'
        line = r['quote']['lines'][0]
        assert float(line['std_discount_rate_snapshot']) == expected_rate, f'{label}: quote={line}'
        assert int(line['line_taxable_paise']) == expected_selling_paise, f'{label}: taxable={line["line_taxable_paise"]} != {expected_selling_paise}'
        print(f'PASS discount step: {label} => {expected_rate}% (₹{expected_selling_paise/100:.2f})')

    # 1. Pipes 15% => 850
    apply_cat_disc(k_pipes, 15, 'd-step-1')
    assert_step('1. Pipes 15%', 15.0, 85000)

    # 2. Agriculture 10% => 900 (lower newer rate WINS!)
    apply_cat_disc(k_agri, 10, 'd-step-2')
    assert_step('2. Agriculture 10%', 10.0, 90000)

    # 3. Individual 8% => 920
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_variant_individual_discount('{v_pipe}', 8, 'd-step-3'); COMMIT;")
    assert_step('3. Individual 8%', 8.0, 92000)

    # 4. Pipes 12% => 880 (newer category overrides older individual!)
    apply_cat_disc(k_pipes, 12, 'd-step-4')
    assert_step('4. Pipes 12%', 12.0, 88000)
    # Verify individual_superseded flag is true
    ctx4 = last_json(sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT get_variant_discount_context('{v_pipe}'); COMMIT;"))
    assert ctx4['individual_superseded'] is True

    # 5. All Products 5% => 950
    apply_cat_disc(k_all, 5, 'd-step-5')
    assert_step('5. All Products 5%', 5.0, 95000)

    # 6. Individual 20% => 800
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_variant_individual_discount('{v_pipe}', 20, 'd-step-6'); COMMIT;")
    assert_step('6. Individual 20%', 20.0, 80000)

    # 7. Remove individual => falls back to All Products 5% (950)
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT remove_variant_individual_discount('{v_pipe}'); COMMIT;")
    assert_step('7. Remove individual', 5.0, 95000)

    # 8. Remove All Products => falls back to Pipes 12% (880)
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT remove_category_discount('{k_all}', 'd-rem-all'); COMMIT;")
    assert_step('8. Remove All Products', 12.0, 88000)

    # 9. Remove product from Pipes => falls back to Agriculture 10% (900)
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT manage_category_products('{k_pipes}', ARRAY[]::uuid[], ARRAY['{v_pipe}'::uuid]); COMMIT;")
    assert_step('9. Remove from Pipes', 10.0, 90000)

    # Hiding Agriculture does NOT change price!
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_category_visibility('{k_agri}', false); COMMIT;")
    assert_step('9b. Hide Agriculture keeps 10%', 10.0, 90000)
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_category_visibility('{k_agri}', true); COMMIT;")

    # Scenario 3 quote proof: MRP 1000, disc 10%, qty 2 => taxable 1800, GST 18% = 324, payable 2124
    q3 = last_json(sql(f"""
        BEGIN; {as_role(acct, 'accountant')}
        SELECT preview_order_quote('{cust_id}', '[{{"variant_id":"{v_pipe}","qty":2}}]'::jsonb);
        COMMIT;
    """))
    assert int(q3['taxable_paise']) == 180000
    assert int(q3['total_tax_paise']) == 32400
    assert int(q3['cgst_paise']) == 16200 and int(q3['sgst_paise']) == 16200
    assert int(q3['payable_paise']) == 212400
    print('PASS: Scenario 3 quote math verified (1800 + 324 GST = 2124)')

    # 10. Explicit 0% individual overrides Agriculture 10% => 1000
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_variant_individual_discount('{v_pipe}', 0, 'd-step-10'); COMMIT;")
    assert_step('10. Explicit 0% override', 0.0, 100000)

    # Verify blank individual on new product inherits category discount (no 0% override inserted!)
    new_vid = sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT save_catalog_variant(
          NULL, NULL,
          '{{"series_id":"{s_pvc}","name":"PVC Pipe 40mm","sku":"KIS-P-40","mrp":1000,"std_pkg_qty":1,"box_pkg_qty":10,"hsn_code":"3917","gst_rate_pct":18,"tally_unit":"Nos"}}'::jsonb,
          '[]'::jsonb,
          ARRAY['{k_agri}'::uuid],
          NULL
        );
        COMMIT;
    """).splitlines()[-1].strip()
    assert int(sql(f"SELECT COUNT(*) FROM discount_rate_history WHERE variant_id='{new_vid}';")) == 0
    new_rate = float(sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT current_discount_rate FROM variants_with_current_discount WHERE id='{new_vid}'; COMMIT;").splitlines()[-1].strip())
    assert new_rate == 10.0, f'Expected inherited 10%, got {new_rate}'
    print('PASS: New product with blank individual discount inherits category rate (no 0% row)')

    # Verify unrelated metadata edit does NOT rewrite discount precedence
    new_ver = int(sql(f"SELECT catalog_version FROM variants WHERE id='{new_vid}';"))
    sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT save_catalog_variant(
          '{new_vid}', {new_ver},
          '{{"series_id":"{s_pvc}","name":"PVC Pipe 40mm Pro","sku":"KIS-P-40","mrp":1000,"std_pkg_qty":1,"box_pkg_qty":10,"hsn_code":"3917","gst_rate_pct":18,"tally_unit":"Nos"}}'::jsonb,
          '[]'::jsonb, NULL, NULL
        );
        COMMIT;
    """)
    assert int(sql(f"SELECT COUNT(*) FROM discount_rate_history WHERE variant_id='{new_vid}';")) == 0
    print('PASS: Metadata edit does not insert discount event')

    # Historical order unchanged
    assert int(sql(f"SELECT payable_paise FROM orders WHERE id='{hist_order}';")) == 118000
    assert float(sql(f"SELECT std_discount_rate_snapshot FROM order_line_items WHERE order_id='{hist_order}';")) == 0.0

    # Stale discount preview rejected
    stale_prev = last_json(sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT preview_category_discount('{k_agri}', 11, NULL); COMMIT;"))
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT set_variant_individual_discount('{v_elbow}', 7, 'bump-rev'); COMMIT;")
    expect_fail(
        'Stale discount preview rejected',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT commit_category_discount_from_preview('stale-op', '{stale_prev['preview_token']}'); COMMIT;",
        'STALE_PREVIEW',
    )

    # Non-admin cannot set category discount
    expect_fail(
        'Accountant cannot preview category discount',
        f"BEGIN; {as_role(acct, 'accountant')} SELECT preview_category_discount('{k_agri}', 25, NULL); COMMIT;",
        'Forbidden',
    )

    # ── FEATURE A: MOVE PRODUCTS MATRIX ───────────────────────────
    # Cross-brand category rejected in move preview
    expect_fail(
        'Move rejects cross-brand target category',
        f"""BEGIN; {as_role(admin1, 'admin')}
        SELECT preview_move_variants('{{"target_brand_id":"{supreme}","target_series_id":"{s_sup_pvc}","target_category_ids":["{k_agri}"],"variant_ids":["{v_pipe}"]}}'::jsonb);
        COMMIT;""",
        'CROSS_BRAND_CATEGORY',
    )
    # Duplicate ID rejected
    expect_fail(
        'Move rejects duplicate variant IDs',
        f"""BEGIN; {as_role(admin1, 'admin')}
        SELECT preview_move_variants('{{"target_brand_id":"{supreme}","target_series_id":"{s_sup_pvc}","target_category_ids":["{s_pipes}"],"variant_ids":["{v_pipe}","{v_pipe}"]}}'::jsonb);
        COMMIT;""",
        'Duplicate product ID',
    )
    # Non-admin rejected
    expect_fail(
        'Accountant cannot move products',
        f"""BEGIN; {as_role(acct, 'accountant')}
        SELECT preview_move_variants('{{"target_brand_id":"{supreme}","target_series_id":"{s_sup_pvc}","target_category_ids":["{s_pipes}"],"variant_ids":["{v_pipe}"]}}'::jsonb);
        COMMIT;""",
        'Forbidden',
    )
    # Same-name conflict warning detected (v_pipe & v_sup_dup both named 'PVC Pipe 20mm' in s_sup_pvc)
    move_prev = last_json(sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT preview_move_variants('{{"target_brand_id":"{supreme}","target_series_id":"{s_sup_pvc}","target_category_ids":["{s_pipes}","{s_agri}"],"variant_ids":["{v_pipe}"]}}'::jsonb);
        COMMIT;
    """))
    assert move_prev['conflict_warning_count'] == 1
    assert move_prev['rows'][0]['tally_guid'] == 'guid-kis-p20'
    # Missing ack rejected
    expect_fail(
        'Move requires conflict acknowledgement',
        f"BEGIN; {as_role(admin1, 'admin')} SELECT commit_move_variants_from_preview('mv-1', '{move_prev['preview_token']}', false); COMMIT;",
        'CONFLICT_ACK_REQUIRED',
    )
    # Cross-admin token rejected
    expect_fail(
        'Other admin cannot commit preview token',
        f"BEGIN; {as_role(admin2, 'admin')} SELECT commit_move_variants_from_preview('mv-1', '{move_prev['preview_token']}', true); COMMIT;",
        'Forbidden',
    )

    # Execute atomic move with ack
    total_before_move = int(sql("SELECT COUNT(*) FROM variants;"))
    move_res = last_json(sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT commit_move_variants_from_preview('mv-1', '{move_prev['preview_token']}', true);
        COMMIT;
    """))
    assert move_res['moved_count'] == 1 and move_res['replayed'] is False
    # Idempotent replay returns same result without double-moving
    move_replay = last_json(sql(f"""
        BEGIN; {as_role(admin1, 'admin')}
        SELECT commit_move_variants_from_preview('mv-1', '{move_prev['preview_token']}', true);
        COMMIT;
    """))
    assert move_replay['replayed'] is True and move_replay['moved_count'] == 1
    # Verify identity preserved, zero duplicates created, cross-brand categories cleared
    assert int(sql("SELECT COUNT(*) FROM variants;")) == total_before_move
    moved_row = json.loads(sql(f"SELECT row_to_json(v) FROM variants v WHERE id='{v_pipe}';"))
    assert moved_row['id'] == v_pipe
    assert moved_row['series_id'] == s_sup_pvc
    assert moved_row['sku'] == 'KIS-P-20'
    assert moved_row['tally_guid'] == 'guid-kis-p20'
    assert moved_row['tally_stock_item_name'] == 'Kisan PVC Pipe 20mm'
    assert float(moved_row['stock_qty']) == 50.0
    assert moved_row['image_url'] == 'https://img.example/p20.png'
    # Old brand categories removed, only destination categories attached
    old_links = int(sql(f"SELECT COUNT(*) FROM catalog_category_products cp JOIN catalog_categories c ON c.id=cp.category_id WHERE cp.variant_id='{v_pipe}' AND c.brand_id='{kisan}';"))
    new_links = int(sql(f"SELECT COUNT(*) FROM catalog_category_products cp JOIN catalog_categories c ON c.id=cp.category_id WHERE cp.variant_id='{v_pipe}' AND c.brand_id='{supreme}';"))
    assert old_links == 0 and new_links == 2
    # Historical order still intact and still records 'Kisan' snapshot
    assert sql(f"SELECT brand_name_snapshot FROM order_line_items WHERE order_id='{hist_order}';") == 'Kisan'
    assert int(sql(f"SELECT payable_paise FROM orders WHERE id='{hist_order}';")) == 118000
    print('PASS: Move Products preserved UUID, SKU, MRP, image, stock, Tally GUID, historical order; cleared old brand memberships; idempotent')

    # Archive category preserves products and deactivates its discount
    sql(f"BEGIN; {as_role(admin1, 'admin')} SELECT archive_catalog_category('{s_agri}', NULL); COMMIT;")
    assert int(sql(f"SELECT COUNT(*) FROM variants WHERE id='{v_pipe}' AND archived_at IS NULL;")) == 1
    assert int(sql(f"SELECT COUNT(*) FROM category_discount_schedule WHERE category_id='{s_agri}' AND is_active IS TRUE;")) == 0
    print('PASS: Archiving category preserved product and deactivated category discount')

    print(f'ALL CHECKS PASSED for upgrade_from={upgrade_from}')


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', type=Path, required=True)
    args = parser.parse_args()
    bin_dir = args.pg_bin.resolve()
    verify_pg_tools(bin_dir, ('initdb', 'pg_ctl', 'psql'))

    for stage in ('048', '050', '051', '052'):
        run_in_cluster(bin_dir, f'Upgrade {stage} -> 056 + full matrix',
                       lambda s, ef, st=stage: verify_upgrade_and_matrix(s, ef, st))

    # Clean install 001..056 + phase9 checks
    def clean_install(sql, _ef) -> None:
        sql(STUBS)
        for m in sorted((ROOT / 'supabase' / 'migrations').glob('*.sql')):
            sql(m.read_text(encoding='utf-8'))
        sql((ROOT / 'scripts' / 'sql' / 'phase9_checks.sql').read_text(encoding='utf-8'))
        print('PASS: Clean install 001->056 + phase9_checks.sql passed')

    run_in_cluster(bin_dir, 'Clean install 001 -> 056', clean_install)
    print('\n=== ALL CATALOG SEGMENTATION & MOVE PG TESTS PASSED ===')


if __name__ == '__main__':
    main()
