"""Phase 5 PostgreSQL verification on a disposable local cluster (T07, T08, T10, T11, T12).

Applies migrations 001..034 and verifies worker registration, read-only job claims,
revocation, audited master unlink, and signed decimal stock observations.
"""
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
from pg_tools import pg_ctl_start_options, resolve_pg_tool, verify_pg_tools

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

    with tempfile.TemporaryDirectory(prefix='jay_p5_pg_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='p5test',
            PGPASSWORD=secrets.token_hex(24),
            PGHOST='127.0.0.1',
            PGCLIENTENCODING='UTF8',
            PGCONNECT_TIMEOUT='5',
        )
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            env['PGPORT'] = str(sock.getsockname()[1])

        def run(tool, *tool_args, stdin=''):
            exe = pg_bins.get(tool) or resolve_pg_tool(bin_dir, tool)
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run(
                    [str(exe), *tool_args],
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

        def sql(statement, db='test_p5'):
            return run('psql', '-d', db, '-Atq', '-v', 'ON_ERROR_STOP=1', stdin=statement)

        def assert_fails(statement, expected_substr, label):
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run(
                    [str(pg_bins['psql']), '-d', 'test_p5', '-Atq', '-v', 'ON_ERROR_STOP=1'],
                    env=env,
                    input=statement,
                    stdout=output,
                    stderr=output,
                    timeout=60,
                    encoding='utf-8',
                    errors='replace',
                )
                output.seek(0)
                msg = output.read().decode('utf-8', errors='replace').strip()
            if res.returncode == 0 or expected_substr.lower() not in msg.lower():
                raise AssertionError(f'{label}: expected {expected_substr!r}, got rc={res.returncode}, msg={msg}')

        pw = tmp / 'pw'
        pw.write_text(env['PGPASSWORD'], encoding='utf-8')
        run('initdb', '-D', str(data), '-U', env['PGUSER'], '-A', 'scram-sha-256', '--pwfile', str(pw), '-E', 'UTF8', '--no-locale')
        run('pg_ctl', '-D', str(data), '-o', pg_ctl_start_options(env['PGPORT']), '-l', str(tmp / 'pg.log'), '-w', 'start')
        try:
            sql('CREATE DATABASE test_p5;', db='postgres')
            sql(STUBS)
            for mig in sorted((ROOT / 'supabase' / 'migrations').glob('*.sql')):
                run('psql', '-d', 'test_p5', '-q', '-v', 'ON_ERROR_STOP=1', '-f', str(mig))

            admin_id = '11111111-1111-1111-1111-111111111111'
            cust_id = '22222222-2222-2222-2222-222222222222'
            brand_id = '33333333-3333-3333-3333-333333333333'
            series_id = '44444444-4444-4444-4444-444444444444'
            var_id = '55555555-5555-5555-5555-555555555555'

            sql(f"""
                INSERT INTO auth.users (id, email, raw_user_meta_data)
                  VALUES ('{admin_id}', 'admin@test.local', '{{"full_name":"Admin"}}'::jsonb);
                INSERT INTO profiles (id, full_name, role, is_active, lifecycle_state)
                  VALUES ('{admin_id}', 'Admin', 'admin', TRUE, 'ACTIVE')
                  ON CONFLICT (id) DO UPDATE SET role='admin', is_active=TRUE, lifecycle_state='ACTIVE';
                INSERT INTO brands (id, name) VALUES ('{brand_id}', 'TestBrand');
                INSERT INTO series (id, brand_id, name) VALUES ('{series_id}', '{brand_id}', 'TestSeries');
                INSERT INTO variants (id, series_id, name, mrp, tally_stock_item_name, tally_guid)
                  VALUES ('{var_id}', '{series_id}', 'Pipe 1', 100, 'Pipe 1', 'guid-v1');
                INSERT INTO customers (id, name, is_active, lifecycle_state, tally_ledger_name, tally_guid)
                  VALUES ('{cust_id}', 'Dealer 1', TRUE, 'ACTIVE', 'Dealer 1', 'guid-c1');
                UPDATE tally_config SET company_name = 'Sandbox Co', is_enabled = TRUE, issuer_mode = 'TALLY';
            """)

            as_admin = f"SET LOCAL request.jwt.claim.sub = '{admin_id}'; SET LOCAL request.jwt.claim.role = 'authenticated'; SET LOCAL ROLE authenticated;"

            # T11: Worker registration (read-only default)
            worker_id = sql(f"""
                BEGIN;
                {as_admin}
                SELECT (register_tally_worker('local', 'Sandbox Co', 'Win Worker 1', 'hash-ok', 'co-guid', TRUE, FALSE)) ->> 'worker_id';
                COMMIT;
            """).splitlines()[-1].strip()
            assert worker_id, 'worker_id must be returned'

            # Invalid: read_only worker cannot post vouchers
            assert_fails(f"""
                BEGIN;
                {as_admin}
                SELECT register_tally_worker('local', 'Sandbox Co', 'Bad', 'hash-bad', NULL, TRUE, TRUE);
                COMMIT;
            """, 'read_only worker cannot post vouchers', 'T11 read_only+post')

            sql(f"""
                INSERT INTO tally_worker_jobs (environment, company_name, job_type, requested_by)
                VALUES ('local', 'Sandbox Co', 'POST_SALES_VOUCHER', '{admin_id}'),
                       ('local', 'Sandbox Co', 'FETCH_LEDGERS', '{admin_id}');
            """)

            # Read-only worker claims ONLY FETCH_LEDGERS (now returns claim_generation)
            claim_json = sql("SELECT claim_tally_worker_job('hash-ok', 60, 'co-guid');").splitlines()[-1].strip()
            import json
            claim = json.loads(claim_json)
            assert claim['job_type'] == 'FETCH_LEDGERS', f"expected FETCH_LEDGERS, got {claim}"
            assert claim['claim_generation'] == 1, f"expected claim_generation=1, got {claim}"
            job_id = claim['job_id']

            # Wrong company GUID rejected
            assert_fails("SELECT claim_tally_worker_job('hash-ok', 60, 'wrong-guid');", 'WORKER_COMPANY_MISMATCH', 'T11 company_guid mismatch')

            # Lease renewal with valid claim_generation succeeds; stale generation fails
            assert json.loads(sql(f"SELECT renew_tally_worker_lease('hash-ok', '{job_id}', 1, 60);").splitlines()[-1])['renewed'] is True
            assert json.loads(sql(f"SELECT renew_tally_worker_lease('hash-ok', '{job_id}', 99, 60);").splitlines()[-1])['renewed'] is False

            # Stale completion rejected; matching claim_generation completes
            assert json.loads(sql(f"SELECT complete_tally_worker_job('hash-ok', '{job_id}', 99, '{{\"ok\":true}}'::jsonb);").splitlines()[-1])['completed'] is False
            assert json.loads(sql(f"SELECT complete_tally_worker_job('hash-ok', '{job_id}', 1, '{{\"ok\":true}}'::jsonb);").splitlines()[-1])['completed'] is True

            # Sensitive token_sha256 column is NOT readable by authenticated role
            assert_fails(f"BEGIN; {as_admin} SELECT token_sha256 FROM tally_workers; COMMIT;", 'permission denied', 'T11 token_sha256 hidden')

            # T10: record_tally_master_setup_result RPC works for admin
            run_res = json.loads(sql(f"""
                BEGIN;
                {as_admin}
                SELECT record_tally_master_setup_result('Sandbox Co', 'CUSTOMER_LEDGER', '{cust_id}', 'Dealer 1', 'VERIFIED', 'readback ok');
                COMMIT;
            """).splitlines()[-1])
            assert run_res['status'] == 'VERIFIED'

            assert_fails("SELECT claim_tally_worker_job('unknown-hash', 60, NULL);", 'WORKER_UNAUTHORIZED', 'T11 unknown worker')
            assert_fails(f"BEGIN; {as_admin} SELECT claim_tally_worker_job('hash-ok', 60, NULL); COMMIT;", 'permission denied', 'T11 authenticated cannot claim')

            # Revoke worker -> cannot claim
            sql(f"BEGIN; {as_admin} SELECT revoke_tally_worker('{worker_id}'); COMMIT;")
            assert_fails("SELECT claim_tally_worker_job('hash-ok', 60, NULL);", 'WORKER_REVOKED', 'T11 revoked worker')

            # T12: Audited unlink clears mapping and preserves audit trail
            cfg_ver = int(sql('SELECT config_version FROM tally_config LIMIT 1;').splitlines()[-1].strip())
            sql(f"""
                BEGIN;
                {as_admin}
                SELECT unlink_customer_tally_ledger('{cust_id}', {cfg_ver}, 'Sandbox Co', 'renamed in Tally');
                SELECT unlink_variant_tally_stock_item('{var_id}', {cfg_ver}, 'Sandbox Co', 'renamed in Tally');
                COMMIT;
            """)
            assert sql(f"SELECT COALESCE(tally_ledger_name, 'NULL') FROM customers WHERE id = '{cust_id}';").splitlines()[-1].strip() == 'NULL'
            assert sql(f"SELECT COALESCE(tally_stock_item_name, 'NULL') FROM variants WHERE id = '{var_id}';").splitlines()[-1].strip() == 'NULL'
            audit_cnt = int(sql("SELECT COUNT(*) FROM audit_logs WHERE operation IN ('TALLY_CUSTOMER_UNLINKED','TALLY_VARIANT_UNLINKED');").splitlines()[-1].strip())
            assert audit_cnt == 2, f'expected 2 unlink audits, got {audit_cnt}'

            # T08: Signed decimal stock observations
            sql(f"""
                INSERT INTO tally_stock_observations (company_name, variant_id, source_qty, source_unit, target_unit, converted_qty, status)
                VALUES ('Sandbox Co', '{var_id}', -5.2500, 'Nos', 'Nos', -5.2500, 'NEGATIVE'),
                       ('Sandbox Co', '{var_id}', 22.7500, 'Mtr', 'Mtr', 22.7500, 'VALID');
            """)
            assert int(sql('SELECT COUNT(*) FROM tally_stock_observations;').splitlines()[-1].strip()) == 2

            # Migration 036 checks: heartbeat, can_read_masters, company_guid scoping, enqueue allowlist, stock obs RPC
            sql(f"""
                UPDATE tally_config SET worker_mode_enabled = TRUE, company_guid = 'co-guid-1';
                INSERT INTO tally_workers (environment, company_name, company_guid, display_name, token_sha256, read_only, can_read_masters, can_post_vouchers, created_by)
                VALUES ('local', 'Sandbox Co', 'co-guid-1', 'NoMasterWorker', 'hash-nomaster', TRUE, FALSE, FALSE, '{admin_id}'),
                       ('local', 'Sandbox Co', 'co-guid-2', 'OtherGuidWorker', 'hash-guid2', TRUE, TRUE, FALSE, '{admin_id}');
                INSERT INTO tally_worker_jobs (environment, company_name, company_guid, job_type, requested_by)
                VALUES ('local', 'Sandbox Co', 'co-guid-1', 'FETCH_LEDGERS', '{admin_id}');
            """)
            assert json.loads(sql("SELECT heartbeat_tally_worker('hash-nomaster', 'co-guid-1');").splitlines()[-1])['ok'] is True
            assert_fails(f"BEGIN; {as_admin} SELECT heartbeat_tally_worker('hash-nomaster', 'co-guid-1'); COMMIT;", 'permission denied', '036 authenticated cannot heartbeat')

            # Worker with can_read_masters = FALSE MUST NOT claim FETCH_LEDGERS
            nm_claim = json.loads(sql("SELECT claim_tally_worker_job('hash-nomaster', 60, 'co-guid-1');").splitlines()[-1])
            assert nm_claim['claimed'] is False, f'expected can_read_masters=FALSE to skip FETCH_LEDGERS, got {nm_claim}'

            # Worker with same company_name but different company_guid MUST NOT claim co-guid-1 job
            g2_claim = json.loads(sql("SELECT claim_tally_worker_job('hash-guid2', 60, 'co-guid-2');").splitlines()[-1])
            assert g2_claim['claimed'] is False, f'expected company_guid mismatch to skip job, got {g2_claim}'

            # enqueue_tally_worker_job allows read-only job, rejects write job and mismatched company_guid
            enq = json.loads(sql(f"""
                BEGIN;
                {as_admin}
                SELECT enqueue_tally_worker_job('local', 'Sandbox Co', 'co-guid-1', 'TEST_CONNECTION', '{{}}'::jsonb);
                COMMIT;
            """).splitlines()[-1])
            assert enq['status'] == 'PENDING'
            assert_fails(f"""
                BEGIN;
                {as_admin}
                SELECT enqueue_tally_worker_job('local', 'Sandbox Co', 'co-guid-1', 'POST_SALES_VOUCHER', '{{}}'::jsonb);
                COMMIT;
            """, 'READ_ONLY_MODE', '036 enqueue blocks write job')
            assert_fails(f"""
                BEGIN;
                {as_admin}
                SELECT enqueue_tally_worker_job('local', 'Sandbox Co', 'wrong-guid', 'TEST_CONNECTION', '{{}}'::jsonb);
                COMMIT;
            """, 'company GUID mismatch', '036 enqueue blocks mismatched company_guid')

            # record_tally_stock_observations rejects stale config_version and persists raw_source_balance and reason
            cur_cfg_ver = int(sql('SELECT config_version FROM tally_config LIMIT 1;').splitlines()[-1].strip())
            if cur_cfg_ver != cfg_ver:
                assert_fails(f"""
                    BEGIN;
                    {as_admin}
                    SELECT record_tally_stock_observations(
                        {cfg_ver},
                        'Sandbox Co',
                        '[{{"variant_id":"{var_id}","raw_source_balance":"37.25","target_unit":"Nos","status":"MISSING","reason":"Missing stock unit"}}]'::jsonb
                    );
                    COMMIT;
                """, 'Stale Tally configuration version', '036 stock obs rejects stale config_version')
            obs_res = json.loads(sql(f"""
                BEGIN;
                {as_admin}
                SELECT record_tally_stock_observations(
                    {cur_cfg_ver},
                    'Sandbox Co',
                    '[{{"variant_id":"{var_id}","raw_source_balance":"37.25","target_unit":"Nos","status":"MISSING","reason":"Missing stock unit"}}]'::jsonb
                );
                COMMIT;
            """).splitlines()[-1])
            assert obs_res['inserted_count'] == 1
            assert int(sql("SELECT COUNT(*) FROM tally_stock_observations WHERE raw_source_balance = '37.25' AND status = 'MISSING';").splitlines()[-1]) == 1

            print('ALL PHASE 5 POSTGRESQL CHECKS PASSED')
        finally:
            try:
                run('pg_ctl', '-D', str(data), '-m', 'immediate', '-w', 'stop')
            except Exception:
                pass


if __name__ == '__main__':
    main()
