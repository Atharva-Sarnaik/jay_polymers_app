"""
Phase 2 PostgreSQL verification:
Tests A01, A02, A03, A04, A06, A10, A11, A12, A13, T06, plus genuine
concurrent transactions and legacy Phase 1 -> Phase 2 upgrade preservation.
"""
import argparse
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts' / 'phase0'))
from rehearse import STUBS


def find_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', type=Path, required=True)
    args = parser.parse_args()

    pg_bin = args.pg_bin.resolve()
    env = os.environ.copy()
    env['PATH'] = str(pg_bin) + os.pathsep + env.get('PATH', '')
    env['PGHOST'] = '127.0.0.1'
    env['PGPORT'] = str(find_port())
    env['PGUSER'] = 'phase2'
    env['PGCLIENTENCODING'] = 'UTF8'
    env['PGPASSWORD'] = 'phase2_test_pw'

    with tempfile.TemporaryDirectory(prefix='jp_phase2_db_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'data'

        def run_cmd(tool, *tool_args, stdin=None, check=True):
            exe = shutil.which(tool, path=env['PATH']) or tool
            res = subprocess.run(
                [exe, *tool_args],
                input=stdin,
                encoding='utf-8',
                text=True,
                capture_output=True,
                env=env,
                timeout=30,
            )
            if check and res.returncode != 0:
                raise RuntimeError(f'{tool} failed: {res.stderr or res.stdout}')
            return res

        def sql(statement):
            return run_cmd('psql', '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', 'postgres', stdin=statement).stdout.strip()

        def as_user(uid, role_claim, query, commit=False):
            tx_end = 'COMMIT;' if commit else 'ROLLBACK;'
            out = sql(f"""
              BEGIN;
              SET LOCAL ROLE authenticated;
              SELECT set_config('request.jwt.claim.sub', '{uid}', true);
              SELECT set_config('request.jwt.claims', '{{"sub":"{uid}","app_role":"{role_claim}"}}', true);
              {query}
              {tx_end}
            """)
            return out.splitlines()[-1].strip() if out else ''

        def as_user_err(uid, role_claim, query):
            try:
                as_user(uid, role_claim, query)
            except RuntimeError as exc:
                return str(exc)
            raise AssertionError(f'Expected error for {uid}, but succeeded: {query}')

        pw_file = tmp / 'pw'
        pw_file.write_text(env['PGPASSWORD'], encoding='ascii')
        run_cmd('initdb', '-D', data, '-U', 'phase2', '--no-locale', '-E', 'UTF8',
                '-A', 'scram-sha-256', '--pwfile', pw_file)
        opts = f"-h 127.0.0.1 -p {env['PGPORT']}"
        if os.name != 'nt':
            opts += " -c unix_socket_directories=''"
        subprocess.run(
            [shutil.which('pg_ctl', path=env['PATH']) or 'pg_ctl', '-D', str(data), '-l', str(tmp / 'pg.log'), '-o', opts, '-w', 'start'],
            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=30,
        )

        try:
            sql(STUBS)
            sql("""
              CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid
              LANGUAGE sql STABLE AS $$
                SELECT COALESCE(
                  NULLIF(current_setting('request.jwt.claim.sub', true), ''),
                  (NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
                )::uuid
              $$;
              CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb
              LANGUAGE sql STABLE AS $$
                SELECT COALESCE(
                  NULLIF(current_setting('request.jwt.claims', true), '')::jsonb,
                  '{}'::jsonb
                )
              $$;
            """)
            migrations = sorted((ROOT / 'supabase/migrations').glob('*.sql'))
            # Upgrade test: apply 001..020 first, populate legacy fixtures, then apply 021..025
            for f in migrations:
                if f.name[:3] <= '020':
                    sql(f.read_text(encoding='utf-8-sig'))

            # Seed legacy Phase 1 state before Phase 2 upgrade
            sql("""
              INSERT INTO auth.users(id, raw_user_meta_data, email) VALUES
                ('10000000-0000-0000-0000-000000000001', '{}', 'admin1@test.local'),
                ('10000000-0000-0000-0000-000000000002', '{}', 'acct1@test.local'),
                ('10000000-0000-0000-0000-000000000003', '{}', 'rep1@test.local'),
                ('10000000-0000-0000-0000-000000000004', '{}', 'portal_dealer@test.local'),
                ('10000000-0000-0000-0000-000000000005', '{}', 'invited_dealer@test.local'),
                ('10000000-0000-0000-0000-000000000006', '{}', 'invited_staff@test.local');

              INSERT INTO profiles(id, full_name, role, is_active) VALUES
                ('10000000-0000-0000-0000-000000000001', 'Admin One', 'admin', TRUE),
                ('10000000-0000-0000-0000-000000000002', 'Acct One', 'accountant', TRUE),
                ('10000000-0000-0000-0000-000000000003', 'Rep One', 'employee', TRUE);

              -- Portal customer (auth.uid == customer.id) + manual dealer (no auth.users row) + duplicate name dealer
              DELETE FROM customers WHERE id IN (
                '10000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000003',
                '10000000-0000-0000-0000-000000000005',
                '10000000-0000-0000-0000-000000000006'
              );
              INSERT INTO customers(id, name, is_active, credit_limit, tally_ledger_name) VALUES
                ('10000000-0000-0000-0000-000000000004', 'Portal Dealer', TRUE, 500.50, 'Portal Dealer Ledger'),
                ('20000000-0000-0000-0000-000000000001', 'Manual Dealer', TRUE, 1000.00, 'Manual Dealer Ledger'),
                ('20000000-0000-0000-0000-000000000002', 'Manual Dealer', TRUE, 2000.00, NULL)
              ON CONFLICT (id) DO UPDATE SET
                name = EXCLUDED.name,
                is_active = EXCLUDED.is_active,
                credit_limit = EXCLUDED.credit_limit,
                tally_ledger_name = EXCLUDED.tally_ledger_name;

              INSERT INTO brands(id, name) VALUES ('30000000-0000-0000-0000-000000000001', 'Kisan');
              INSERT INTO series(id, brand_id, name) VALUES ('40000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 'HDPE');
              INSERT INTO variants(id, series_id, name, mrp, is_active) VALUES ('50000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', '63mm', 100.00, TRUE);

              INSERT INTO orders(id, customer_id, status, invoice_number, invoice_pdf_url) VALUES
                ('60000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'INVOICED', 'INV-MANUAL-1', 'invoices/manual_1.pdf');
            """)

            # Apply Phase 2 migrations 021..025
            for f in migrations:
                if f.name[:3] > '020':
                    if f.name.startswith('059_'):
                        sql("""
                          INSERT INTO staff_invitations(email, full_name, role, token_hash, expires_at, invited_by)
                          VALUES ('invited_staff@test.local', 'Legacy', 'accountant',
                                  encode(sha256(convert_to('legacy-token','UTF8')), 'hex'), now()+interval '1 day',
                                  '10000000-0000-0000-0000-000000000001');
                        """)
                    sql(f.read_text(encoding='utf-8-sig'))

            sql("""
              GRANT USAGE ON SCHEMA public, storage, auth TO authenticated;
              GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
              GRANT SELECT, INSERT, UPDATE, DELETE ON storage.objects TO authenticated;
              GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;
            """)

            # Verify deterministic backfill & no auto-merge of duplicate dealer names
            assert sql("SELECT COUNT(*) FROM customers WHERE name = 'Manual Dealer';") == '2'
            assert sql("SELECT COUNT(*) FROM dealer_memberships WHERE customer_id = '10000000-0000-0000-0000-000000000004' AND lifecycle_state = 'ACTIVE';") == '1'
            assert sql("SELECT COUNT(*) FROM dealer_memberships WHERE customer_id = '20000000-0000-0000-0000-000000000001';") == '0'

            # A02: Invite manual dealer & accept once; concurrent acceptance fails on second connection
            inv_tok = as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT (create_dealer_invitation('20000000-0000-0000-0000-000000000001', 'invited_dealer@test.local'))->>'token';",
                commit=True,
            )
            acc_res = as_user(
                '10000000-0000-0000-0000-000000000005', 'customer',
                f"SELECT (accept_dealer_invitation('{inv_tok}'))->>'customer_id';",
                commit=True,
            )
            assert acc_res == '20000000-0000-0000-0000-000000000001', acc_res
            reuse_err = as_user_err(
                '10000000-0000-0000-0000-000000000005', 'customer',
                f"SELECT accept_dealer_invitation('{inv_tok}');"
            )
            assert 'already been used' in reuse_err, reuse_err
            # Historical invoice on manual dealer is now accessible to the invited login
            assert as_user(
                '10000000-0000-0000-0000-000000000005', 'customer',
                "SELECT get_authorized_invoice_path('60000000-0000-0000-0000-000000000001');"
            ) == 'invoices/manual_1.pdf'
            # Unrelated portal dealer cannot access manual dealer's invoice
            cross_err = as_user_err(
                '10000000-0000-0000-0000-000000000004', 'customer',
                "SELECT get_authorized_invoice_path('60000000-0000-0000-0000-000000000001');"
            )
            assert 'Forbidden' in cross_err, cross_err

            # A03: Last-admin protection & staff invitation
            last_adm_err = as_user_err(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000001', 'DISABLE');"
            )
            assert 'last active administrator' in last_adm_err, last_adm_err

            stale_invite = as_user_err(
                '10000000-0000-0000-0000-000000000006', 'customer',
                "SELECT accept_invitation_by_token('legacy-token');")
            assert 'Accountant access is retired' in stale_invite, stale_invite
            assert sql("SELECT count(*) FROM staff_invitations WHERE role='accountant' AND accepted_at IS NOT NULL;") == '0'
            for blocked in (
                "SELECT invite_staff_member('invited_staff@test.local', 'New Acct', ' Accountant ');",
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000003', 'SET_ROLE', 'accountant');",
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000002', 'DISABLE');"
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000002', 'REACTIVATE');",
            ):
                err = as_user_err('10000000-0000-0000-0000-000000000001', 'admin', blocked)
                assert 'Accountant access is retired' in err, err
            staff_tok = as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT (invite_staff_member('invited_staff@test.local', 'New Rep', 'employee'))->>'token';",
                commit=True,
            )
            assert as_user(
                '10000000-0000-0000-0000-000000000006', 'customer',
                f"SELECT (accept_staff_invitation('{staff_tok}'))->>'role';",
                commit=True,
            ) == 'employee'

            # Bootstrap rejected once an active admin exists
            try:
                sql("SELECT bootstrap_first_admin('10000000-0000-0000-0000-000000000006', 'Fake');")
                raise AssertionError('Bootstrap should fail when admin exists')
            except RuntimeError as exc:
                assert 'already exists' in str(exc), str(exc)

            def run_concurrent_as_user(sql1: str, uid1: str, role1: str, sql2: str, uid2: str, role2: str):
                barrier = threading.Barrier(2)
                results = [None, None]
                psql_bin = shutil.which('psql', path=env['PATH']) or 'psql'

                def worker(idx: int, uid: str, role: str, stmt: str):
                    full_sql = f"""
                      BEGIN;
                      SET LOCAL ROLE authenticated;
                      SELECT set_config('request.jwt.claim.sub', '{uid}', true);
                      SELECT set_config('request.jwt.claims', '{{"sub":"{uid}","app_role":"{role}"}}', true);
                      SELECT pg_sleep(0.05);
                      {stmt}
                      COMMIT;
                    """
                    barrier.wait(timeout=10)
                    proc = subprocess.Popen(
                        [psql_bin, '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', 'postgres'],
                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
                    )
                    out, err = proc.communicate(full_sql, timeout=15)
                    results[idx] = (proc.returncode, out.strip(), err.strip())

                t1 = threading.Thread(target=worker, args=(0, uid1, role1, sql1))
                t2 = threading.Thread(target=worker, args=(1, uid2, role2, sql2))
                t1.start()
                t2.start()
                t1.join(timeout=20)
                t2.join(timeout=20)
                return results[0], results[1]

            # A04, A10, A11: Genuine concurrent settings CAS saves & decimal precision
            ver = sql("SELECT settings_version FROM app_settings LIMIT 1;")
            r1, r2 = run_concurrent_as_user(
                f"SELECT (update_app_settings_cas({ver}, '{{\"max_accountant_discount_pct\": 12.50}}'::jsonb))->>'settings_version';",
                '10000000-0000-0000-0000-000000000001', 'admin',
                f"SELECT (update_app_settings_cas({ver}, '{{\"max_accountant_discount_pct\": 15.25}}'::jsonb))->>'settings_version';",
                '10000000-0000-0000-0000-000000000001', 'admin',
            )
            assert (r1[0] == 0) != (r2[0] == 0), f'Exactly one concurrent CAS save must win: r1={r1}, r2={r2}'
            winning_disc = sql("SELECT max_accountant_discount_pct::TEXT FROM app_settings LIMIT 1;")
            assert winning_disc in ('12.50', '15.25'), winning_disc

            # Accountant cannot modify app_settings or Tally issuer mode
            cur_ver = sql("SELECT settings_version FROM app_settings LIMIT 1;")
            acct_cfg_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT update_app_settings_cas({cur_ver}, '{{\"max_accountant_discount_pct\": 99}}'::jsonb);"
            )
            assert 'only active administrators' in acct_cfg_err, acct_cfg_err
            acct_issuer_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                "SELECT set_tally_issuer_mode('DISABLED', 1);"
            )
            assert 'only administrators' in acct_issuer_err, acct_issuer_err

            # Concurrent last-admin protection: promote user 2 to admin so 2 admins exist, then disable both concurrently
            as_user('10000000-0000-0000-0000-000000000001', 'admin',
                    "SELECT manage_staff_account('10000000-0000-0000-0000-000000000002', 'SET_ROLE', 'admin');", commit=True)
            la1, la2 = run_concurrent_as_user(
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000001', 'DISABLE');",
                '10000000-0000-0000-0000-000000000002', 'admin',
                "SELECT manage_staff_account('10000000-0000-0000-0000-000000000002', 'DISABLE');",
                '10000000-0000-0000-0000-000000000001', 'admin',
            )
            assert (la1[0] == 0) != (la2[0] == 0), f'Exactly one concurrent last-admin disable must succeed: la1={la1}, la2={la2}'
            assert sql("SELECT COUNT(*) FROM profiles WHERE role = 'admin' AND lifecycle_state = 'ACTIVE';") == '1'
            # Restore user 1 as active admin and user 2 as active accountant
            sql("UPDATE profiles SET role = 'admin', lifecycle_state = 'ACTIVE', is_active = TRUE WHERE id = '10000000-0000-0000-0000-000000000001';")
            sql("UPDATE profiles SET role = 'accountant', lifecycle_state = 'ACTIVE', is_active = TRUE WHERE id = '10000000-0000-0000-0000-000000000002';")

            # Concurrent dealer invitation acceptance: only 1 succeeds
            inv_tok2 = as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT (create_dealer_invitation('20000000-0000-0000-0000-000000000002', 'invited_dealer@test.local'))->>'token';",
                commit=True,
            )
            ci1, ci2 = run_concurrent_as_user(
                f"SELECT (accept_dealer_invitation('{inv_tok2}'))->>'customer_id';",
                '10000000-0000-0000-0000-000000000005', 'customer',
                f"SELECT (accept_dealer_invitation('{inv_tok2}'))->>'customer_id';",
                '10000000-0000-0000-0000-000000000005', 'customer',
            )
            assert (ci1[0] == 0) != (ci2[0] == 0), f'Exactly one concurrent invitation acceptance must win: ci1={ci1}, ci2={ci2}'

            # A01: Genuine concurrent Rep Create & Order idempotency + assignment isolation
            cd1, cd2 = run_concurrent_as_user(
                "SELECT (create_or_select_dealer_atomic('Rep Concurrent Dealer', '9999999999', NULL, NULL, NULL, NULL, 'op-rep-conc-1'))->>'customer_id';",
                '10000000-0000-0000-0000-000000000003', 'employee',
                "SELECT (create_or_select_dealer_atomic('Rep Concurrent Dealer', '9999999999', NULL, NULL, NULL, NULL, 'op-rep-conc-1'))->>'customer_id';",
                '10000000-0000-0000-0000-000000000003', 'employee',
            )
            assert cd1[0] == 0 and cd2[0] == 0, f'Concurrent idempotent dealer create failed: cd1={cd1}, cd2={cd2}'
            assert sql("SELECT COUNT(*) FROM customers WHERE client_operation_id = 'op-rep-conc-1';") == '1'
            # Employee cannot select unassigned dealer or submit order for unassigned dealer
            unassigned_sel = as_user_err(
                '10000000-0000-0000-0000-000000000003', 'employee',
                "SELECT create_or_select_dealer_atomic('', NULL, NULL, NULL, NULL, NULL, NULL, '20000000-0000-0000-0000-000000000001');"
            )
            assert 'not assigned' in unassigned_sel, unassigned_sel

            # A02: handle_new_user with skip_auto_customer=true does not create duplicate customer
            sql("""
              INSERT INTO auth.users (id, email, raw_user_meta_data)
              VALUES ('10000000-0000-0000-0000-000000000099', 'skip_cust@test.local', '{"app_role":"customer","skip_auto_customer":"true"}'::jsonb);
            """)
            assert sql("SELECT COUNT(*) FROM customers WHERE id = '10000000-0000-0000-0000-000000000099';") == '0'

            # A12: Scoped pending counts & get_dashboard_summary exclude DISABLED
            sql("INSERT INTO customers (id, name, is_active, lifecycle_state) VALUES ('20000000-0000-0000-0000-000000000099', 'Disabled Cust', FALSE, 'DISABLED');")
            dash_pending = as_user('10000000-0000-0000-0000-000000000002', 'accountant',
                                   "SELECT (get_dashboard_summary())->>'pending_approvals';")
            rpc_pending = as_user('10000000-0000-0000-0000-000000000002', 'accountant',
                                  "SELECT (((get_pending_approval_counts())->>'pending_customers')::INT + ((get_pending_approval_counts())->>'pending_staff')::INT)::TEXT;")
            assert dash_pending == rpc_pending, f'Dashboard pending ({dash_pending}) != RPC pending ({rpc_pending})'

            # A13: Customer registration rejects whitespace-only name
            ws_err = as_user_err(
                '10000000-0000-0000-0000-000000000004', 'customer',
                "SELECT register_customer_account('   ');"
            )
            assert 'cannot be empty' in ws_err, ws_err

            # T06: Scoped Tally mapping rejects DISABLED mode, wrong company, stale version; succeeds in TALLY mode
            sql("""
              SELECT set_config('app.trusted_tally_config_write', '1', true);
              UPDATE tally_config
              SET host = 'http://localhost:9000',
                  company_name = 'Test Co',
                  is_enabled = TRUE,
                  issuer_mode = 'TALLY';
            """)
            t_ver = sql("SELECT config_version FROM tally_config LIMIT 1;")
            map_res = as_user(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT (map_customer_tally_ledger('20000000-0000-0000-0000-000000000002', 'Manual Dealer Ledger 2', {t_ver}, 'Test Co', 'guid-manual-2'))->>'updated_count';",
                commit=True,
            )
            assert map_res == '1', map_res
            wrong_co_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT map_customer_tally_ledger('20000000-0000-0000-0000-000000000002', 'X', {t_ver}, 'Wrong Co', 'guid-manual-2');"
            )
            assert 'Wrong Tally company' in wrong_co_err, wrong_co_err
            missing_map = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT map_customer_tally_ledger('99999999-9999-9999-9999-999999999999', 'Ghost', {t_ver}, 'Test Co', 'guid-ghost');"
            )
            assert '0 rows updated' in missing_map, missing_map

            # Fix 9: build_order_issuance_snapshot cannot be called by customer
            snap_err = as_user_err(
                '10000000-0000-0000-0000-000000000004', 'customer',
                "SELECT build_order_issuance_snapshot('60000000-0000-0000-0000-000000000001', NOW());"
            )
            assert 'permission denied' in snap_err.lower() or 'forbidden' in snap_err.lower(), snap_err

            # ── Final Review Regression Checks (027) ──
            # 2.1: Invitation list & revoke RPCs use actual email & revoked_at columns
            d_list = as_user('10000000-0000-0000-0000-000000000001', 'admin',
                             "SELECT jsonb_array_length(list_dealer_invitations())::TEXT;")
            assert int(d_list) >= 1, d_list
            s_list = as_user('10000000-0000-0000-0000-000000000001', 'admin',
                             "SELECT jsonb_array_length(list_staff_invitations())::TEXT;")
            assert int(s_list) >= 1, s_list
            rev_d_tok = as_user('10000000-0000-0000-0000-000000000001', 'admin',
                                "SELECT (create_dealer_invitation('20000000-0000-0000-0000-000000000001', 'revoke_me@test.local'))->>'id';",
                                commit=True)
            rev_d_res = as_user('10000000-0000-0000-0000-000000000001', 'admin',
                                f"SELECT (revoke_dealer_invitation('{rev_d_tok}'))->>'revoked';",
                                commit=True)
            assert rev_d_res == 'true', rev_d_res

            # 2.2: Dealer reactivation restores dealer-suspended membership without restoring revoked membership
            sql("UPDATE customers SET lifecycle_state = 'DISABLED', is_active = FALSE WHERE id = '10000000-0000-0000-0000-000000000004';")
            sql("UPDATE customers SET lifecycle_state = 'ACTIVE', is_active = TRUE WHERE id = '10000000-0000-0000-0000-000000000004';")
            restored_m = sql("SELECT lifecycle_state FROM dealer_memberships WHERE customer_id = '10000000-0000-0000-0000-000000000004' AND user_id = '10000000-0000-0000-0000-000000000004';")
            assert restored_m == 'ACTIVE', f'Expected ACTIVE after dealer reactivation, got {restored_m}'

            # 2.3: Dealer creation idempotency rejects same client_operation_id with different phone
            phone_conflict = as_user_err(
                '10000000-0000-0000-0000-000000000003', 'employee',
                "SELECT create_or_select_dealer_atomic('Rep Concurrent Dealer', '8888888888', NULL, NULL, NULL, NULL, 'op-rep-conc-1');"
            )
            assert 'conflict' in phone_conflict.lower(), phone_conflict

            # 2.4: Tally mapping requires mandatory config_version & company_name
            try:
                as_user(
                    '10000000-0000-0000-0000-000000000002', 'accountant',
                    "SELECT map_customer_tally_ledger('20000000-0000-0000-0000-000000000002', 'NoVersion');"
                )
                raise AssertionError('Expected missing config_version/company_name to fail')
            except RuntimeError as exc:
                assert 'version' in str(exc).lower() or 'does not exist' in str(exc).lower() or 'required' in str(exc).lower(), str(exc)

            # 2.5: get_pending_approval_counts includes total_pending
            tot_p = as_user('10000000-0000-0000-0000-000000000002', 'accountant',
                            "SELECT ((get_pending_approval_counts())->>'total_pending');")
            assert tot_p.isdigit(), tot_p

            # ── Targeted Final Corrections Checks (028) ──
            # Fix 1: sync_variant_stock_quantities updates stock_qty=22.75 & stock_synced_at
            sql("""
              INSERT INTO brands (id, name) VALUES ('40000000-0000-0000-0000-000000000001', 'Test Brand') ON CONFLICT DO NOTHING;
              INSERT INTO series (id, brand_id, name) VALUES ('40000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000001', 'Test Series') ON CONFLICT DO NOTHING;
              INSERT INTO variants (id, series_id, name, mrp, is_active)
              VALUES ('40000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000002', 'Test Pipe 1', 100.00, TRUE)
              ON CONFLICT DO NOTHING;
            """)
            sync_res = as_user(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT (sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":22.75}}]'::jsonb, {t_ver}, 'Test Co'))->>'updated_count';",
                commit=True,
            )
            assert sync_res == '1', sync_res
            assert sql("SELECT stock_qty::TEXT FROM variants WHERE id = '40000000-0000-0000-0000-000000000003';") == '22.75'
            assert sql("SELECT (stock_synced_at IS NOT NULL)::TEXT FROM variants WHERE id = '40000000-0000-0000-0000-000000000003';") == 'true'

            # Fix 1b (029): Reject NaN string, Infinity, negative stock_qty, duplicate variant_id, and roll back atomically
            nan_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":\"NaN\"}}]'::jsonb, {t_ver}, 'Test Co');"
            )
            assert 'json type' in nan_err.lower() or 'finite' in nan_err.lower(), nan_err
            neg_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":-5.00}}]'::jsonb, {t_ver}, 'Test Co');"
            )
            assert 'finite' in neg_err.lower() or 'non-negative' in neg_err.lower(), neg_err
            # Legacy negative stock balance (-5.00) is preserved on variants table
            sql("INSERT INTO variants (id, series_id, name, mrp, stock_qty, is_active) VALUES ('40000000-0000-0000-0000-000000000004', '40000000-0000-0000-0000-000000000002', 'Legacy Neg Stock', 100.00, -5.00, TRUE) ON CONFLICT DO NOTHING;")
            assert sql("SELECT stock_qty::TEXT FROM variants WHERE id = '40000000-0000-0000-0000-000000000004';") == '-5.00'
            # Valid 37.25 stock update persists and reloads
            sync_37 = as_user(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT (sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":37.25}}]'::jsonb, {t_ver}, 'Test Co'))->>'updated_count';",
                commit=True,
            )
            assert sync_37 == '1', sync_37
            assert sql("SELECT stock_qty::TEXT FROM variants WHERE id = '40000000-0000-0000-0000-000000000003';") == '37.25'
            dup_vid_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":10}},{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":12}}]'::jsonb, {t_ver}, 'Test Co');"
            )
            assert 'duplicate' in dup_vid_err.lower(), dup_vid_err
            rb_err = as_user_err(
                '10000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT sync_variant_stock_quantities('[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"stock_qty\":99.00}},{{\"variant_id\":\"99999999-9999-9999-9999-999999999999\",\"stock_qty\":5}}]'::jsonb, {t_ver}, 'Test Co');"
            )
            assert 'not found' in rb_err.lower(), rb_err
            assert sql("SELECT stock_qty::TEXT FROM variants WHERE id = '40000000-0000-0000-0000-000000000003';") == '37.25'

            # Fix 2: Explicit zero credit vs unlimited credit & rep credit restriction
            rep_credit_err = as_user_err(
                '10000000-0000-0000-0000-000000000003', 'employee',
                "SELECT create_or_select_dealer_atomic('Rep Credit Attempt', '9000000001', NULL, NULL, NULL, 5500, 'op-rep-credit-1');"
            )
            assert 'forbidden' in rep_credit_err.lower() or 'cannot' in rep_credit_err.lower(), rep_credit_err

            zero_cust_id = as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT (create_or_select_dealer_atomic('Zero Credit Dealer', '9000000002', NULL, NULL, NULL, 0, 'op-adm-zero-1', NULL, FALSE))->>'customer_id';",
                commit=True,
            )
            assert sql(f"SELECT is_unlimited_credit::TEXT FROM customers WHERE id = '{zero_cust_id}';") == 'false'
            sql(f"""
              UPDATE app_settings SET enforce_credit_limit = TRUE, seller_state_code = '27', seller_gstin = '27ABCDE1234F1Z5';
              UPDATE customers SET state_code = '27', gst_registration_type = 'REGISTERED' WHERE id = '{zero_cust_id}';
            """)
            zero_order_err = as_user_err(
                '10000000-0000-0000-0000-000000000001', 'admin',
                f"SELECT submit_order_atomic('{zero_cust_id}', '[{{\"variant_id\":\"40000000-0000-0000-0000-000000000003\",\"qty\":1}}]'::jsonb, 'draft-zero-1');"
            )
            assert 'credit limit exceeded' in zero_order_err.lower(), zero_order_err

            # Fix 3: handle_new_user flags duplicate manual dealer for review & rejects whitespace name
            sql("""
              INSERT INTO auth.users (id, email, raw_user_meta_data)
              VALUES ('10000000-0000-0000-0000-000000000091', 'dup_manual@test.local', '{"app_role":"customer","full_name":"Manual Dealer"}'::jsonb);
            """)
            assert sql("SELECT review_required::TEXT FROM customers WHERE id = '10000000-0000-0000-0000-000000000091';") == 'true'
            try:
                sql("""
                  INSERT INTO auth.users (id, email, raw_user_meta_data)
                  VALUES ('10000000-0000-0000-0000-000000000092', 'ws_name@test.local', '{"app_role":"customer","full_name":"   "}'::jsonb);
                """)
                raise AssertionError('Whitespace full_name should fail in handle_new_user')
            except RuntimeError as exc:
                assert 'empty' in str(exc).lower() or 'required' in str(exc).lower(), str(exc)

            try:
                sql("""
                  INSERT INTO auth.users (id, email, raw_user_meta_data)
                  VALUES ('10000000-0000-0000-0000-000000000093', 'missing_name@test.local', '{"app_role":"customer"}'::jsonb);
                """)
                raise AssertionError('Missing full_name should fail in handle_new_user')
            except RuntimeError as exc:
                assert 'empty' in str(exc).lower() or 'required' in str(exc).lower(), str(exc)
            try:
                sql("""
                  INSERT INTO auth.users (id, email, raw_user_meta_data)
                  VALUES ('10000000-0000-0000-0000-000000000094', 'null_name@test.local', '{"app_role":"customer","full_name":null}'::jsonb);
                """)
                raise AssertionError('Null full_name should fail in handle_new_user')
            except RuntimeError as exc:
                assert 'empty' in str(exc).lower() or 'required' in str(exc).lower(), str(exc)

            # Fix 4: Direct authenticated UPDATE on tally_config is blocked without CAS
            direct_tc_err = as_user_err(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "UPDATE tally_config SET company_name = 'Bypassed Co';"
            )
            assert 'update_tally_config_cas' in direct_tc_err, direct_tc_err

            # Fix 5: Changing tally_ledger_name with same client_operation_id fails with conflict
            as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT create_or_select_dealer_atomic('Adm Ledger Dealer', '9000000003', NULL, NULL, 'Ledger A', 1000, 'op-adm-ledger-1', NULL, FALSE);",
                commit=True,
            )
            ledger_conflict = as_user_err(
                '10000000-0000-0000-0000-000000000001', 'admin',
                "SELECT create_or_select_dealer_atomic('Adm Ledger Dealer', '9000000003', NULL, NULL, 'Ledger B', 1000, 'op-adm-ledger-1', NULL, FALSE);"
            )
            assert 'conflict' in ledger_conflict.lower(), ledger_conflict

            # Fix 7: Legacy customer update setting credit_limit > 0 without is_unlimited_credit succeeds cleanly
            as_user(
                '10000000-0000-0000-0000-000000000001', 'admin',
                f"UPDATE customers SET credit_limit = 250.00 WHERE id = '{zero_cust_id}';",
                commit=True,
            )
            assert sql(f"SELECT credit_limit::TEXT FROM customers WHERE id = '{zero_cust_id}';") == '250.00'

            print('ALL PHASE 2 POSTGRESQL CHECKS PASSED')
        finally:
            run_cmd('pg_ctl', '-D', data, '-m', 'fast', '-w', 'stop')


if __name__ == '__main__':
    main()
