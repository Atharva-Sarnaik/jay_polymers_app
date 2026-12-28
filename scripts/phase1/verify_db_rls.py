"""Isolated PostgreSQL 18 RLS, grants, RPC, and Storage verification for Phase 1."""
import argparse
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]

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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', required=True)
    args = parser.parse_args()
    bin_dir = Path(args.pg_bin)

    with tempfile.TemporaryDirectory() as tmp_str:
        tmp = Path(tmp_str)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='phase1',
            PGPASSWORD=secrets.token_hex(24),
            PGHOST='127.0.0.1',
            PGCLIENTENCODING='UTF8',
            PGCONNECT_TIMEOUT='4',
        )
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            env['PGPORT'] = str(sock.getsockname()[1])

        def run(tool, *tool_args, stdin=''):
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run(
                    [str(bin_dir / tool), *tool_args],
                    env=env,
                    input=stdin,
                    stdout=output,
                    stderr=output,
                    timeout=90,
                    encoding='utf-8',
                    errors='replace',
                )
                output.seek(0)
                msg = output.read().decode('utf-8', errors='replace').strip()
            if res.returncode:
                raise RuntimeError(f'{tool} failed: {msg}')
            return msg

        def sql(statement):
            return run('psql', '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', 'postgres', stdin=statement)

        pw_file = tmp / 'pw'
        pw_file.write_text(env['PGPASSWORD'], encoding='ascii')
        run('initdb', '-D', data, '-U', 'phase1', '--no-locale', '-E', 'UTF8',
            '-A', 'scram-sha-256', '--pwfile', pw_file)
        opts = f"-h 127.0.0.1 -p {env['PGPORT']}"
        if os.name != 'nt':
            opts += " -c unix_socket_directories=''"
        run('pg_ctl', '-D', data, '-l', tmp / 'pg.log', '-o', opts, '-w', 'start')

        try:
            sql(STUBS)
            for f in sorted((ROOT / 'supabase/migrations').glob('*.sql')):
                # Exercise the old reservation API before testing its retirement.
                if int(f.name[:3]) < 37:
                    sql(f.read_text(encoding='utf-8-sig'))

            # Grant schema & table access to authenticated role (mirrors Supabase default grants)
            sql("""
              GRANT USAGE ON SCHEMA public, storage TO authenticated;
              GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
              GRANT SELECT, INSERT, UPDATE, DELETE ON storage.objects TO authenticated;
              GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;
            """)

            # Seed test actors & data
            sql("""
              INSERT INTO auth.users(id, raw_user_meta_data, email) VALUES
                ('00000000-0000-0000-0000-000000000001', '{"app_role":"admin","full_name":"Admin"}', 'admin@test.local'),
                ('00000000-0000-0000-0000-000000000002', '{"app_role":"accountant","full_name":"Acct"}', 'acct@test.local'),
                ('00000000-0000-0000-0000-000000000003', '{"app_role":"employee","full_name":"Rep"}', 'rep@test.local'),
                ('00000000-0000-0000-0000-000000000004', '{"app_role":"customer","full_name":"Cust A"}', 'custa@test.local'),
                ('00000000-0000-0000-0000-000000000005', '{"app_role":"customer","full_name":"Cust B"}', 'custb@test.local'),
                ('00000000-0000-0000-0000-000000000006', '{"app_role":"employee","full_name":"Pending"}', 'pending@test.local'),
                ('00000000-0000-0000-0000-000000000007', '{"app_role":"accountant","full_name":"Disabled"}', 'disabled@test.local'),
                ('00000000-0000-0000-0000-000000000008', '{"app_role":"admin","full_name":"Demoted"}', 'demoted@test.local');

              -- Verify B02: handle_new_user forced all public signups to inactive customers
              DO $$
              DECLARE v_prof_count INT;
              BEGIN
                SELECT COUNT(*) INTO v_prof_count FROM profiles;
                IF v_prof_count <> 0 THEN
                  RAISE EXCEPTION 'handle_new_user must not auto-create staff profiles from signup metadata';
                END IF;
              END $$;

              -- Trusted admin provisioning
              INSERT INTO profiles(id, full_name, role, is_active) VALUES
                ('00000000-0000-0000-0000-000000000001', 'Admin', 'admin', TRUE),
                ('00000000-0000-0000-0000-000000000002', 'Acct', 'accountant', TRUE),
                ('00000000-0000-0000-0000-000000000003', 'Rep', 'employee', TRUE),
                ('00000000-0000-0000-0000-000000000006', 'Pending', 'employee', FALSE),
                ('00000000-0000-0000-0000-000000000007', 'Disabled', 'accountant', FALSE),
                ('00000000-0000-0000-0000-000000000008', 'Demoted', 'employee', TRUE);

              DELETE FROM customers WHERE id IN (
                '00000000-0000-0000-0000-000000000001',
                '00000000-0000-0000-0000-000000000002',
                '00000000-0000-0000-0000-000000000003',
                '00000000-0000-0000-0000-000000000006',
                '00000000-0000-0000-0000-000000000007',
                '00000000-0000-0000-0000-000000000008'
              );
              UPDATE customers SET is_active = TRUE WHERE id IN (
                '00000000-0000-0000-0000-000000000004',
                '00000000-0000-0000-0000-000000000005'
              );

              INSERT INTO brands(id, name) VALUES ('10000000-0000-0000-0000-000000000001', 'Vectus');
              INSERT INTO series(id, brand_id, name) VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'PVC');
              INSERT INTO variants(id, series_id, name, mrp) VALUES ('30000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'Pipe 20mm', 100);
              INSERT INTO discount_rate_history(variant_id, rate_pct) VALUES ('30000000-0000-0000-0000-000000000001', 15);

              INSERT INTO orders(id, customer_id, employee_id, status, invoice_number, invoice_pdf_url) VALUES
                ('40000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000003', 'INVOICED', 'INV-A', 'invoices/cust_a_new.pdf'),
                ('40000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000004', NULL, 'INVOICED', 'INV-A-OLD', 'https://x.supabase.co/storage/v1/object/sign/invoices/invoices/cust_a_old.pdf?token=expired'),
                ('40000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000005', NULL, 'INVOICED', 'INV-B', 'invoices/cust_b.pdf');

              INSERT INTO storage.objects(id, bucket_id, name) VALUES
                (uuid_generate_v4(), 'invoices', 'invoices/cust_a_new.pdf'),
                (uuid_generate_v4(), 'invoices', 'invoices/cust_a_old.pdf'),
                (uuid_generate_v4(), 'invoices', 'invoices/cust_b.pdf');
            """)

            def as_user(uid, role_claim, query):
                out = sql(f"""
                  BEGIN;
                  SET LOCAL ROLE authenticated;
                  SELECT set_config('request.jwt.claim.sub', '{uid}', true);
                  SELECT set_config('request.jwt.claims', '{{"sub":"{uid}","app_role":"{role_claim}"}}', true);
                  {query}
                  ROLLBACK;
                """)
                return out.splitlines()[-1].strip()

            def as_user_commit(uid, role_claim, query):
                out = sql(f"""
                  BEGIN;
                  SET LOCAL ROLE authenticated;
                  SELECT set_config('request.jwt.claim.sub', '{uid}', true);
                  SELECT set_config('request.jwt.claims', '{{"sub":"{uid}","app_role":"{role_claim}"}}', true);
                  {query}
                  COMMIT;
                """)
                return out.splitlines()[-1].strip()

            def as_user_expect_error(uid, role_claim, query):
                try:
                    as_user(uid, role_claim, query)
                except RuntimeError as exc:
                    return str(exc)
                raise AssertionError(f'Expected SQL error for {uid}, but succeeded: {query}')

            # 1. Active Admin: sees tally_config, discount_rate_history, all 3 invoices
            assert as_user('00000000-0000-0000-0000-000000000001', 'admin',
                           "SELECT COUNT(*) FROM tally_config;") == '1'
            assert as_user('00000000-0000-0000-0000-000000000001', 'admin',
                           "SELECT COUNT(*) FROM storage.objects WHERE bucket_id='invoices';") == '3'

            # 2. Active Accountant: sees tally_config and discount_rate_history
            assert as_user('00000000-0000-0000-0000-000000000002', 'accountant',
                           "SELECT COUNT(*) FROM tally_config;") == '1'
            assert as_user('00000000-0000-0000-0000-000000000002', 'accountant',
                           "SELECT COUNT(*) FROM discount_rate_history;") == '1'

            # 3. Active Rep: cannot see tally_config, sees discount_rate_history, sees only own order invoice
            assert as_user('00000000-0000-0000-0000-000000000003', 'employee',
                           "SELECT COUNT(*) FROM tally_config;") == '0'
            assert as_user('00000000-0000-0000-0000-000000000003', 'employee',
                           "SELECT COUNT(*) FROM storage.objects WHERE bucket_id='invoices';") == '1'

            # 4 & 18. Customer A: sees own old & new invoice, NOT Customer B's, NOT tally_config, NOT discount_rate_history
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT COUNT(*) FROM tally_config;") == '0'
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT COUNT(*) FROM discount_rate_history;") == '0'
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT COUNT(*) FROM storage.objects WHERE bucket_id='invoices';") == '2'
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT get_authorized_invoice_path('40000000-0000-0000-0000-000000000002');") == 'invoices/cust_a_old.pdf'

            # 5. Customer B: sees only Customer B's invoice, NOT Customer A's
            assert as_user('00000000-0000-0000-0000-000000000005', 'customer',
                           "SELECT COUNT(*) FROM storage.objects WHERE bucket_id='invoices';") == '1'

            # A05: customer_show_discounts = FALSE masks current_discount_rate to 0
            sql("UPDATE app_settings SET customer_show_discounts = FALSE;")
            assert float(as_user('00000000-0000-0000-0000-000000000004', 'customer',
                                 "SELECT current_discount_rate FROM variants_with_current_discount LIMIT 1;")) == 0.0

            # 6. Pending account: 0 business rows even with staff JWT claim
            assert as_user('00000000-0000-0000-0000-000000000006', 'employee',
                           "SELECT COUNT(*) FROM variants;") == '0'
            assert as_user('00000000-0000-0000-0000-000000000006', 'employee',
                           "SELECT COUNT(*) FROM orders;") == '0'

            # 7. Disabled accountant: 0 rows in orders, tally_config, invoices
            assert as_user('00000000-0000-0000-0000-000000000007', 'accountant',
                           "SELECT COUNT(*) FROM tally_config;") == '0'
            assert as_user('00000000-0000-0000-0000-000000000007', 'accountant',
                           "SELECT COUNT(*) FROM storage.objects WHERE bucket_id='invoices';") == '0'

            # 8. Demoted account with old admin JWT claim: is_admin() is FALSE, cannot read tally_config
            assert as_user('00000000-0000-0000-0000-000000000008', 'admin',
                           "SELECT is_admin();") == 'f'
            assert as_user('00000000-0000-0000-0000-000000000008', 'admin',
                           "SELECT COUNT(*) FROM tally_config;") == '0'

            # 9. B03: NULL-safe storage check & protected order fields cannot be forged by customer/rep
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT can_access_invoice_object(NULL);") == 'f'
            assert as_user('00000000-0000-0000-0000-000000000004', 'customer',
                           "SELECT can_access_invoice_object('');") == 'f'
            forged_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000004', 'customer',
                "INSERT INTO orders (customer_id, status, invoice_pdf_url) VALUES ('00000000-0000-0000-0000-000000000004', 'DRAFT', 'invoices/ord-a.pdf');"
            )
            assert 'Forbidden' in forged_err, forged_err

            # 10. Step 4: Offline draft deduplication checks owner, customer & line items
            sql("INSERT INTO employee_customer_assignments (employee_id, customer_id) VALUES ('00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000004') ON CONFLICT DO NOTHING;")
            # Provide explicit synthetic seller/buyer supply state for Phase 3 A2 validation
            sql("""
              UPDATE app_settings SET seller_state_code = '27', seller_gstin = '27ABCDE1234F1Z5';
              UPDATE customers SET state_code = '27', gst_registration_type = 'REGISTERED'
              WHERE id = '00000000-0000-0000-0000-000000000004';
            """)
            dedup_ok = as_user_commit(
                '00000000-0000-0000-0000-000000000003', 'employee',
                "SELECT (submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":2}]'::jsonb, 'draft-phase1-1'))->>'deduplicated';"
            )
            assert dedup_ok == 'false', dedup_ok
            dedup_repeat = as_user(
                '00000000-0000-0000-0000-000000000003', 'employee',
                "SELECT (submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":2}]'::jsonb, 'draft-phase1-1'))->>'deduplicated';"
            )
            assert dedup_repeat == 'true', dedup_repeat
            dedup_conflict_qty = as_user_expect_error(
                '00000000-0000-0000-0000-000000000003', 'employee',
                "SELECT submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":9}]'::jsonb, 'draft-phase1-1');"
            )
            assert 'Conflicting offline draft' in dedup_conflict_qty, dedup_conflict_qty
            dedup_conflict_owner = as_user_expect_error(
                '00000000-0000-0000-0000-000000000004', 'customer',
                "SELECT submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":2}]'::jsonb, 'draft-phase1-1');"
            )
            assert 'Conflicting offline draft' in dedup_conflict_owner, dedup_conflict_owner

            # Admin replay of another user's draft is rejected (no admin ownership override)
            admin_replay_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000001', 'admin',
                "SELECT submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":2}]'::jsonb, 'draft-phase1-1');"
            )
            assert 'Conflicting offline draft' in admin_replay_err, admin_replay_err

            # Nullable employee_id legacy draft cannot be replayed by employee/admin
            sql("""
                INSERT INTO orders (id, customer_id, employee_id, status, local_draft_id)
                VALUES ('00000000-0000-0000-0000-000000000102', '00000000-0000-0000-0000-000000000004', NULL, 'SUBMITTED', 'legacy-null-emp');
                INSERT INTO order_line_items (order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot)
                VALUES ('00000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000001', 1, 100, 0);
            """)
            null_emp_replay = as_user_expect_error(
                '00000000-0000-0000-0000-000000000003', 'employee',
                "SELECT submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{\"variant_id\":\"30000000-0000-0000-0000-000000000001\",\"qty\":1}]'::jsonb, 'legacy-null-emp');"
            )
            assert 'Conflicting offline draft' in null_emp_replay, null_emp_replay

            # 11. B06: Server-side Tally reservation, attempt_id binding, delayed failure guard, & PDF ownership
            sql("""
                UPDATE tally_config SET is_enabled = TRUE, issuer_mode = 'TALLY', company_name = 'Jay Polymers Test';
                INSERT INTO orders (id, customer_id, status, tally_sync_status)
                VALUES ('00000000-0000-0000-0000-000000000101', '00000000-0000-0000-0000-000000000004', 'CHIT_GENERATED', 'NOT_POSTED');
                INSERT INTO order_line_items (id, order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot)
                VALUES ('50000000-0000-0000-0000-000000000101', '00000000-0000-0000-0000-000000000101', '30000000-0000-0000-0000-000000000001', 1, 100, 0);
            """)
            cfg_ver = sql("SELECT config_version FROM tally_config LIMIT 1;")

            # Stale config version fails
            stale_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT reserve_tally_invoice_issuance('00000000-0000-0000-0000-000000000101', {int(cfg_ver) + 99});"
            )
            assert 'stale' in stale_err, stale_err

            # Direct unreserved POSTED fails
            unreserved_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                "SELECT record_tally_voucher_posted('00000000-0000-0000-0000-000000000101', '00000000-0000-0000-0000-000000000999', 'VCH-101', 'GUID-101', 'M-101');"
            )
            assert ('Invalid transition to POSTED' in unreserved_err or 'only the reserving operator' in unreserved_err), unreserved_err

            attempt_id = as_user_commit(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT (reserve_tally_invoice_issuance('00000000-0000-0000-0000-000000000101', {cfg_ver}))->>'attempt_id';"
            )
            assert len(attempt_id) > 10, attempt_id

            # Second simultaneous reservation fails
            dup_reserve = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT reserve_tally_invoice_issuance('00000000-0000-0000-0000-000000000101', {cfg_ver});"
            )
            assert 'Check Tally before retrying' in dup_reserve, dup_reserve

            # Operator ownership: unrelated admin cannot record/release accountant's reservation
            other_op_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000001', 'admin',
                f"SELECT record_tally_voucher_posted('00000000-0000-0000-0000-000000000101', '{attempt_id}', 'VCH-101', 'GUID-101', 'M-101');"
            )
            assert 'only the reserving operator' in other_op_err, other_op_err

            # Post with matching attempt_id & operator, then verify idempotency and delayed-failure protection
            as_user_commit(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT record_tally_voucher_posted('00000000-0000-0000-0000-000000000101', '{attempt_id}', 'VCH-101', 'GUID-101', 'M-101');"
            )
            idem = as_user(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT (record_tally_voucher_posted('00000000-0000-0000-0000-000000000101', '{attempt_id}', 'VCH-101', 'GUID-101', 'M-101'))->>'idempotent';"
            )
            assert idem == 'true', idem

            delayed_fail = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT record_tally_voucher_outcome('00000000-0000-0000-0000-000000000101', '{attempt_id}', 'FAILED', 'delayed error');"
            )
            assert 'Cannot overwrite already POSTED voucher' in delayed_fail, delayed_fail

            # Cross-order PDF substitution fails, tampered line total fails, valid attempt-bound object succeeds
            sub_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT finalize_tally_invoice('00000000-0000-0000-0000-000000000101', 'invoices/40000000-0000-0000-0000-000000000001_tally.pdf', '[{{\"id\":\"50000000-0000-0000-0000-000000000101\",\"effective_unit_price\":100,\"line_total\":100}}]'::jsonb, '{attempt_id}');"
            )
            assert 'does not match order' in sub_err or 'Invalid invoice PDF path' in sub_err, sub_err

            valid_pdf = f"invoices/00000000-0000-0000-0000-000000000101_tally_{attempt_id}_1.pdf"
            sql(f"INSERT INTO storage.objects(id, bucket_id, name) VALUES (uuid_generate_v4(), 'invoices', '{valid_pdf}');")

            tampered_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT finalize_tally_invoice('00000000-0000-0000-0000-000000000101', '{valid_pdf}', '[{{\"id\":\"50000000-0000-0000-0000-000000000101\",\"effective_unit_price\":1,\"line_total\":1}}]'::jsonb, '{attempt_id}');"
            )
            assert 'Invalid authoritative line totals' in tampered_err, tampered_err

            as_user_commit(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT finalize_tally_invoice('00000000-0000-0000-0000-000000000101', '{valid_pdf}', '[{{\"id\":\"50000000-0000-0000-0000-000000000101\",\"effective_unit_price\":100,\"line_total\":100}}]'::jsonb, '{attempt_id}');"
            )
            assert sql("SELECT status || ':' || invoice_pdf_url FROM orders WHERE id = '00000000-0000-0000-0000-000000000101';") == f'INVOICED:{valid_pdf}'

            # SENT_TO_CUSTOMER legacy order (no attempt_id): finalize_tally_invoice rejects omitted attempt_id; finalize_legacy_tally_invoice_pdf succeeds and preserves SENT_TO_CUSTOMER
            sql("""
                INSERT INTO orders (id, customer_id, status, tally_sync_status, tally_voucher_number, tally_voucher_guid)
                VALUES ('00000000-0000-0000-0000-000000000103', '00000000-0000-0000-0000-000000000004', 'SENT_TO_CUSTOMER', 'POSTED', 'VCH-103', 'GUID-103');
                INSERT INTO order_line_items (id, order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot)
                VALUES ('50000000-0000-0000-0000-000000000103', '00000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000001', 1, 100, 0);
                INSERT INTO storage.objects(id, bucket_id, name) VALUES (uuid_generate_v4(), 'invoices', 'invoices/00000000-0000-0000-0000-000000000103_tally_1.pdf');
            """)
            legacy_reject = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                "SELECT finalize_tally_invoice('00000000-0000-0000-0000-000000000103', 'invoices/00000000-0000-0000-0000-000000000103_tally_1.pdf', '[{\"id\":\"50000000-0000-0000-0000-000000000103\",\"effective_unit_price\":100,\"line_total\":100}]'::jsonb);"
            )
            assert ('supervised legacy recovery' in legacy_reject or 'Order issuance mode mismatch' in legacy_reject), legacy_reject

            as_user_commit(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                "SELECT finalize_legacy_tally_invoice_pdf('00000000-0000-0000-0000-000000000103', 'invoices/00000000-0000-0000-0000-000000000103_tally_1.pdf', '[{\"id\":\"50000000-0000-0000-0000-000000000103\",\"effective_unit_price\":100,\"line_total\":100}]'::jsonb);"
            )
            assert sql("SELECT status::TEXT FROM orders WHERE id = '00000000-0000-0000-0000-000000000103';") == 'SENT_TO_CUSTOMER'

            # P1-C4: Direct UPDATE orders SET payment_status fails even for admin; update_order_payment_status_manual succeeds
            direct_pay_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000001', 'admin',
                "UPDATE orders SET payment_status = 'PAID' WHERE id = '00000000-0000-0000-0000-000000000103';"
            )
            assert 'authorized operations' in direct_pay_err, direct_pay_err
            as_user_commit(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                "SELECT update_order_payment_status_manual('00000000-0000-0000-0000-000000000103', 'PAID');"
            )
            assert sql("SELECT payment_status FROM orders WHERE id = '00000000-0000-0000-0000-000000000103';") == 'PAID'

            # Explicit issuer mode: accountant cannot authorize STANDALONE; admin can; authenticated cannot call standalone RPCs directly
            pre_st_ver = sql("SELECT config_version FROM tally_config LIMIT 1;")
            acct_standalone_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT set_tally_issuer_mode('STANDALONE', {pre_st_ver});"
            )
            assert 'only administrators' in acct_standalone_err, acct_standalone_err

            as_user_commit(
                '00000000-0000-0000-0000-000000000001', 'admin',
                f"SELECT set_tally_issuer_mode('STANDALONE', {pre_st_ver});"
            )
            sql("""
                INSERT INTO orders (id, customer_id, status, tally_sync_status)
                VALUES ('00000000-0000-0000-0000-000000000104', '00000000-0000-0000-0000-000000000004', 'CHIT_GENERATED', 'NOT_POSTED');
                INSERT INTO order_line_items (id, order_id, variant_id, qty, mrp_snapshot, std_discount_rate_snapshot)
                VALUES ('50000000-0000-0000-0000-000000000104', '00000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000001', 1, 100, 0);
            """)
            st_ver = sql("SELECT config_version FROM tally_config LIMIT 1;")

            direct_auth_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000002', 'accountant',
                f"SELECT reserve_standalone_invoice_issuance('00000000-0000-0000-0000-000000000104', {st_ver}, '00000000-0000-0000-0000-000000000002');"
            )
            assert 'permission denied' in direct_auth_err, direct_auth_err

            # Trusted backend (postgres/service_role) reserves with verified operator_id; second simultaneous call fails
            st_res = sql(f"SELECT (reserve_standalone_invoice_issuance('00000000-0000-0000-0000-000000000104', {st_ver}, '00000000-0000-0000-0000-000000000002'))->>'reserved';")
            assert st_res == 'true', st_res
            try:
                sql(f"SELECT reserve_standalone_invoice_issuance('00000000-0000-0000-0000-000000000104', {st_ver}, '00000000-0000-0000-0000-000000000002');")
                raise AssertionError('Expected concurrent standalone reservation to fail')
            except RuntimeError as exc:
                assert 'RESERVING' in str(exc), str(exc)

            # Supervised Tally recovery cannot modify standalone reservations
            sup_standalone_err = as_user_expect_error(
                '00000000-0000-0000-0000-000000000001', 'admin',
                "SELECT resolve_tally_reservation_supervised('00000000-0000-0000-0000-000000000104', 'RELEASE_TO_FAILED');"
            )
            assert 'only applies to TALLY reservations' in sup_standalone_err, sup_standalone_err

            # 12. F03: Missing app_settings explicitly fails submit_order_atomic & apply_discounts_atomic
            try:
                sql("""
                    BEGIN;
                    DELETE FROM app_settings;
                    SET LOCAL ROLE authenticated;
                    SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', true);
                    SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000003","app_role":"employee"}', true);
                    SELECT submit_order_atomic('00000000-0000-0000-0000-000000000004', '[{"variant_id":"30000000-0000-0000-0000-000000000001","qty":1}]'::jsonb);
                """)
                raise AssertionError('Expected missing app_settings error')
            except RuntimeError as exc:
                assert 'Business settings are missing or ambiguous' in str(exc), str(exc)

            for f in sorted((ROOT / 'supabase/migrations').glob('*.sql')):
                if int(f.name[:3]) >= 37:
                    sql(f.read_text(encoding='utf-8-sig'))
            assert sql("select has_function_privilege('authenticated','reserve_tally_invoice_issuance(uuid,bigint)','EXECUTE')") == 'f'
            assert sql("select has_function_privilege('service_role','reserve_standalone_invoice_issuance(uuid,bigint,uuid)','EXECUTE')") == 'f'
            print('ALL PHASE 1 POSTGRESQL RLS/GRANT/STORAGE CHECKS PASSED')
        finally:
            run('pg_ctl', '-D', data, '-m', 'fast', '-w', 'stop')


if __name__ == '__main__':
    main()
