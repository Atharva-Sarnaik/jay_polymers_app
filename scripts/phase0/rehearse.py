"""Rehearse on a fresh temporary PostgreSQL cluster. Never reuse a server."""
import argparse
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
# Minimal fixtures for migration dependencies, not a Supabase emulator.
STUBS = """
CREATE ROLE supabase_auth_admin;
CREATE ROLE authenticated;
CREATE ROLE anon;
CREATE ROLE service_role;
CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid PRIMARY KEY, raw_user_meta_data jsonb, email text);
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
CREATE FUNCTION auth.role() RETURNS text LANGUAGE sql AS $$ SELECT NULL::text $$;
CREATE SCHEMA storage;
CREATE TABLE storage.buckets(id text PRIMARY KEY, name text, public boolean,
  file_size_limit bigint, allowed_mime_types text[]);
CREATE TABLE storage.objects(id uuid PRIMARY KEY, bucket_id text, name text);
"""
FIXTURE = """
INSERT INTO brands(name) VALUES ('Synthetic Vectus');
INSERT INTO series(brand_id,name) SELECT id,'Synthetic series' FROM brands;
INSERT INTO variants(series_id,name,mrp) SELECT id,'Test pipe',100 FROM series;
INSERT INTO customers(name) VALUES ('Sandbox dealer');
INSERT INTO orders(customer_id,status,local_draft_id,invoice_number,
  invoice_pdf_url,chit_pdf_url,tally_sync_status,tally_master_id,
  tally_voucher_number,paid_amount,payment_status)
  SELECT id,'INVOICED','sold','SAFE-1','sold.pdf','chit.pdf','POSTED',
         '7','SAFE-1',18,'PARTIAL' FROM customers;
INSERT INTO orders(customer_id,status,local_draft_id)
  SELECT id,'SUBMITTED','pending' FROM customers;
INSERT INTO orders(customer_id,status,local_draft_id)
  SELECT id,'SUBMITTED','empty' FROM customers;
INSERT INTO order_line_items(order_id,variant_id,qty,mrp_snapshot)
  SELECT o.id,v.id,1,v.mrp FROM orders o CROSS JOIN variants v
  WHERE o.local_draft_id <> 'empty';
INSERT INTO storage.objects VALUES (uuid_generate_v4(),'invoices','sold.pdf'),
  (uuid_generate_v4(),'chits','chit.pdf');
"""
SNAPSHOT = """
SELECT row_to_json(o) FROM orders o ORDER BY id;
SELECT row_to_json(l) FROM order_line_items l ORDER BY id;
SELECT row_to_json(v) FROM variants v ORDER BY id;
SELECT row_to_json(a) FROM storage.objects a ORDER BY id;
SELECT row_to_json(c) FROM customers c ORDER BY id;
"""


def rehearse(bin_dir, tmp, verify_invoice=False):
    data = tmp / 'cluster'
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
    env.update(PGUSER='phase0', PGPASSWORD=secrets.token_hex(24),
               PGHOST='127.0.0.1', PGCLIENTENCODING='UTF8', PGCONNECT_TIMEOUT='4')
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        env['PGPORT'] = str(sock.getsockname()[1])

    def run(tool, *args, stdin=''):
        # A detached Windows postmaster can inherit a pipe and hold it open.
        with tempfile.TemporaryFile(dir=tmp) as output:
            result = subprocess.run([str(bin_dir / tool), *args], env=env,
                                    input=stdin, stdout=output, stderr=output,
                                    timeout=90, encoding='utf-8', errors='replace')
            output.seek(0)
            message = output.read().decode('utf-8', errors='replace').strip()
        if result.returncode:
            raise RuntimeError(f'{tool} failed: {message}')
        return message

    def sql(statement, db='postgres'):
        return run('psql', '-X', '-w', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', db,
                   stdin=statement)

    password = tmp / 'initial-password'
    password.write_text(env['PGPASSWORD'], encoding='ascii')
    print('Initializing temporary PostgreSQL cluster', flush=True)
    run('initdb', '-D', data, '-U', 'phase0', '--no-locale', '-E', 'UTF8',
        '-A', 'scram-sha-256', '--pwfile', password)
    options = "-h 127.0.0.1 -p " + env['PGPORT']
    if os.name != 'nt':
        options += " -c unix_socket_directories=''"
    run('pg_ctl', '-D', data, '-l', tmp / 'postgres.log', '-o', options, '-w', 'start')
    try:
        if Path(sql('SHOW data_directory;')).resolve() != data.resolve():
            raise RuntimeError('Unexpected cluster')
        sql(STUBS)
        for file in sorted((ROOT / 'supabase/migrations').glob('*.sql')):
            if file.name == '037_invoice_issuance.sql':
                # Restore a real legacy shape before new originals require a durable job.
                sql(FIXTURE)
            print('Applying', file.name)
            sql(file.read_text(encoding='utf-8-sig'))
        objects = tmp / 'private'
        objects.mkdir()
        (objects / 'chit.pdf').write_bytes(b'Synthetic chit attachment')
        if verify_invoice:
            shutil.copyfile(ROOT / 'jay_polymers_app/build/phase0/sold.pdf', objects / 'sold.pdf')
        else:
            (objects / 'sold.pdf').write_bytes(b'Synthetic invoice attachment')
        assets = (ROOT / 'scripts/sql/phase9_asset_review.sql').read_text(encoding='utf-8')
        if sql(assets):
            raise AssertionError('Issued documents appeared in the asset review')
        before = sql(SNAPSHOT)
        empty = sql("SELECT id FROM orders WHERE local_draft_id='empty';")
        report = (ROOT / 'scripts/sql/order_discrepancies.sql').read_text(encoding='utf-8')
        inventory = (ROOT / 'scripts/sql/phase0_inventory.sql').read_text(encoding='utf-8')
        sql(inventory)
        result = sql('BEGIN READ ONLY;\n' + report + '\nROLLBACK;')
        if result != empty + '|SUBMITTED|0|EMPTY_ORDER' or sql(SNAPSHOT) != before:
            raise AssertionError('Maintenance changed records or returned unexpected cases')
        print('Read-only review preserved three orders, two lines and two objects.')

        # Migration 014 rejects a repeated draft on the current schema.
        # Historical data can still have duplicates. Exercise the same report
        # on a session-local copy without weakening the migrated orders table.
        sql("""
          DO $$
          BEGIN
            UPDATE public.orders SET local_draft_id='sold' WHERE local_draft_id='pending';
            RAISE EXCEPTION 'Duplicate draft was accepted';
          EXCEPTION WHEN unique_violation THEN
            NULL;
          END $$;
        """)
        print('Current schema rejected a duplicate local draft.')
        sold = sql("SELECT id FROM orders WHERE local_draft_id='sold';")
        pending = sql("SELECT id FROM orders WHERE local_draft_id='pending';")
        conflict = sql("""
          BEGIN;
          CREATE TEMP TABLE orders ON COMMIT DROP AS TABLE public.orders;
          UPDATE pg_temp.orders SET local_draft_id='sold', invoice_number=' safe-1 ',
            tally_voucher_number='safe-1', tally_sync_status='POSTED'
          WHERE local_draft_id='pending';
        """ + report + '\nROLLBACK;')
        expected = {empty + '|SUBMITTED|0|EMPTY_ORDER',
                    pending + '|SUBMITTED|1|CHECK_POST',
                    pending + '|SUBMITTED|1|CHECK_INVOICE'}
        for reason in ('REPEATED_DRAFT', 'REPEATED_INVOICE', 'REPEATED_VOUCHER'):
            expected.add(sold + '|INVOICED|1|' + reason)
            expected.add(pending + '|SUBMITTED|1|' + reason)
        if sorted(conflict.splitlines()) != sorted(expected) or sql(SNAPSHOT) != before:
            raise AssertionError('Unexpected discrepancy set or incomplete fixture rollback')
        print('All six review reasons matched the intended order IDs.')
        run('pg_dump', '-w', '-Fc', '-f', tmp / 'copy.dump', 'postgres')
        shutil.copytree(objects, tmp / 'backup')
        sql('CREATE DATABASE restored;')
        run('pg_restore', '-w', '-e', '-d', 'restored', tmp / 'copy.dump')
        shutil.copytree(tmp / 'backup', tmp / 'recovered')
        if sql(assets, 'restored'):
            raise AssertionError('Asset review changed after restore')
        if sql(SNAPSHOT, 'restored') != before:
            raise AssertionError('Restored data differs')
        for name in sql('SELECT name FROM storage.objects;', 'restored').splitlines():
            if (objects / name).read_bytes() != (tmp / 'recovered' / name).read_bytes():
                raise AssertionError('Restored attachment differs')
        print('PostgreSQL restore matched all fixture rows and attachment bytes.')
        if verify_invoice:
            from pypdf import PdfReader

            identifier = sql("SELECT invoice_number FROM orders WHERE local_draft_id='sold';",
                             'restored')
            reader = PdfReader(tmp / 'recovered' / 'sold.pdf')
            text = ' '.join(' '.join(p.extract_text() for p in reader.pages).split())
            for value in (identifier, 'Sandbox dealer', 'GRAND TOTAL', '118.00'):
                if not value or value not in text:
                    raise AssertionError(f'Restored PDF is missing {value!r}')
            print(f'Restored invoice {identifier} is readable and matches the dealer and total.')
    finally:
        run('pg_ctl', '-D', data, '-m', 'fast', '-w', 'stop')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pg-bin', type=Path, required=True)
    parser.add_argument('--verify-invoice', action='store_true',
                        help='Check the PDF generated by isolated_test.dart using pypdf')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='jp-rehearsal-') as directory:
        rehearse(args.pg_bin.resolve(), Path(directory), args.verify_invoice)
