"""Phase 3 PostgreSQL verification on a disposable local cluster.
Tests B04, F01, F04, F05, F06, F07, F08, F09, F10, F13, F14, A09, O01
across migrations 001-030 (including 2-connection credit race).
"""
import argparse
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts' / 'phase0'))
from pg_tools import pg_ctl_start_options, verify_pg_tools

STUBS = """
CREATE ROLE supabase_auth_admin;
CREATE ROLE authenticated;
CREATE ROLE anon;
CREATE ROLE service_role;
CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid PRIMARY KEY, raw_user_meta_data jsonb, email text);
CREATE FUNCTION auth.jwt() RETURNS jsonb
  LANGUAGE sql STABLE AS $$ SELECT COALESCE(NULLIF(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
CREATE FUNCTION auth.uid() RETURNS uuid
  LANGUAGE sql STABLE AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
CREATE FUNCTION auth.role() RETURNS text
  LANGUAGE sql STABLE AS $$ SELECT NULLIF(current_setting('request.jwt.claim.role', true), '') $$;
CREATE SCHEMA storage;
CREATE TABLE storage.buckets(id text PRIMARY KEY, name text, public boolean,
  file_size_limit bigint, allowed_mime_types text[]);
CREATE TABLE storage.objects(id uuid PRIMARY KEY, bucket_id text, name text);
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', type=Path, required=True)
    args = parser.parse_args()
    bin_dir = args.pg_bin.resolve()
    pg_bins = verify_pg_tools(bin_dir, ('initdb', 'pg_ctl', 'psql'))

    with tempfile.TemporaryDirectory(prefix='jay_p3_pg_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(PGUSER='p3test', PGPASSWORD=secrets.token_hex(24),
                   PGHOST='127.0.0.1', PGCLIENTENCODING='UTF8', PGCONNECT_TIMEOUT='5')
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            env['PGPORT'] = str(sock.getsockname()[1])

        def run(tool, *tool_args, stdin=''):
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run([str(pg_bins.get(tool, bin_dir / tool)), *tool_args], env=env,
                                     input=stdin, stdout=output, stderr=output,
                                     timeout=90, encoding='utf-8', errors='replace')
                output.seek(0)
                msg = output.read().decode('utf-8', errors='replace').strip()
            if res.returncode:
                raise RuntimeError(f'{tool} failed: {msg}')
            return msg

        def sql(statement, db='postgres'):
            return run('psql', '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', db, stdin=statement)

        pw_file = tmp / 'pw.txt'
        pw_file.write_text(env['PGPASSWORD'], encoding='utf-8')
        run('initdb', '-D', str(data), '-U', env['PGUSER'], '--auth=scram-sha-256',
            f'--pwfile={pw_file}', '--encoding=UTF8', '--locale=C')
        run('pg_ctl', '-D', str(data), '-l', str(tmp / 'pg.log'),
            '-o', pg_ctl_start_options(env['PGPORT']), '-w', 'start')

        try:
            sql(STUBS)
            migs = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
            for m in migs:
                sql(m.read_text(encoding='utf-8'))

            admin_id = '10000000-0000-0000-0000-000000000001'
            acct_id  = '10000000-0000-0000-0000-000000000002'
            rep1_id  = '10000000-0000-0000-0000-000000000003'
            rep2_id  = '10000000-0000-0000-0000-000000000004'
            cust_u   = '10000000-0000-0000-0000-000000000005'
            dealer_a = '20000000-0000-0000-0000-000000000001'
            dealer_b = '20000000-0000-0000-0000-000000000002'
            brand_id = '30000000-0000-0000-0000-000000000001'
            ser_id   = '30000000-0000-0000-0000-000000000002'
            v_100    = '40000000-0000-0000-0000-000000000001'
            v_odd    = '40000000-0000-0000-0000-000000000002'
            v_pack12 = '40000000-0000-0000-0000-000000000003'
            v_fut    = '40000000-0000-0000-0000-000000000004'

            sql(f"""
              INSERT INTO auth.users(id, raw_user_meta_data, email) VALUES
                ('{admin_id}', '{{"full_name":"Admin"}}'::jsonb, 'admin@test.local'),
                ('{acct_id}',  '{{"full_name":"Accountant"}}'::jsonb, 'acct@test.local'),
                ('{rep1_id}',  '{{"full_name":"Rep One"}}'::jsonb, 'rep1@test.local'),
                ('{rep2_id}',  '{{"full_name":"Rep Two"}}'::jsonb, 'rep2@test.local'),
                ('{cust_u}',   '{{"full_name":"Dealer Owner"}}'::jsonb, 'cust@test.local');

              INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state) VALUES
                ('{admin_id}', 'Admin', 'admin', TRUE, 'ACTIVE'),
                ('{acct_id}', 'Accountant', 'accountant', TRUE, 'ACTIVE'),
                ('{rep1_id}', 'Rep One', 'employee', TRUE, 'ACTIVE'),
                ('{rep2_id}', 'Rep Two', 'employee', TRUE, 'ACTIVE')
              ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, is_active=TRUE, lifecycle_state='ACTIVE';

              UPDATE app_settings SET
                seller_gstin='27ABCDE1234F1Z5',
                seller_state_code='27',
                business_timezone='Asia/Kolkata',
                default_gst_rate_pct=18.0,
                round_off_enabled=TRUE,
                enforce_pkg_multiples=FALSE,
                enforce_credit_limit=TRUE,
                customer_self_order_enabled=TRUE,
                allow_discount_stacking=TRUE,
                max_accountant_discount_pct=50.0,
                require_chit_before_invoice=FALSE;

              INSERT INTO customers(id, name, gstin, state_code, gst_registration_type, credit_limit, is_unlimited_credit, is_active, lifecycle_state) VALUES
                ('{dealer_a}', 'Dealer A', '27ZZZZZ9999Z1Z1', '27', 'REGISTERED', 150.00, FALSE, TRUE, 'ACTIVE'),
                ('{dealer_b}', 'Dealer B', '24ZZZZZ9999Z1Z1', '24', 'REGISTERED', 500.00, FALSE, TRUE, 'ACTIVE');

              INSERT INTO dealer_memberships(user_id, customer_id, lifecycle_state, is_primary) VALUES
                ('{cust_u}', '{dealer_a}', 'ACTIVE', TRUE)
              ON CONFLICT (user_id, customer_id) DO UPDATE SET lifecycle_state = 'ACTIVE', is_primary = TRUE;
              INSERT INTO employee_customer_assignments(employee_id, customer_id) VALUES
                ('{rep1_id}', '{dealer_a}'),
                ('{rep2_id}', '{dealer_a}'),
                ('{rep1_id}', '{dealer_b}');

              INSERT INTO brands(id, name) VALUES ('{brand_id}', 'TestBrand');
              INSERT INTO series(id, brand_id, name) VALUES ('{ser_id}', '{brand_id}', 'TestSeries');
              INSERT INTO variants(id, series_id, name, mrp, std_pkg_qty, gst_rate_pct, is_active) VALUES
                ('{v_100}',    '{ser_id}', 'Pipe 100', 100.00, 1, 12.00, TRUE),
                ('{v_odd}',    '{ser_id}', 'Odd 1',      1.00, 1,  5.00, TRUE),
                ('{v_pack12}', '{ser_id}', 'Pack 12',   10.00, 12, 18.00, TRUE),
                ('{v_fut}',    '{ser_id}', 'Future 100',100.00, 1, 18.00, TRUE);

              INSERT INTO discount_rate_history(variant_id, rate_pct, effective_from, created_at) VALUES
                ('{v_fut}', 10.00, NOW() - INTERVAL '1 hour', NOW() - INTERVAL '1 hour'),
                ('{v_fut}', 50.00, NOW() + INTERVAL '1 day',  NOW());
            """)

            def as_user(uid, role, body):
                claims = json.dumps({'sub': uid, 'app_role': role})
                return sql(f"""
                  BEGIN;
                  SET LOCAL ROLE authenticated;
                  SELECT set_config('request.jwt.claims', '{claims}', true);
                  SELECT set_config('request.jwt.claim.sub', '{uid}', true);
                  SELECT set_config('request.jwt.claim.role', 'authenticated', true);
                  {body}
                  COMMIT;
                """)

            def expect_fail(uid, role, body, label):
                try:
                    as_user(uid, role, body)
                except RuntimeError:
                    return
                raise AssertionError(f'Expected failure for {label}, but succeeded!')

            # 1. F01 / F05: 100 @ 12% GST -> 11200 paise (Rs 112)
            res = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":1}}]'::jsonb, 'draft-100-12');
            """).splitlines()[-1])
            assert res['payable_paise'] == 11200, res
            assert res['taxable_paise'] == 10000, res
            assert res['total_tax_paise'] == 1200, res
            assert res['tax_regime'] == 'LOCAL', res
            assert res['stock_notice'] == 'UNKNOWN', res
            order1_id = res['order_id']

            # 2. O01: Idempotent replay returns exact receipt; conflicting items rejected; direct line write blocked
            replay = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":1}}]'::jsonb, 'draft-100-12');
            """).splitlines()[-1])
            assert replay['order_id'] == order1_id and replay['deduplicated'] is True, replay
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":2}}]'::jsonb, 'draft-100-12');
            """, 'conflicting local_draft_id payload')
            expect_fail(rep1_id, 'employee', f"""
              INSERT INTO order_line_items(order_id, variant_id, qty, mrp_snapshot) VALUES ('{order1_id}', '{v_100}', 99, 1);
            """, 'sealed order_line_items direct insert')

            # 3. F06: Dealer A has limit 150.00 and exposure 112.00 -> another 112.00 (total 224.00) MUST fail
            expect_fail(cust_u, 'customer', f"""
              SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":1}}]'::jsonb, 'draft-exceed');
            """, 'credit limit 112 + 112 > 150')

            # 4. F07: Genuine 2-connection race on Dealer A (raise limit to 225.00 so ONE more 112.00 fits, TWO cannot!)
            sql(f"UPDATE customers SET credit_limit = 225.00 WHERE id = '{dealer_a}';")
            barrier = threading.Barrier(2)
            outcomes = []

            def worker(uid, role, draft_id):
                claims = json.dumps({'sub': uid, 'app_role': role})
                barrier.wait(timeout=5)
                try:
                    out = sql(f"""
                      BEGIN;
                      SET LOCAL ROLE authenticated;
                      SELECT set_config('request.jwt.claims', '{claims}', true);
                      SELECT set_config('request.jwt.claim.sub', '{uid}', true);
                      SELECT set_config('request.jwt.claim.role', 'authenticated', true);
                      SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":1}}]'::jsonb, '{draft_id}');
                      COMMIT;
                    """)
                    outcomes.append(('ok', out))
                except RuntimeError as e:
                    outcomes.append(('err', str(e)))

            t1 = threading.Thread(target=worker, args=(rep2_id, 'employee', 'race-rep2'))
            t2 = threading.Thread(target=worker, args=(cust_u, 'customer', 'race-cust'))
            t1.start(); t2.start(); t1.join(); t2.join()
            ok_cnt = sum(1 for k, _ in outcomes if k == 'ok')
            err_cnt = sum(1 for k, _ in outcomes if k == 'err')
            assert ok_cnt == 1 and err_cnt == 1, f'Expected 1 ok & 1 err in credit race, got: {outcomes}'

            # 5. F08 & F09: Stackable 10% + 10% -> 8100 paise taxable, stale revision conflict, invalid line rollback
            line1_id = sql(f"SELECT id FROM order_line_items WHERE order_id = '{order1_id}' LIMIT 1;")
            d_line = json.loads(as_user(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{order1_id}', FALSE, 0, '[{{"id":"{line1_id}","rate":10}}]'::jsonb, 1);
            """).splitlines()[-1])
            assert d_line['current_price_revision'] == 2, d_line
            d_flat = json.loads(as_user(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{order1_id}', TRUE, 10, '[]'::jsonb, 2);
            """).splitlines()[-1])
            assert d_flat['taxable_paise'] == 8100, f'Expected 8100 paise (100*0.9*0.9), got {d_flat}'
            expect_fail(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{order1_id}', TRUE, 5, '[]'::jsonb, 2);
            """, 'stale p_expected_revision=2')
            expect_fail(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{order1_id}', FALSE, 0, '[{{"id":"{line1_id}","rate":5}},{{"id":"99999999-9999-9999-9999-999999999999","rate":5}}]'::jsonb, 3);
            """, 'invalid line rollback')
            assert int(sql(f"SELECT current_price_revision FROM orders WHERE id = '{order1_id}';")) == 3

            # 6. F04: Catalog price/tax change leaves accepted order1_id & dashboard totals unchanged
            sql(f"UPDATE variants SET mrp = 999.00, gst_rate_pct = 28.00 WHERE id = '{v_100}';")
            assert int(sql(f"SELECT payable_paise FROM orders WHERE id = '{order1_id}';")) == d_flat['payable_paise']

            # 7. F10: Supply state regime checks (LOCAL, INTERSTATE, UNREGISTERED missing -> AMBIGUOUS, CONFLICT -> AMBIGUOUS)
            assert json.loads(sql("SELECT resolve_supply_tax_regime('27','27ABCDE1234F1Z5','27','27ZZZZZ9999Z1Z1','REGISTERED');"))['regime'] == 'LOCAL'
            assert json.loads(sql("SELECT resolve_supply_tax_regime('27','27ABCDE1234F1Z5','24','24ZZZZZ9999Z1Z1','REGISTERED');"))['regime'] == 'INTERSTATE'
            assert json.loads(sql("SELECT resolve_supply_tax_regime('27','27ABCDE1234F1Z5',NULL,NULL,'UNREGISTERED');"))['regime'] == 'AMBIGUOUS'
            assert json.loads(sql("SELECT resolve_supply_tax_regime('27','27ABCDE1234F1Z5','24','27ZZZZZ9999Z1Z1','REGISTERED');"))['regime'] == 'AMBIGUOUS'

            # 8. F14 & A09: Future discount ignored (10% applied, not 50%); split 6+7=13 on 12-pack rejected
            q_fut = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT preview_order_quote('{dealer_b}', '[{{"variant_id":"{v_fut}","qty":1}}]'::jsonb);
            """).splitlines()[-1])
            assert q_fut['lines'][0]['std_discount_rate_snapshot'] == 10.0, q_fut
            sql("UPDATE app_settings SET enforce_pkg_multiples = TRUE;")
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_b}', '[{{"variant_id":"{v_pack12}","qty":6}},{{"variant_id":"{v_pack12}","qty":7}}]'::jsonb, 'pkg-split');
            """, 'split 6+7=13 on 12-pack')

            # 9. F05: Odd paise CGST/SGST split on Rs 1 @ 5% GST (5 paise -> CGST 2 + SGST 3 = 5)
            sql("UPDATE app_settings SET round_off_enabled = FALSE;")
            q_odd = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT preview_order_quote('{dealer_a}', '[{{"variant_id":"{v_odd}","qty":1}}]'::jsonb);
            """).splitlines()[-1])
            assert q_odd['total_tax_paise'] == 5 and q_odd['cgst_paise'] == 2 and q_odd['sgst_paise'] == 3, q_odd

            # 10. Ported independent review cases (031):
            # 10a. Original acceptance receipt after 2 discounts returns rev 1 (11200)
            basket = json.dumps([{'variant_id': v_100, 'qty': 1}])
            repeat = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '{basket}'::jsonb, 'draft-100-12');
            """).splitlines()[-1])
            assert repeat['payable_paise'] == 11200 and repeat['current_price_revision'] == 1, repeat
            assert repeat['latest_price_revision'] == 3 and repeat['latest_status'] == 'DISCOUNTED', repeat

            # 10b. Same local_draft_id + items with changed notes must conflict
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '{basket}'::jsonb, 'draft-100-12', 'different notes');
            """, 'changed notes under same local_draft_id')

            # 10c. Duplicate SKU quantities 2 and -1 rejected before aggregation
            bad_dupes = json.dumps([{'variant_id': v_odd, 'qty': 2}, {'variant_id': v_odd, 'qty': -1}])
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_b}', '{bad_dupes}'::jsonb, 'neg-dupe');
            """, 'negative duplicate qty before aggregation')

            # 10d. Stackable flat 10% then line 10% on Rs 100 -> 8100 paise taxable, AND preview == save!
            sql("UPDATE app_settings SET round_off_enabled = TRUE, enforce_pkg_multiples = FALSE;")
            sql(f"UPDATE variants SET mrp = 100.00, gst_rate_pct = 12.00 WHERE id = '{v_100}';")
            o2 = json.loads(as_user(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_b}', '{basket}'::jsonb, 'rev-flat-line');
            """).splitlines()[-1])['order_id']
            l2 = sql(f"SELECT id FROM order_line_items WHERE order_id = '{o2}';")
            as_user(acct_id, 'accountant', f"SELECT apply_discounts_atomic('{o2}', TRUE, 10, '[]'::jsonb, 1);")
            pre_line = json.loads(as_user(acct_id, 'accountant', f"""
              SELECT preview_order_quote('{dealer_b}', '[]'::jsonb, '{o2}', FALSE, 0, '[{{"id":"{l2}","rate":10}}]'::jsonb);
            """).splitlines()[-1])
            rev_line = json.loads(as_user(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{o2}', FALSE, 0, '[{{"id":"{l2}","rate":10}}]'::jsonb, 2);
            """).splitlines()[-1])
            assert rev_line['taxable_paise'] == 8100, rev_line
            assert pre_line['taxable_paise'] == rev_line['taxable_paise'] and pre_line['payable_paise'] == rev_line['payable_paise'], (pre_line, rev_line)

            # 10e. Omitted p_expected_revision must fail
            expect_fail(acct_id, 'accountant', f"""
              SELECT apply_discounts_atomic('{o2}', TRUE, 5, '[]'::jsonb);
            """, 'omitted p_expected_revision')

            # 10f. Unregistered dealer with missing supply state AND blank seller state must be refused/held
            sql(f"UPDATE customers SET state_code = NULL, gstin = NULL, gst_registration_type = 'UNREGISTERED' WHERE id = '{dealer_b}';")
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_b}', '{basket}'::jsonb, 'ambiguous-hold');
            """, 'ambiguous unregistered supply state')
            sql("UPDATE app_settings SET seller_state_code = NULL, seller_gstin = '';")
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_b}', '{basket}'::jsonb, 'missing-seller-hold');
            """, 'missing seller and buyer state refused')
            sql("UPDATE app_settings SET seller_state_code = '27', seller_gstin = '27ABCDE1234F1Z5';")

            # 11. Security & pause checks: exposure authorization, monetary header seal, receipt lookup, acceptance pause, quote mismatch
            expect_fail(rep2_id, 'employee', f"SELECT compute_dealer_exposure_paise('{dealer_b}');", 'unassigned rep exposure query')
            expect_fail(acct_id, 'accountant', f"UPDATE orders SET payable_paise = 1 WHERE id = '{o2}';", 'direct orders.payable_paise tamper')
            expect_fail(rep1_id, 'employee', f"""
              SELECT submit_order_atomic('{dealer_a}', '{basket}'::jsonb, 'quote-mismatch', NULL, NULL, 99999);
            """, 'p_expected_payable_paise mismatch')
            # Receipt lookup: owner succeeds, other user denied
            rcpt = json.loads(as_user(rep1_id, 'employee', f"SELECT lookup_order_submission_receipt('{dealer_a}', 'draft-100-12');").splitlines()[-1])
            assert rcpt['found'] is True and rcpt['order_id'] == order1_id and rcpt['line_count'] == 1, rcpt
            expect_fail(rep2_id, 'employee', f"SELECT lookup_order_submission_receipt('{dealer_a}', 'draft-100-12');", 'cross-actor receipt lookup')
            # Pause blocks NEW acceptance, allows idempotent REPLAY of already-accepted request
            as_user(admin_id, 'admin', "SELECT set_order_acceptance_paused(TRUE);")
            expect_fail(rep1_id, 'employee', f"SELECT submit_order_atomic('{dealer_a}', '{basket}'::jsonb, 'paused-rep');", 'paused acceptance blocks rep')
            paused_replay = json.loads(as_user(rep1_id, 'employee', f"SELECT submit_order_atomic('{dealer_a}', '{basket}'::jsonb, 'draft-100-12');").splitlines()[-1])
            assert paused_replay['deduplicated'] is True and paused_replay['order_id'] == order1_id, paused_replay
            as_user(admin_id, 'admin', "SELECT set_order_acceptance_paused(FALSE);")

            # Retirement preserves earlier receipts and blocks fresh orders.
            sql(f"update variants set is_active=false where id='{v_100}'")
            expect_fail(rep1_id, 'employee',
                        f"""SELECT submit_order_atomic('{dealer_a}', '[{{"variant_id":"{v_100}","qty":1}}]'::jsonb, 'archived-draft');""",
                        'retired variant')
            assert sql(f"SELECT COUNT(*) FROM order_line_items WHERE order_id='{order1_id}'") == '1'
            print('ALL PHASE 3 POSTGRESQL CHECKS PASSED')
        finally:
            try:
                run('pg_ctl', '-D', str(data), 'stop', '-m', 'immediate')
            except Exception:
                pass


if __name__ == '__main__':
    main()
