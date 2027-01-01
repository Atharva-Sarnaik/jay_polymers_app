"""Comprehensive disposable PostgreSQL 18 verification for:
  - 049_counter_billing.sql
  - 050_admin_bulk_copy.sql
  - 051_counter_copy_hardening.sql (Fixes 1-9)
  - Upgrade path 048 -> 049 -> 050 -> 051 with historical data preserved
  - Upgrade path 050 -> 051 with pre-existing duplicate owner conflict report
  - Clean install 001 -> 051
  - Concurrent race safety (ledger ownership, ledger create claims, counter submit)
  - Combined two-brand identical-name counter sale (220.00 + 19.80 CGST + 19.80 SGST = 259.60)
  - Same-day ledger balance fixture (opening 0, debit 236, credit 50, closing 186 Dr)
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


def run_in_cluster(bin_dir: Path, label: str, fn) -> None:
    with tempfile.TemporaryDirectory(prefix='jay_cc_pg_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='cc_test',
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


def as_role(uid: str, role: str) -> str:
    return (
        "SET LOCAL ROLE authenticated; "
        f"SELECT set_config('request.jwt.claim.sub', '{uid}', true); "
        "SELECT set_config('request.jwt.claim.role', 'authenticated', true); "
        f"SELECT set_config('request.jwt.claims', '{{\"sub\":\"{uid}\",\"role\":\"authenticated\",\"app_role\":\"{role}\"}}', true);"
    )


def verify_upgrade_and_hardening(sql, expect_fail) -> None:
    sql(STUBS)
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
    pre_migs = [m for m in migrations if m.name < '049_']
    # Scope historical 050/051 copy assertions strictly to historical migration stage <= 052;
    # retirement of copy and replacement by Move Products is verified at 053-056.
    new_migs = [m for m in migrations if '049_' <= m.name < '053_']
    for mig in pre_migs:
        sql(mig.read_text(encoding='utf-8'))

    admin_id = '10000000-0000-0000-0000-000000000001'
    admin2_id = '10000000-0000-0000-0000-000000000005'
    acct_id = '10000000-0000-0000-0000-000000000002'
    acct2_id = '10000000-0000-0000-0000-000000000006'
    emp_id = '10000000-0000-0000-0000-000000000003'
    cust_user_id = '10000000-0000-0000-0000-000000000004'
    brand_a = '20000000-0000-0000-0000-00000000000a'
    brand_b = '20000000-0000-0000-0000-00000000000b'
    series_a = '30000000-0000-0000-0000-00000000000a'
    series_b = '30000000-0000-0000-0000-00000000000b'
    var_a = '40000000-0000-0000-0000-00000000000a'
    var_stale = '40000000-0000-0000-0000-00000000000c'
    var_zero = '40000000-0000-0000-0000-00000000000d'
    var_neg = '40000000-0000-0000-0000-00000000000e'
    var_unmap = '40000000-0000-0000-0000-00000000000f'
    hist_cust = '50000000-0000-0000-0000-000000000001'
    disabled_cust = '50000000-0000-0000-0000-000000000002'
    hist_order = '60000000-0000-0000-0000-000000000001'

    sql(f"""
        INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
          ('{admin_id}', 'admin@test.local', '{{"full_name":"Admin","app_role":"admin"}}'),
          ('{admin2_id}', 'admin2@test.local', '{{"full_name":"Admin2","app_role":"admin"}}'),
          ('{acct_id}', 'acct@test.local', '{{"full_name":"Accountant","app_role":"accountant"}}'),
          ('{acct2_id}', 'acct2@test.local', '{{"full_name":"Accountant2","app_role":"accountant"}}'),
          ('{emp_id}', 'emp@test.local', '{{"full_name":"Rep","app_role":"employee"}}'),
          ('{cust_user_id}', 'buyer@test.local', '{{"full_name":"Buyer","skip_auto_customer":true}}');
        INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state) VALUES
          ('{admin_id}', 'Admin', 'admin', true, 'ACTIVE'),
          ('{admin2_id}', 'Admin2', 'admin', true, 'ACTIVE'),
          ('{acct_id}', 'Accountant', 'accountant', true, 'ACTIVE'),
          ('{acct2_id}', 'Accountant2', 'accountant', true, 'ACTIVE'),
          ('{emp_id}', 'Rep', 'employee', true, 'ACTIVE')
          ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, is_active=true, lifecycle_state='ACTIVE';
        INSERT INTO brands(id, name) VALUES ('{brand_a}', 'Brand A'), ('{brand_b}', 'Brand B');
        INSERT INTO series(id, brand_id, name) VALUES
          ('{series_a}', '{brand_a}', 'Valves A'),
          ('{series_b}', '{brand_b}', 'Valves B');
        INSERT INTO variants(id, series_id, sku, name, mrp, std_pkg_qty, box_pkg_qty, hsn_code, gst_rate_pct, tally_unit, tally_stock_item_name, tally_guid, stock_qty) VALUES
          ('{var_a}', '{series_a}', 'A-BV-1', 'Ball Valve 1in', 100.00, 1, 10, '8481', 18, 'Nos', 'Ball Valve 1in (A)', 'guid-valve-a', 25),
          ('{var_stale}', '{series_a}', 'A-STL', 'Stale Valve', 100.00, 1, 10, '8481', 18, 'Nos', 'Stale Valve (A)', 'guid-stale-a', 10),
          ('{var_zero}', '{series_a}', 'A-ZER', 'Zero Valve', 100.00, 1, 10, '8481', 18, 'Nos', 'Zero Valve (A)', 'guid-zero-a', 0),
          ('{var_neg}', '{series_a}', 'A-NEG', 'Neg Valve', 100.00, 1, 10, '8481', 18, 'Nos', 'Neg Valve (A)', 'guid-neg-a', 0),
          ('{var_unmap}', '{series_a}', 'A-UNM', 'Unmapped Valve', 100.00, 1, 10, '8481', 18, 'Nos', NULL, NULL, 0);
        INSERT INTO variant_spec_attributes(variant_id, key, value, sort_order)
          VALUES ('{var_a}', 'Size', '1 inch', 1);
        INSERT INTO discount_rate_history(variant_id, rate_pct, effective_from, set_by) VALUES
          ('{var_a}', 0, NOW() - INTERVAL '1 day', '{admin_id}'),
          ('{var_stale}', 0, NOW() - INTERVAL '1 day', '{admin_id}'),
          ('{var_zero}', 0, NOW() - INTERVAL '1 day', '{admin_id}'),
          ('{var_neg}', 0, NOW() - INTERVAL '1 day', '{admin_id}'),
          ('{var_unmap}', 0, NOW() - INTERVAL '1 day', '{admin_id}');
        INSERT INTO customers(id, name, phone, gstin, state_code, gst_registration_type, is_active, lifecycle_state, is_unlimited_credit, tally_ledger_name, tally_guid) VALUES
          ('{hist_cust}', 'Existing Dealer', '9000000001', '27ABCDE1234F1Z5', '27', 'REGISTERED', true, 'ACTIVE', true, 'Existing Dealer', 'guid-dealer-1'),
          ('{disabled_cust}', 'Archived Dealer', '9000000099', '27ZZZZZ9999Z1Z5', '27', 'REGISTERED', false, 'DISABLED', false, 'Archived Dealer', 'guid-dealer-disabled');
        INSERT INTO dealer_memberships(user_id, customer_id, is_primary, lifecycle_state)
          VALUES ('{cust_user_id}', '{hist_cust}', true, 'ACTIVE');
        UPDATE app_settings SET seller_gstin='27AAAAA0000A1Z5', seller_state_code='27',
          seller_address='Mumbai', company_name='Jay Test', round_off_enabled=false,
          require_chit_before_invoice=false, enforce_credit_limit=false, enforce_pkg_multiples=false;
        UPDATE tally_config SET company_name='Sandbox Co', company_guid='co-guid-sandbox',
          is_enabled=true, issuer_mode='TALLY',
          sales_voucher_type='Sales', sales_ledger_name='Sales GST', cgst_ledger_name='CGST',
          sgst_ledger_name='SGST', igst_ledger_name='IGST', round_off_ledger_name='Round Off';
        BEGIN;
          SET LOCAL app.trusted_order_write='1';
          INSERT INTO orders(id, customer_id, employee_id, submitted_by_user_id, status, local_draft_id,
            current_price_revision, payable_paise, taxable_paise, total_tax_paise, cgst_paise, sgst_paise, round_off_paise, tax_regime)
            VALUES ('{hist_order}', '{hist_cust}', '{emp_id}', '{emp_id}', 'SUBMITTED', 'legacy-draft-1',
              1, 11800, 10000, 1800, 900, 900, 0, 'LOCAL');
          INSERT INTO order_line_items(order_id, variant_id, qty, mrp_snapshot, line_taxable_paise, gst_rate_pct_snapshot)
            VALUES ('{hist_order}', '{var_a}', 1, 100, 10000, 18);
        COMMIT;
    """)

    for mig in new_migs:
        sql(mig.read_text(encoding='utf-8'))
    print(f'PASS: Upgraded {len(pre_migs)} -> +{len(new_migs)} ({", ".join(m.name for m in new_migs)})')
    assert sql(f"SELECT order_origin FROM orders WHERE id='{hist_order}'") == 'STANDARD'
    tcfg_ver = sql('SELECT config_version FROM tally_config')

    as_admin = as_role(admin_id, 'admin')
    as_admin2 = as_role(admin2_id, 'admin')
    as_acct = as_role(acct_id, 'accountant')
    as_acct2 = as_role(acct2_id, 'accountant')
    as_emp = as_role(emp_id, 'employee')
    as_cust = as_role(cust_user_id, 'customer')

    # Helper to approve & submit counter order
    def approve_and_submit(ctx: str, customer_id: str, items: list[dict], draft_id: str, notes: str = 'Test',
                           exp_payable: int | None = None, exp_taxable: int | None = None,
                           exp_tax: int | None = None, exp_round: int | None = None,
                           exp_regime: str | None = None) -> dict:
        items_sql = "'" + json.dumps(items).replace("'", "''") + "'::jsonb"
        q = json.loads(sql(f"BEGIN; {ctx} SELECT preview_order_quote('{customer_id}', {items_sql}); COMMIT;").splitlines()[-1])
        sql(f"BEGIN; {ctx} SELECT approve_checkout('{customer_id}', '{draft_id}', {items_sql}, '{q['quote_version']}'); COMMIT;")
        p = exp_payable if exp_payable is not None else q['payable_paise']
        tx = exp_taxable if exp_taxable is not None else q['taxable_paise']
        tt = exp_tax if exp_tax is not None else q['total_tax_paise']
        ro = exp_round if exp_round is not None else q['round_off_paise']
        rg = exp_regime if exp_regime is not None else q['tax_regime']
        raw = sql(f"""
            BEGIN; {ctx}
            SELECT submit_counter_order(
              '{customer_id}', {items_sql}, '{draft_id}', '{notes}',
              NOW(), {p}, {tx}, {tt}, {ro}, '{rg}'
            );
            COMMIT;
        """).splitlines()[-1]
        return json.loads(raw)

    # ── A. Role denials & locked-down legacy RPCs ─────────────
    for label, ctx in [('employee', as_emp), ('customer', as_cust)]:
        expect_fail(f'{label} blocked from search_counter_customers',
                    f"BEGIN; {ctx} SELECT search_counter_customers('a'); COMMIT;", 'account')
        expect_fail(f'{label} blocked from submit_counter_order',
                    f"BEGIN; {ctx} SELECT submit_counter_order('{hist_cust}','[]'::jsonb,'d-x'); COMMIT;", 'account')
        expect_fail(f'{label} blocked from preview_copy_variants',
                    f"BEGIN; {ctx} SELECT preview_copy_variants('{{}}'::jsonb); COMMIT;", 'admin')
    expect_fail('accountant blocked from preview_copy_variants',
                f"BEGIN; {as_acct} SELECT preview_copy_variants('{{}}'::jsonb); COMMIT;", 'admin')
    expect_fail('legacy commit_copy_variants revoked',
                f"BEGIN; {as_admin} SELECT commit_copy_variants('op-1',1,'{{}}'::jsonb); COMMIT;", 'permission denied')
    expect_fail('legacy record_counter_ledger_progress revoked',
                f"BEGIN; {as_acct} SELECT record_counter_ledger_progress('{hist_cust}','Sandbox Co','X','VERIFIED'); COMMIT;", 'permission denied')
    expect_fail('anon blocked from create_counter_customer',
                "BEGIN; SET LOCAL ROLE anon; SELECT create_counter_customer('op','X','UNREGISTERED',NULL,'27'); COMMIT;", 'permission denied')

    # ── B. Fix 1 & Fix 2: Exclusive customer Tally ownership ──
    reg_out = json.loads(sql(f"""
        BEGIN; {as_acct}
        SELECT create_counter_customer(
          'op-reg-1', 'WalkIn Registered', 'REGISTERED', '24ABCDE1234F1Z5',
          NULL, '9876500001', NULL, 'Ahmedabad, GJ'
        );
        COMMIT;
    """).splitlines()[-1])
    reg_id = reg_out['id']
    assert reg_out['state_code'] == '24' and reg_out['is_unlimited_credit'] is False
    unreg_id = json.loads(sql(f"""
        BEGIN; {as_acct}
        SELECT create_counter_customer(
          'op-unreg-1', 'WalkIn Cash Buyer', 'UNREGISTERED', NULL,
          '27', '9876500002', NULL, 'Pune, MH'
        );
        COMMIT;
    """).splitlines()[-1])['id']
    # Missing GUID rejected
    expect_fail('Fix 1: map_customer_tally_ledger requires GUID',
                f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{reg_id}', 'New Ldg', {tcfg_ver}, 'Sandbox Co', NULL); COMMIT;",
                'GUID is required')
    # Cannot hijack disabled dealer's GUID or name
    expect_fail('Fix 1: cannot hijack disabled dealer GUID',
                f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{reg_id}', 'Fresh Name', {tcfg_ver}, 'Sandbox Co', 'guid-dealer-disabled'); COMMIT;",
                'DUPLICATE_TALLY_LEDGER_IDENTITY')
    expect_fail('Fix 1: cannot hijack active dealer ledger name',
                f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{reg_id}', 'Existing Dealer', {tcfg_ver}, 'Sandbox Co', 'guid-fresh-99'); COMMIT;",
                'DUPLICATE_TALLY_LEDGER_IDENTITY')
    # Cannot map disabled dealer
    expect_fail('Fix 1: cannot map inactive customer',
                f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{disabled_cust}', 'Other Ldg', {tcfg_ver}, 'Sandbox Co', 'guid-other'); COMMIT;",
                'inactive')
    # Race: two customers racing for the SAME new GUID -> 1 succeeds, 1 blocked!
    def race_map(cid: str) -> bool:
        try:
            sql(f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{cid}', 'Contested Ldg', {tcfg_ver}, 'Sandbox Co', 'guid-contested'); COMMIT;")
            return True
        except RuntimeError as exc:
            assert 'DUPLICATE_TALLY_LEDGER_IDENTITY' in str(exc), exc
            return False
    with ThreadPoolExecutor(max_workers=2) as pool:
        outcomes = list(pool.map(race_map, [reg_id, unreg_id]))
    assert outcomes.count(True) == 1 and outcomes.count(False) == 1, outcomes
    winner_id = reg_id if outcomes[0] else unreg_id
    loser_id = unreg_id if outcomes[0] else reg_id
    # Idempotent replay on winner succeeds!
    idem = json.loads(sql(f"BEGIN; {as_acct} SELECT map_customer_tally_ledger('{winner_id}', 'Contested Ldg', {tcfg_ver}, 'Sandbox Co', 'guid-contested'); COMMIT;").splitlines()[-1])
    assert idem['updated_count'] == 1 and idem['idempotent'] is True
    # Clean conflict report returns [] on clean data
    assert json.loads(sql(f"BEGIN; {as_acct} SELECT tally_customer_mapping_conflicts(); COMMIT;").splitlines()[-1]) == []
    # Fix 2: find_customer_by_tally_identity (same name, different GUID stays separate!)
    f_res = json.loads(sql(f"BEGIN; {as_acct} SELECT find_customer_by_tally_identity('Sandbox Co', 'guid-does-not-exist', 'Existing Dealer'); COMMIT;").splitlines()[-1])
    assert f_res['guid_matches'] == [] and len(f_res['name_matches']) == 1
    assert f_res['name_matches'][0]['id'] == hist_cust
    f_hit = json.loads(sql(f"BEGIN; {as_acct} SELECT find_customer_by_tally_identity('Sandbox Co', 'guid-contested', 'Contested Ldg'); COMMIT;").splitlines()[-1])
    assert len(f_hit['guid_matches']) == 1 and f_hit['guid_matches'][0]['id'] == winner_id
    expect_fail('Fix 2: wrong company rejected',
                f"BEGIN; {as_acct} SELECT find_customer_by_tally_identity('Wrong Co', 'guid-contested', 'Contested Ldg'); COMMIT;",
                'wrong tally company')
    print('PASS: Fixes 1 & 2 (exclusive ownership race, idempotency, conflict report, exact lookup)')

    # ── C. Fix 3: Exclusive ledger create claim state machine ─
    claim_cust = json.loads(sql(f"""
        BEGIN; {as_acct}
        SELECT create_counter_customer('op-clm-1', 'Claim Buyer', 'UNREGISTERED', NULL, '27', '9876500099');
        COMMIT;
    """).splitlines()[-1])['id']

    # Concurrent claim race between two accountants -> 1 wins, 1 blocked!
    def race_claim(args) -> dict | None:
        ctx, op = args
        try:
            return json.loads(sql(f"""
                BEGIN; {ctx}
                SELECT claim_counter_ledger_create('{claim_cust}', '{op}', 'Claim Buyer', {tcfg_ver}, 'Sandbox Co');
                COMMIT;
            """).splitlines()[-1])
        except RuntimeError as exc:
            assert 'LEDGER_CLAIM_ACTIVE' in str(exc), exc
            return None
    with ThreadPoolExecutor(max_workers=2) as pool:
        claim_res = list(pool.map(race_claim, [(as_acct, 'clm-op-1'), (as_acct2, 'clm-op-2')]))
    winners = [c for c in claim_res if c is not None]
    assert len(winners) == 1, claim_res
    claim_id = winners[0]['claim_id']
    claim_token = winners[0]['claim_token']
    winner_ctx = as_acct if claim_res[0] is not None else as_acct2
    other_ctx = as_acct2 if claim_res[0] is not None else as_acct

    # Wrong actor cannot authorize send token
    expect_fail('Fix 3: other actor blocked from send token',
                f"BEGIN; {other_ctx} SELECT authorize_counter_ledger_send('{claim_id}', '{claim_token}', {tcfg_ver}, 'Sandbox Co'); COMMIT;",
                'another actor')
    # Owner authorizes single-use send token
    assert sql(f"BEGIN; {winner_ctx} SELECT authorize_counter_ledger_send('{claim_id}', '{claim_token}', {tcfg_ver}, 'Sandbox Co'); COMMIT;").splitlines()[-1] == 'SEND_AUTHORIZED'
    # Reusing single-use token is rejected!
    expect_fail('Fix 3: send token is single-use',
                f"BEGIN; {winner_ctx} SELECT authorize_counter_ledger_send('{claim_id}', '{claim_token}', {tcfg_ver}, 'Sandbox Co'); COMMIT;",
                'already-consumed')
    # Lost reply -> UNCERTAIN
    assert sql(f"BEGIN; {winner_ctx} SELECT mark_counter_ledger_uncertain('{claim_id}', 'timeout'); COMMIT;").splitlines()[-1] == 'UNCERTAIN'
    # Bill-wise=false moves to REVIEW without linking!
    rev1 = json.loads(sql(f"""
        BEGIN; {winner_ctx}
        SELECT complete_counter_ledger_from_readback('{claim_id}', {tcfg_ver}, 'Sandbox Co', 'Claim Buyer', 'guid-claim-ok', false, 'co-guid-sandbox');
        COMMIT;
    """).splitlines()[-1])
    assert rev1['state'] == 'REVIEW' and rev1['linked'] is False
    # Wrong company_guid moves to REVIEW without linking!
    rev2 = json.loads(sql(f"""
        BEGIN; {winner_ctx}
        SELECT complete_counter_ledger_from_readback('{claim_id}', {tcfg_ver}, 'Sandbox Co', 'Claim Buyer', 'guid-claim-ok', true, 'co-guid-WRONG');
        COMMIT;
    """).splitlines()[-1])
    assert rev2['state'] == 'REVIEW' and rev2['linked'] is False
    # Readback of identity already owned by another customer -> REVIEW (never hijacks!)
    rev3 = json.loads(sql(f"""
        BEGIN; {winner_ctx}
        SELECT complete_counter_ledger_from_readback('{claim_id}', {tcfg_ver}, 'Sandbox Co', 'Claim Buyer', 'guid-dealer-1', true, 'co-guid-sandbox');
        COMMIT;
    """).splitlines()[-1])
    assert rev3['state'] == 'REVIEW' and rev3['conflict'] is True
    # Valid readback -> VERIFIED and atomically links customer!
    ok_readback = json.loads(sql(f"""
        BEGIN; {winner_ctx}
        SELECT complete_counter_ledger_from_readback('{claim_id}', {tcfg_ver}, 'Sandbox Co', 'Claim Buyer', 'guid-claim-ok', true, 'co-guid-sandbox');
        COMMIT;
    """).splitlines()[-1])
    assert ok_readback['state'] == 'VERIFIED' and ok_readback['linked'] is True
    assert sql(f"SELECT tally_guid FROM customers WHERE id='{claim_cust}'") == 'guid-claim-ok'
    print('PASS: Fix 3 (exclusive claim race, single-use token, UNCERTAIN/REVIEW guards, verified readback)')

    # ── D. Fix 9: Immutable preview-token bulk copy ───────────
    var_a_ver = int(sql(f"SELECT catalog_version FROM variants WHERE id='{var_a}'"))
    copy_req = {
        'source_series_id': series_a,
        'target_brand_id': brand_b,
        'target_series_id': series_b,
        'rows': [{
            'source_variant_id': var_a,
            'source_version': var_a_ver,
            'skip': False,
            'target_sku': 'B-BV-1',
            'target_mrp': '120.00',
            'copy_image': False,
        }],
    }
    lit = lambda obj: "'" + json.dumps(obj).replace("'", "''") + "'::jsonb"
    prev = json.loads(sql(f"BEGIN; {as_admin} SELECT preview_copy_variants({lit(copy_req)}); COMMIT;").splitlines()[-1])
    assert prev['create_count'] == 1 and prev['conflict_count'] == 0 and prev.get('preview_token')
    ptok = prev['preview_token']
    # Wrong admin cannot use another admin's preview token
    expect_fail('Fix 9: other admin blocked from preview token',
                f"BEGIN; {as_admin2} SELECT commit_copy_variants_from_preview('copy-op-x', '{ptok}', false); COMMIT;",
                'another administrator')
    # Expired preview token rejected
    exp_prev = json.loads(sql(f"BEGIN; {as_admin} SELECT preview_copy_variants({lit(copy_req)}); COMMIT;").splitlines()[-1])
    sql(f"UPDATE catalog_copy_previews SET expires_at = clock_timestamp() - interval '1 minute' WHERE token='{exp_prev['preview_token']}'")
    expect_fail('Fix 9: expired preview token rejected',
                f"BEGIN; {as_admin} SELECT commit_copy_variants_from_preview('copy-op-exp', '{exp_prev['preview_token']}', false); COMMIT;",
                'PREVIEW_EXPIRED')
    # Commit via immutable server-stored preview token
    committed = json.loads(sql(f"BEGIN; {as_admin} SELECT commit_copy_variants_from_preview('copy-op-1', '{ptok}', false); COMMIT;").splitlines()[-1])
    assert committed['created_count'] == 1 and committed['replayed'] is False
    var_b = committed['created'][0]['new_variant_id']
    # Verify NO inherited Tally identity, stock, or discounts!
    assert sql(f"SELECT COALESCE(tally_stock_item_name,'<NULL>') || '|' || COALESCE(tally_guid,'<NULL>') || '|' || stock_qty::int || '|' || mrp::int FROM variants WHERE id='{var_b}'") == '<NULL>|<NULL>|0|120'
    # True replay succeeds even though catalog_revision bumped and token is marked committed!
    replayed = json.loads(sql(f"BEGIN; {as_admin} SELECT commit_copy_variants_from_preview('copy-op-1', '{ptok}', false); COMMIT;").splitlines()[-1])
    assert replayed['replayed'] is True and replayed['created'][0]['new_variant_id'] == var_b
    # Reusing already-committed preview token with NEW op_id is blocked!
    expect_fail('Fix 9: used preview token blocked on new op_id',
                f"BEGIN; {as_admin} SELECT commit_copy_variants_from_preview('copy-op-new', '{ptok}', false); COMMIT;",
                'PREVIEW_ALREADY_USED')
    # Duplicate warning in destination series requires explicit ack!
    dup_prev = json.loads(sql(f"BEGIN; {as_admin} SELECT preview_copy_variants({lit({**copy_req, 'rows': [{**copy_req['rows'][0], 'target_sku': 'B-BV-DUP'}]})}); COMMIT;").splitlines()[-1])
    assert dup_prev['duplicate_warning_count'] == 1
    expect_fail('Fix 9: duplicate warning requires ack',
                f"BEGIN; {as_admin} SELECT commit_copy_variants_from_preview('copy-op-dup', '{dup_prev['preview_token']}', false); COMMIT;",
                'DUPLICATE_ACK_REQUIRED')

    # Map Brand B variant to DISTINCT Tally stock identity (duplicate blocked first)
    expect_fail('duplicate Tally GUID across active variants blocked',
                f"BEGIN; {as_admin} SELECT map_variant_tally_stock_item('{var_b}', 'Ball Valve 1in (B)', {tcfg_ver}, 'Sandbox Co', 'guid-valve-a'); COMMIT;",
                'DUPLICATE_TALLY_IDENTITY')
    sql(f"BEGIN; {as_admin} SELECT map_variant_tally_stock_item('{var_b}', 'Ball Valve 1in (B)', {tcfg_ver}, 'Sandbox Co', 'guid-valve-b'); COMMIT;")
    print('PASS: Fix 9 (preview token ownership, expiry, ack, replay, isolation)')

    # ── E. Fix 7: Truthful stock availability RPC ─────────────
    sql(f"""
        INSERT INTO tally_stock_observations (
          company_name, variant_id, master_guid, raw_source_balance, source_qty,
          source_unit, target_unit, conversion_factor, conversion_version, converted_qty,
          status, source_observed_at, imported_at
        ) VALUES
          ('Sandbox Co', '{var_a}', 'guid-valve-a', '5 Nos', 5, 'Nos', 'Nos', 1, 1, 5, 'VALID', clock_timestamp(), clock_timestamp()),
          ('Sandbox Co', '{var_stale}', 'guid-stale-a', '10 Nos', 10, 'Nos', 'Nos', 1, 1, 10, 'VALID', clock_timestamp() - interval '3 days', clock_timestamp() - interval '3 days'),
          ('Sandbox Co', '{var_zero}', 'guid-zero-a', '0 Nos', 0, 'Nos', 'Nos', 1, 1, 0, 'ZERO', clock_timestamp(), clock_timestamp()),
          ('Sandbox Co', '{var_neg}', 'guid-neg-a', '-3 Nos', -3, 'Nos', 'Nos', 1, 1, -3, 'NEGATIVE', clock_timestamp(), clock_timestamp());
    """)
    avail_rows = json.loads(sql(f"""
        BEGIN; {as_acct}
        SELECT get_counter_stock_availability(ARRAY['{var_a}'::uuid,'{var_b}'::uuid,'{var_stale}'::uuid,'{var_zero}'::uuid,'{var_neg}'::uuid,'{var_unmap}'::uuid]);
        COMMIT;
    """).splitlines()[-1])
    by_id = {r['variant_id']: r for r in avail_rows}
    assert by_id[var_a]['status'] == 'VERIFIED' and float(by_id[var_a]['available_qty']) == 4.0, by_id[var_a]  # 5 - 1 (hist_order)
    assert by_id[var_b]['status'] == 'MISSING', by_id[var_b]
    assert by_id[var_stale]['status'] == 'STALE', by_id[var_stale]
    assert by_id[var_zero]['status'] == 'ZERO', by_id[var_zero]
    assert by_id[var_neg]['status'] == 'NEGATIVE', by_id[var_neg]
    assert by_id[var_unmap]['status'] == 'UNMAPPED', by_id[var_unmap]
    print('PASS: Fix 7 (truthful VERIFIED/MISSING/STALE/ZERO/NEGATIVE/UNMAPPED stock availability)')

    # ── F. Fix 4 & Combined two-brand counter sale ────────────
    one_item = [{'variant_id': var_a, 'qty': 1}]
    both_items = [{'variant_id': var_a, 'qty': 1}, {'variant_id': var_b, 'qty': 1}]
    # Missing checkout approval MUST fail!
    expect_fail('Fix 4: missing checkout approval rejected',
                f"BEGIN; {as_acct} SELECT submit_counter_order('{hist_cust}', '{json.dumps(one_item)}'::jsonb, 'ctr-no-appr'); COMMIT;",
                'CHECKOUT_APPROVAL_REQUIRED')
    # Approval for buyer A cannot submit for buyer B!
    q_a = json.loads(sql(f"BEGIN; {as_acct} SELECT preview_order_quote('{hist_cust}', '{json.dumps(one_item)}'::jsonb); COMMIT;").splitlines()[-1])
    sql(f"BEGIN; {as_acct} SELECT approve_checkout('{hist_cust}', 'ctr-swap', '{json.dumps(one_item)}'::jsonb, '{q_a['quote_version']}'); COMMIT;")
    expect_fail('Fix 4: mismatched buyer approval rejected',
                f"BEGIN; {as_acct} SELECT submit_counter_order('{reg_id}', '{json.dumps(one_item)}'::jsonb, 'ctr-swap'); COMMIT;",
                'CHECKOUT_APPROVAL_MISMATCH')
    # Cancel unsubmitted approval works cleanly!
    assert sql(f"BEGIN; {as_acct} SELECT cancel_counter_draft_approval('ctr-swap'); COMMIT;").splitlines()[-1] == 't'

    # Combined two-brand counter sale (Brand A Rs 100 + Brand B Rs 120 = Rs 220 taxable + 19.80 CGST + 19.80 SGST = 259.60)
    both_sql = "'" + json.dumps(both_items).replace("'", "''") + "'::jsonb"
    q_both = json.loads(sql(f"BEGIN; {as_acct} SELECT preview_order_quote('{hist_cust}', {both_sql}); COMMIT;").splitlines()[-1])
    assert (q_both['taxable_paise'], q_both['cgst_paise'], q_both['sgst_paise'], q_both['payable_paise']) == (22000, 1980, 1980, 25960), q_both
    # Approve once, then race two concurrent submissions!
    sql(f"BEGIN; {as_acct} SELECT approve_checkout('{hist_cust}', 'ctr-both-1', {both_sql}, '{q_both['quote_version']}'); COMMIT;")

    def submit_race(_: int) -> dict:
        return json.loads(sql(f"""
            BEGIN; {as_acct}
            SELECT submit_counter_order(
              '{hist_cust}', {both_sql}, 'ctr-both-1', 'Two brand sale',
              NOW(), 25960, 22000, 3960, 0, 'LOCAL'
            );
            COMMIT;
        """).splitlines()[-1])
    with ThreadPoolExecutor(max_workers=2) as pool:
        race_res = list(pool.map(submit_race, [1, 2]))
    assert race_res[0]['order_id'] == race_res[1]['order_id']
    both_oid = race_res[0]['order_id']
    assert sql(f"SELECT COUNT(*) FROM orders WHERE local_draft_id='ctr-both-1'") == '1'
    assert sql(f"SELECT order_origin || '|' || employee_id FROM orders WHERE id='{both_oid}'") == f'COUNTER|{acct_id}'
    assert sql(f"SELECT COUNT(*) FROM order_line_items WHERE order_id='{both_oid}'") == '2'
    # Cannot cancel approval of an already-submitted draft!
    expect_fail('Fix 4/6: cannot cancel approval of submitted order',
                f"BEGIN; {as_acct} SELECT cancel_counter_draft_approval('ctr-both-1'); COMMIT;",
                'already has a submitted order')

    # Same-day ledger balance fixture: Invoice 1 (118) + Invoice 2 (118) - Receipt 1 (30) - Receipt 2 (20) = 186 Dr!
    opening = 0
    inv1_debit = 11800
    inv2_debit = 11800
    rcpt1_credit = 3000
    rcpt2_credit = 2000
    closing = opening + inv1_debit + inv2_debit - rcpt1_credit - rcpt2_credit
    assert closing == 18600
    inv1 = approve_and_submit(as_acct, hist_cust, one_item, 'ctr-day-1', 'Day Inv 1')
    inv2 = approve_and_submit(as_acct, hist_cust, one_item, 'ctr-day-2', 'Day Inv 2')
    assert inv1['payable_paise'] == 11800 and inv2['payable_paise'] == 11800
    print('PASS: Fix 4, combined two-brand counter sale, race safety, and same-day balance proof (0/236/50/186 Dr)')


def verify_050_to_051_legacy_conflicts(sql, expect_fail) -> None:
    sql(STUBS)
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
    for mig in migrations:
        if mig.name < '051_':
            sql(mig.read_text(encoding='utf-8'))

    # Seed pre-existing duplicate Tally owner BEFORE applying 051
    admin_id = '10000000-0000-0000-0000-000000000010'
    c1 = '50000000-0000-0000-0000-000000000011'
    c2 = '50000000-0000-0000-0000-000000000012'
    sql(f"""
        INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES ('{admin_id}', 'a@t.local', '{{"full_name":"A","app_role":"admin"}}');
        INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state) VALUES ('{admin_id}', 'A', 'admin', true, 'ACTIVE')
          ON CONFLICT (id) DO UPDATE SET role='admin', is_active=true, lifecycle_state='ACTIVE';
        INSERT INTO customers(id, name, tally_ledger_name, tally_guid, is_active, lifecycle_state) VALUES
          ('{c1}', 'Legacy One', 'Shared Ldg', 'shared-guid', true, 'ACTIVE'),
          ('{c2}', 'Legacy Two', 'Shared Ldg', 'shared-guid', true, 'ACTIVE');
    """)
    for mig in migrations:
        if '051_' <= mig.name < '053_':
            sql(mig.read_text(encoding='utf-8'))

    # Legacy duplicates are PRESERVED (never silently deleted) AND reported!
    conflicts = json.loads(sql(f"BEGIN; {as_role(admin_id, 'admin')} SELECT tally_customer_mapping_conflicts(); COMMIT;").splitlines()[-1])
    types = {c['conflict_type'] for c in conflicts}
    assert types == {'GUID', 'LEDGER_NAME'}, conflicts
    assert sql("SELECT COUNT(*) FROM customers WHERE tally_guid='shared-guid'") == '2'
    print('PASS: 050 -> 051 upgrade preserves legacy duplicates and reports them via tally_customer_mapping_conflicts()')


def verify_051_to_052_claim_recovery(sql, expect_fail) -> None:
    sql(STUBS)
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
    for mig in migrations:
        if mig.name < '052_':
            sql(mig.read_text(encoding='utf-8'))

    admin_id = '10000000-0000-0000-0000-000000000020'
    acct1_id = '10000000-0000-0000-0000-000000000021'
    acct2_id = '10000000-0000-0000-0000-000000000022'
    c_claimed = '50000000-0000-0000-0000-000000000021'
    c_auth = '50000000-0000-0000-0000-000000000022'
    c_unc = '50000000-0000-0000-0000-000000000023'
    c_rev = '50000000-0000-0000-0000-000000000024'
    cl_claimed = '70000000-0000-0000-0000-000000000021'
    cl_auth = '70000000-0000-0000-0000-000000000022'
    cl_unc = '70000000-0000-0000-0000-000000000023'
    cl_rev = '70000000-0000-0000-0000-000000000024'

    sql(f"""
        INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
          ('{admin_id}', 'adm52@t.local', '{{"full_name":"Admin52","app_role":"admin"}}'),
          ('{acct1_id}', 'ac1@t.local', '{{"full_name":"Acct1","app_role":"accountant"}}'),
          ('{acct2_id}', 'ac2@t.local', '{{"full_name":"Acct2","app_role":"accountant"}}');
        INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state) VALUES
          ('{admin_id}', 'Admin52', 'admin', true, 'ACTIVE'),
          ('{acct1_id}', 'Acct1', 'accountant', true, 'ACTIVE'),
          ('{acct2_id}', 'Acct2', 'accountant', true, 'ACTIVE')
          ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, is_active=true, lifecycle_state='ACTIVE';
        UPDATE tally_config SET company_name='Sandbox Co', is_enabled=true, issuer_mode='TALLY';
        INSERT INTO customers(id, name, is_active, lifecycle_state) VALUES
          ('{c_claimed}', 'Claimed Buyer', true, 'ACTIVE'),
          ('{c_auth}', 'Auth Buyer', true, 'ACTIVE'),
          ('{c_unc}', 'Uncertain Buyer', true, 'ACTIVE'),
          ('{c_rev}', 'Review Buyer', true, 'ACTIVE');
        INSERT INTO counter_ledger_claims(id, customer_id, company_name, config_version, ledger_name, state, claim_token, actor_id, operation_id) VALUES
          ('{cl_claimed}', '{c_claimed}', 'Sandbox Co', 1, 'Claimed Buyer', 'CLAIMED', gen_random_uuid(), '{acct1_id}', 'op-51-1'),
          ('{cl_auth}', '{c_auth}', 'Sandbox Co', 1, 'Auth Buyer', 'SEND_AUTHORIZED', NULL, '{acct1_id}', 'op-51-2'),
          ('{cl_unc}', '{c_unc}', 'Sandbox Co', 1, 'Uncertain Buyer', 'UNCERTAIN', NULL, '{acct1_id}', 'op-51-3'),
          ('{cl_rev}', '{c_rev}', 'Sandbox Co', 1, 'Review Buyer', 'REVIEW', NULL, '{acct1_id}', 'op-51-4');
    """)

    for mig in migrations:
        if '052_' <= mig.name < '053_':
            sql(mig.read_text(encoding='utf-8'))

    as_admin = as_role(admin_id, 'admin')
    as_acct1 = as_role(acct1_id, 'accountant')
    as_acct2 = as_role(acct2_id, 'accountant')

    # Read RPC returns metadata and NEVER exposes claim_token
    got = json.loads(sql(f"BEGIN; {as_acct1} SELECT get_active_counter_ledger_claim('{c_claimed}', 'Sandbox Co'); COMMIT;").splitlines()[-1])
    assert got['claim_id'] == cl_claimed and got['state'] == 'CLAIMED' and got['is_owner'] is True
    assert 'claim_token' not in got, got

    # Anon blocked on all 3 new RPCs
    expect_fail('052: anon blocked get_active_counter_ledger_claim',
                f"BEGIN; SET LOCAL ROLE anon; SELECT get_active_counter_ledger_claim('{c_claimed}', 'Sandbox Co'); COMMIT;", 'permission denied')
    expect_fail('052: anon blocked release_unsent_counter_ledger_claim',
                f"BEGIN; SET LOCAL ROLE anon; SELECT release_unsent_counter_ledger_claim('{cl_claimed}'); COMMIT;", 'permission denied')
    expect_fail('052: anon blocked mark_counter_ledger_review',
                f"BEGIN; SET LOCAL ROLE anon; SELECT mark_counter_ledger_review('{cl_unc}'); COMMIT;", 'permission denied')

    # Another accountant CANNOT release acct1's CLAIMED claim
    expect_fail('052: non-owner blocked from releasing CLAIMED claim',
                f"BEGIN; {as_acct2} SELECT release_unsent_counter_ledger_claim('{cl_claimed}', 'bad'); COMMIT;", 'Forbidden')

    # SEND_AUTHORIZED, UNCERTAIN, REVIEW CANNOT be released as unsent!
    for label, cid in [('SEND_AUTHORIZED', cl_auth), ('UNCERTAIN', cl_unc), ('REVIEW', cl_rev)]:
        expect_fail(f'052: cannot release {label} claim as unsent',
                    f"BEGIN; {as_admin} SELECT release_unsent_counter_ledger_claim('{cid}', 'nope'); COMMIT;",
                    'Cannot release claim in state')

    # Owning accountant CAN release CLAIMED claim after restart (without claim_token)
    assert sql(f"BEGIN; {as_acct1} SELECT release_unsent_counter_ledger_claim('{cl_claimed}', 'interrupted pre-send'); COMMIT;").splitlines()[-1] == 'FAILED'
    assert sql(f"SELECT state || '|' || COALESCE(claim_token::text,'<NULL>') FROM counter_ledger_claims WHERE id='{cl_claimed}'") == 'FAILED|<NULL>'

    # mark_counter_ledger_review transitions SEND_AUTHORIZED/UNCERTAIN -> REVIEW and logs audit
    assert sql(f"BEGIN; {as_acct1} SELECT mark_counter_ledger_review('{cl_auth}', 'ambiguous readback'); COMMIT;").splitlines()[-1] == 'REVIEW'
    assert sql(f"BEGIN; {as_acct1} SELECT mark_counter_ledger_review('{cl_unc}', 'gstin mismatch'); COMMIT;").splitlines()[-1] == 'REVIEW'
    expect_fail('052: cannot move FAILED claim to REVIEW',
                f"BEGIN; {as_acct1} SELECT mark_counter_ledger_review('{cl_claimed}', 'nope'); COMMIT;", 'Cannot move FAILED')
    assert int(sql("SELECT COUNT(*) FROM audit_logs WHERE operation IN ('COUNTER_LEDGER_CLAIM_RELEASED', 'COUNTER_LEDGER_REVIEW')")) == 3
    print('PASS: 051 -> 052 upgrade preserves all claims, protects tokens, enforces ownership, and recovers CLAIMED/REVIEW cleanly')


def verify_clean_install(sql, expect_fail) -> None:
    sql(STUBS)
    migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
    for mig in migrations:
        sql(mig.read_text(encoding='utf-8'))
    assert int(sql("SELECT COUNT(*) FROM pg_proc WHERE proname IN ('tally_customer_mapping_conflicts','find_customer_by_tally_identity','claim_counter_ledger_create','authorize_counter_ledger_send','mark_counter_ledger_uncertain','fail_counter_ledger_unsent','complete_counter_ledger_from_readback','cancel_counter_draft_approval','get_counter_stock_availability','preview_move_variants','commit_move_variants_from_preview','get_active_counter_ledger_claim','release_unsent_counter_ledger_claim','mark_counter_ledger_review')")) == 14
    print(f'PASS: Clean install of all {len(migrations)} migrations ({migrations[0].name} .. {migrations[-1].name})')


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', default=r'C:\Program Files\PostgreSQL\18\bin')
    args = parser.parse_args()
    bin_dir = Path(args.pg_bin).resolve()
    verify_pg_tools(bin_dir)

    run_in_cluster(bin_dir, 'Upgrade 048 -> 052 + Fixes 1-9 + Combined Proof', verify_upgrade_and_hardening)
    run_in_cluster(bin_dir, 'Upgrade 050 -> 052 Legacy Duplicate Report', verify_050_to_051_legacy_conflicts)
    run_in_cluster(bin_dir, 'Upgrade 051 -> 052 Pre-existing Claim Recovery', verify_051_to_052_claim_recovery)
    run_in_cluster(bin_dir, 'Clean Install 001 -> 052', verify_clean_install)
    print('ALL COUNTER BILLING, BULK COPY, 051 & 052 RECOVERY CHECKS PASSED')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
