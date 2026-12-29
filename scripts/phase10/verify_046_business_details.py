"""Disposable PostgreSQL verification for migration 046_dealer_business_details.sql."""
from __future__ import annotations

import argparse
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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--pg-bin', default=r'C:\Program Files\PostgreSQL\18\bin')
    args = parser.parse_args()
    bin_dir = Path(args.pg_bin)
    verify_pg_tools(bin_dir)

    with tempfile.TemporaryDirectory() as tmp_str:
        tmp = Path(tmp_str)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='verify046',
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
                    timeout=90,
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

        def expect_fail(label: str, statement: str, expected_substr: str) -> None:
            try:
                sql(statement)
            except RuntimeError as exc:
                if expected_substr.lower() not in str(exc).lower():
                    raise AssertionError(f'{label}: expected {expected_substr!r}, got {exc}')
                print(f'PASS (blocked): {label}')
                return
            raise AssertionError(f'{label}: expected failure containing {expected_substr!r}, but succeeded')

        pw_file = tmp / 'pw'
        pw_file.write_text(env['PGPASSWORD'], encoding='ascii')
        run('initdb', '-D', data, '-U', 'verify046', '--no-locale', '-E', 'UTF8',
            '-A', 'scram-sha-256', '--pwfile', pw_file)
        run('pg_ctl', '-D', data, '-l', tmp / 'pg.log',
            '-o', pg_ctl_start_options(env['PGPORT']), '-w', 'start')

        try:
            sql(STUBS)
            migrations = sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
            for mig in migrations:
                sql(mig.read_text(encoding='utf-8'))
            print(f'PASS: Applied {len(migrations)} migrations ({migrations[0].name} .. {migrations[-1].name})')

            # Seed synthetic users, dealers, memberships, and seller state.
            # Note: customer users exist in auth.users + dealer_memberships (not profiles;
            # app_role enum only has admin/employee/accountant).
            sql("""
                INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
                  ('00000000-0000-0000-0000-0000000000a1', 'dealer1@example.test', '{"full_name":"Dealer One","business_name":"Dealer 1 Co","app_role":"customer"}'::jsonb),
                  ('00000000-0000-0000-0000-0000000000a2', 'dealer2@example.test', '{"full_name":"Dealer Two","business_name":"Dealer 2 Co","app_role":"customer"}'::jsonb),
                  ('00000000-0000-0000-0000-0000000000e1', 'rep@example.test', '{"full_name":"Rep User","app_role":"employee"}'::jsonb);
                INSERT INTO profiles(id, full_name, role, is_active, lifecycle_state)
                  VALUES ('00000000-0000-0000-0000-0000000000e1', 'Rep User', 'employee', true, 'ACTIVE')
                  ON CONFLICT (id) DO UPDATE SET role='employee', is_active=true, lifecycle_state='ACTIVE';
                INSERT INTO customers(id, name, is_active, lifecycle_state, credit_limit) VALUES
                  ('00000000-0000-0000-0000-0000000000c1', 'Dealer 1 Co', true, 'ACTIVE', 50000),
                  ('00000000-0000-0000-0000-0000000000c2', 'Dealer 2 Co', true, 'ACTIVE', 75000)
                  ON CONFLICT (id) DO NOTHING;
                INSERT INTO dealer_memberships(user_id, customer_id, is_primary, lifecycle_state) VALUES
                  ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1', true, 'ACTIVE'),
                  ('00000000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-0000000000c2', true, 'ACTIVE')
                  ON CONFLICT (user_id, customer_id) DO UPDATE SET lifecycle_state='ACTIVE';
                UPDATE app_settings SET seller_gstin = '27AAAAA0000A1Z5', seller_state_code = '27';
            """)

            as_d1 = """
                SET LOCAL ROLE authenticated;
                SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
                SELECT set_config('request.jwt.claim.role', 'authenticated', true);
                SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated","app_role":"customer"}', true);
            """
            as_rep = """
                SET LOCAL ROLE authenticated;
                SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e1', true);
                SELECT set_config('request.jwt.claim.role', 'authenticated', true);
                SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","app_role":"employee"}', true);
            """

            # 1. Valid REGISTERED GSTIN update succeeds and derives state_code.
            out = sql(f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'REGISTERED', '24abcde1234f1z5', NULL, 'Ahmedabad, GJ', '9876543210'
                );
                COMMIT;
            """)
            assert '"gstin": "24ABCDE1234F1Z5"' in out or '"gstin":"24ABCDE1234F1Z5"' in out, out
            assert '"state_code": "24"' in out or '"state_code":"24"' in out, out
            # Credit limit untouched.
            credit = sql("SELECT credit_limit::int FROM customers WHERE id='00000000-0000-0000-0000-0000000000c1'")
            assert credit == '50000', credit
            # Tax regime now resolves cleanly to INTERSTATE (27 -> 24).
            regime = sql("""
                SELECT resolve_supply_tax_regime(
                  '27', '27AAAAA0000A1Z5', state_code, gstin, gst_registration_type
                )->>'regime'
                FROM customers WHERE id='00000000-0000-0000-0000-0000000000c1'
            """)
            assert regime == 'INTERSTATE', regime
            print('PASS: REGISTERED GSTIN saved, credit preserved, regime=INTERSTATE')

            # 2. Valid UNREGISTERED update clears GSTIN and sets state_code.
            sql(f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'UNREGISTERED', NULL, '27', 'Pune, MH', NULL
                );
                COMMIT;
            """)
            row = sql("""
                SELECT COALESCE(gstin, '<NULL>') || '|' || state_code || '|' || gst_registration_type
                FROM customers WHERE id='00000000-0000-0000-0000-0000000000c1'
            """)
            assert row == '<NULL>|27|UNREGISTERED', row
            regime = sql("""
                SELECT resolve_supply_tax_regime(
                  '27', '27AAAAA0000A1Z5', state_code, gstin, gst_registration_type
                )->>'regime'
                FROM customers WHERE id='00000000-0000-0000-0000-0000000000c1'
            """)
            assert regime == 'LOCAL', regime
            print('PASS: UNREGISTERED cleared GSTIN, saved state_code, regime=LOCAL')

            # 3. Negative security & validation checks.
            expect_fail('cross-dealer edit blocked', f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c2',
                  'UNREGISTERED', NULL, '27', NULL, NULL
                );
                COMMIT;
            """, 'Access denied')
            expect_fail('employee cannot call customer RPC', f"""
                BEGIN; {as_rep}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'UNREGISTERED', NULL, '27', NULL, NULL
                );
                COMMIT;
            """, 'Only customer/dealer')
            expect_fail('invalid GSTIN rejected', f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'REGISTERED', 'INVALID', NULL, NULL, NULL
                );
                COMMIT;
            """, 'valid 15-character GSTIN')
            expect_fail('conflicting state_code rejected', f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'REGISTERED', '27ABCDE1234F1Z5', '24', NULL, NULL
                );
                COMMIT;
            """, 'conflicts')
            expect_fail('UNREGISTERED with GSTIN rejected', f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'UNREGISTERED', '27ABCDE1234F1Z5', '27', NULL, NULL
                );
                COMMIT;
            """, 'must be blank')
            expect_fail('UNREGISTERED missing state_code rejected', f"""
                BEGIN; {as_d1}
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'UNREGISTERED', NULL, NULL, NULL, NULL
                );
                COMMIT;
            """, 'valid place-of-supply')
            expect_fail('anon execute revoked', """
                BEGIN;
                SET LOCAL ROLE anon;
                SELECT update_my_dealer_business_details(
                  '00000000-0000-0000-0000-0000000000c1',
                  'UNREGISTERED', NULL, '27', NULL, NULL
                );
                COMMIT;
            """, 'permission denied')
            print('ALL 046 CHECKS PASSED')
        finally:
            run('pg_ctl', '-D', data, '-m', 'fast', '-w', 'stop')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
