"""Disposable PostgreSQL tests for Phase 6 originals and Phase 7 settlements."""
import argparse
import json
import runpy
from concurrent.futures import ThreadPoolExecutor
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

    with tempfile.TemporaryDirectory(prefix='jay_p6_pg_') as tmp_dir:
        tmp = Path(tmp_dir)
        data = tmp / 'cluster'
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith('PG')}
        env.update(
            PGUSER='p6test',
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

        def sql(statement, db='test_p6'):
            return run('psql', '-d', db, '-Atq', '-v', 'ON_ERROR_STOP=1', stdin=statement)

        def assert_fails(statement, expected_substr, label):
            with tempfile.TemporaryFile(dir=tmp) as output:
                res = subprocess.run(
                    [str(pg_bins['psql']), '-d', 'test_p6', '-Atq', '-v', 'ON_ERROR_STOP=1'],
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
            sql('CREATE DATABASE test_p6;', db='postgres')
            sql(STUBS)
            for mig in sorted((ROOT / 'supabase' / 'migrations').glob('*.sql')):
                run('psql', '-d', 'test_p6', '-q', '-v', 'ON_ERROR_STOP=1', '-f', str(mig))

            sql((ROOT / 'scripts/sql/phase9_checks.sql').read_text(encoding='utf-8'))
            print('Phase 9 access, event and scale checks passed')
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

            order = '66666666-6666-6666-6666-666666666666'
            def seed(order):
                sql(f"""
                  begin;
                  set local app.trusted_order_write='1';
                  insert into orders(id,customer_id,employee_id,status,current_price_revision,payable_paise,taxable_paise,total_tax_paise,cgst_paise,sgst_paise,round_off_paise,tax_regime)
                    values ('{order}','{cust_id}','{admin_id}','SUBMITTED',1,11800,10000,1800,900,900,0,'LOCAL');
                  insert into order_line_items(order_id,variant_id,qty,mrp_snapshot,line_taxable_paise,gst_rate_pct_snapshot)
                    values ('{order}','{var_id}',1,100,10000,18);
                  insert into order_price_revisions(order_id,revision_no,revision_type,pricing_as_of,business_date,tax_regime,
                     round_off_enabled,subtotal_paise,taxable_paise,total_tax_paise,cgst_paise,sgst_paise,payable_paise,snapshot_json)
                    values ('{order}',1,'ACCEPTED',now(),current_date,'LOCAL',true,10000,10000,1800,900,900,11800,'{{}}');
                  commit;
                """)
            sql("update app_settings set require_chit_before_invoice=false,seller_gstin='27ABCDE1234F1Z5',seller_address='Mumbai';")

            buyer='eeeeeeee-bbbb-4444-8888-000000000001'
            cart=json.dumps([dict(variant_id=var_id,qty=1)])
            setup = f'''
            begin;
            insert into auth.users(id,email,raw_user_meta_data) values('{buyer}','buyer@test.local','{{"full_name":"Test Buyer","skip_auto_customer":true}}');
            update app_settings set round_off_enabled=false,customer_show_discounts=false,enforce_pkg_multiples=false,seller_state_code='27',customer_self_order_enabled=true;
            update variants set gst_rate_pct=12 where id='{var_id}'; update customers set is_unlimited_credit=true,state_code='27' where id='{cust_id}';
            insert into dealer_memberships(user_id,customer_id,lifecycle_state,is_primary) values('{buyer}','{cust_id}','ACTIVE',false);
            insert into discount_rate_history(variant_id,rate_pct,effective_from,created_at) values('{var_id}',10,now()-interval '1 day',now());
            set local request.jwt.claim.sub='{buyer}'; set local request.jwt.claim.role='authenticated';set local role authenticated;

            select current_discount_rate,gst_rate_pct,preview_order_quote('{cust_id}','{cart}') ? 'lines',preview_order_quote('{cust_id}','{cart}')->>'taxable_paise' from variants_with_current_discount where id='{var_id}';
            select approve_checkout('{cust_id}','audit-draft','{cart}',preview_order_quote('{cust_id}','{cart}')->>'quote_version');
            '''
            submit=f"select submit_order_atomic('{cust_id}','{cart}','audit-draft')->>'payable_paise'; rollback;"
            observed=sql(setup+submit).split()
            assert sql(setup+"select count(*) from discount_schedule; rollback;").split()[-1]=='0'
            assert observed==['0.00|12.00|f|9000','10080'],observed
            assert_fails(setup+f"reset role; update variants set mrp=101 where id='{var_id}'; set local role authenticated;"+submit,'QUOTE_CHANGED','quote binding')
            # A changed item identity with the same payable also requires reapproval.
            assert_fails(setup+f"reset role; update variants set name='Replacement' where id='{var_id}'; set local role authenticated;"+submit,'QUOTE_CHANGED','same total changed line')
            schedule=sql(setup+f'''
              reset role;
              insert into discount_rate_history(variant_id,rate_pct,effective_from,created_at)
                values('{var_id}',20,now()+interval '1 day',now());
              {as_admin}
              select rate_state from discount_schedule where variant_id='{var_id}' order by effective_from;
              rollback;
            ''')
            assert schedule.split()[-2:]==['Current','Scheduled'],schedule
            seed(order)
            version = sql('select config_version from tally_config')
            def rpc(expr):
                return f"begin; {as_admin} select {expr}; commit;"
            issue = f"issue_invoice('{order}',1,'TALLY',{version})"
            accountant='88888888-8888-8888-8888-888888888888'
            sql(f"""
              insert into auth.users(id,email,raw_user_meta_data)
                values ('{accountant}','accountant@test.local','{{"full_name":"Accountant"}}');
              insert into profiles(id,full_name,role,is_active,lifecycle_state)
                values ('{accountant}','Accountant','accountant',true,'ACTIVE')
                on conflict (id) do update set role='accountant',is_active=true,lifecycle_state='ACTIVE';
              update app_settings set default_gst_rate_pct=12,require_chit_before_invoice=true;
            """)
            sql(f"update variants set tally_stock_item_name=null,tally_guid=null where id='{var_id}'")
            # Local PostgreSQL lacks Supabase's safeupdate hook. Also check the
            # deployed function body so unqualified updates cannot regress.
            bump=sql("select lower(prosrc) from pg_proc where oid='public.catalog_bump()'::regprocedure")
            assert 'where singleton is true' in ' '.join(bump.split()), bump
            revision="select revision from catalog_revision where singleton"
            before=int(sql(revision))
            link=f"map_variant_tally_stock_item('{var_id}','Pipe 1',{version},'Sandbox Co','guid-v1')"
            assert json.loads(sql(f"begin; {as_admin} select {link}; rollback;"))['updated_count']==1
            assert json.loads(sql(rpc(link).replace(admin_id,accountant)))['updated_count']==1
            assert int(sql(revision))==before+1
            assert_fails("begin; delete from catalog_revision where singleton; update variants set mrp=mrp where id='"+var_id+"'; rollback;",'revision row is missing','missing catalog counter')
            sql(f"update variants set tally_stock_item_name=null,tally_guid=null where id='{var_id}'")
            row=dict(id=var_id,version=int(sql(f"select catalog_version from variants where id='{var_id}'")),
                     item='Pipe 1',guid='guid-v1',unit='Nos')
            def batch(rows,company='Sandbox Co'):
                return rpc(f"match_tally_stock_batch('{json.dumps(rows)}',{version},'{company}')").replace(admin_id,accountant)
            assert_fails(batch([row],'Other'),'configuration','wrong company')
            assert_fails(batch([row]).replace(accountant,cust_id),'accounting role','non-accountant')
            for bad in [[row,row],[dict(row,unit='Box')],[dict(row,version=0)],[dict(row,item='Pipe 2')]]:
                assert sql(batch(bad))=='0'
            assert sql(batch([row]).replace(accountant,admin_id).replace('commit;', 'rollback;'))=='1'
            assert sql(batch([row]))=='1'
            assert sql(batch([row]))=='0'
            # Check the real batch size, then roll back the temporary catalog.
            bulk=sql(f"""
              begin;
              insert into variants(series_id,name,mrp)
                select '{series_id}', 'Batch item '||n, 10 from generate_series(1,2314) n;
              grant select on variants to authenticated;
              {as_admin.replace(admin_id,accountant)}
              with page as (
                select id,catalog_version as version,name as item,id::text as guid,tally_unit as unit
                from variants where name like 'Batch item %' order by id limit 100
              ) select match_tally_stock_batch(jsonb_agg(page),{version},'Sandbox Co') from page;
              select count(*) from variants where name like 'Batch item %' and tally_stock_item_name=name;
              rollback;
            """)
            assert bulk.splitlines()==['100','100'],bulk
            assert sql('select invoice_default_gst()::int')=='12'
            assert_fails(rpc(issue),'not ready','mandatory chit')
            sql("update app_settings set require_chit_before_invoice=false")
            assert_fails(rpc(issue).replace(admin_id,cust_id),'forbidden','non-staff')
            parity = runpy.run_path(str(ROOT / 'scripts/phase6/billing_roles.py'))
            parity['verify'](sql, assert_fails, as_admin, admin_id, accountant,
                             cust_id, var_id, order, issue)
            assert_fails(rpc(issue.replace(",1,",",2,")), 'Stale order','stale before claim')
            assert_fails(rpc(issue.replace("'TALLY'","'STANDALONE'")),'stale','wrong issuer')
            def race(expr):
                with ThreadPoolExecutor(max_workers=4) as pool:
                    return list(pool.map(lambda uid: json.loads(sql(rpc(expr).replace(admin_id,uid))),
                                         [admin_id,accountant]*2))
            sql(f"update customers set tally_guid=null where id='{cust_id}'")
            assert_fails(rpc(issue),'ledger GUID','missing buyer mapping')
            assert sql('select count(*) from invoice_jobs')=='0'
            sql(f"update customers set tally_guid='guid-c1' where id='{cust_id}'")
            profile=json.dumps(dict(bank='Test Bank',account='00123',holder='Test',upi='test@example'))
            sql(rpc(f"invoice_print_profile('27ABCDE1234F1Z5','{profile}','{{}}')"))
            assert_fails(rpc(f"invoice_print_profile('27ABCDE1234F1Z5','{profile}','{{}}')"),'Refresh','stale payment profile')
            print_issue=f"reserve_invoice_day('{order}',1,'TALLY',{version},jsonb_build_object('delivery','D9','opening','999','credit','888'))"
            claims = race(print_issue)
            for reserved in claims:
                assert reserved['snapshot']['requires_day'] is True
                assert not {'opening','credit'}.intersection(reserved['snapshot']['print'])
                assert reserved['snapshot']['print']['delivery']=='D9'
                assert reserved['snapshot']['print']['account']=='00123'
            assert json.loads(sql(rpc(print_issue.replace('D9','D10'))))['snapshot']['print']['delivery']=='D9'
            assert len({j['id'] for j in claims})==1
            job, = [j for j in claims if j['token']]
            sql("update invoice_jobs set expires_at=now()-interval '1 second'")
            previous = job['token']
            original_id = job['id']
            sql("update tally_config set company_name='Changed Co'")
            changed = sql('select config_version from tally_config')
            assert_fails(rpc(f"issue_invoice('{order}',1,'TALLY',{changed})"),'Issuer changed','wrong route')
            sql("update tally_config set company_name='Sandbox Co'")
            sql("update tally_config set company_name=company_name")
            version = sql('select config_version from tally_config')
            issue = f"issue_invoice('{order}',1,'TALLY',{version})"
            job = json.loads(sql(rpc(issue)))
            assert job['id']==original_id and str(job['config_version'])==version
            assert sql('select issuance_config_version from orders')==version
            assert_fails(rpc(f"invoice_event('{order}','SEND','{previous}')"),'lease','expired')
            assert job['token'] and json.loads(sql(rpc(issue)))['token'] is None
            token = job['token']
            send = f"invoice_event('{order}','SEND','{token}')"
            assert_fails(rpc(issue.replace(",1,",",2,")), 'Stale order', 'stale')
            assert_fails(rpc(f"invoice_event('{order}','SEND',gen_random_uuid())"), 'lease','bad token')
            assert sql(rpc(send)) == 'RECONCILE'
            assert_fails(rpc(send),'lease','replay')
            assert json.loads(sql(rpc(issue)))['token'] is None
            ref = 'ORD-' + order
            evidence = dict(company='Sandbox Co', type='Sales', party='Dealer 1',
                date=job['issued_on'].replace('-',''), reference=ref,bill=ref,
                amount=11800,bill_amount=11800,number='V-123',guid='guid-1',master='123',
                lines=[dict(item='Pipe 1',qty=1,unit='Nos',paise=10000,sales='Sales GST')],
                taxes={'CGST':900,'SGST':900})
            def verify(**changes):
                payload = json.dumps({**evidence,**changes})
                return sql(rpc(f"invoice_event('{order}','READBACK',null,'{payload}')"))
            sql('update tally_config set company_name=company_name')
            current=sql('select config_version from tally_config')
            assert str(json.loads(sql(rpc(f"issue_invoice('{order}',1,'TALLY',{current})")))['config_version'])==current
            assert_fails(f"begin; update tally_config set company_name='Other'; {as_admin} select invoice_event('{order}','READBACK',null,'{json.dumps(evidence)}'); rollback;",'Issuer changed','changed route after send')
            for bad in [dict(number=''),dict(number='TALLY-1'),dict(party='Other'),dict(bill='wrong'),
                        dict(reference=ref[:12]),dict(taxes={}),dict(lines=[]),dict(amount=11801)]:
                assert verify(**bad)=='REVIEW'
            assert verify()=='PDF_PENDING'
            resume=f"reserve_invoice_day('{order}',1,'TALLY',{current},'{{}}')"
            pending=json.loads(sql(rpc(resume)))
            assert pending['state']=='PDF_PENDING' and pending['token'] is None
            assert str(pending['config_version'])==current and pending['evidence']==evidence
            assert sql("select invoice_bill_reference from orders")==ref
            assert_fails(rpc(send),'lease','duplicate send')
            assert_fails(rpc(send),'lease','repost')
            publish = f"select publish_invoice('{order}',repeat('a',64),'{admin_id}')"
            assert_fails(publish,'not ready','missing object')
            path = f"invoices/{order}_{job['id']}.pdf"
            sql(f"insert into storage.objects values(gen_random_uuid(),'invoices','{path}')")
            assert_fails(publish,'Verified invoice day required','missing day')
            ledger_day=dict(date=evidence['date'],company='Sandbox Co',company_guid='test-company',ledger_guid='guid-c1',
                            voucher_guid='guid-1',invoice=11800,opening=10000,debit=23600,credit=3000,closing=30600)
            def freeze(**changes):
                data=json.dumps({**ledger_day,**changes})
                return rpc(f"freeze_invoice_day('{order}','{job['id']}',{current},'{data}')")
            for invalid in [dict(closing=0),dict(voucher_guid='wrong'),dict(date='19990101'),dict(ledger_guid='other'),dict(invoice=0)]:
                assert_fails(freeze(**invalid),'could not be verified','invalid ledger')
            frozen=json.loads(sql(freeze()))
            assert json.loads(sql(rpc(resume)))['snapshot']['ledger_day']==frozen
            assert frozen['closing']==30600 and json.loads(sql(freeze(credit=6000,closing=27600)))==frozen
            assert sql(publish)==sql(publish)==path
            assert_fails(f"update orders set status='SUBMITTED' where id='{order}'",'frozen','reopen')
            assert_fails(f"delete from order_line_items where order_id='{order}'",'frozen','delete')
            assert sql(rpc(f"invoice_event('{order}','READBACK',null,jsonb_build_object('error','timeout'))"))=='UNAVAILABLE'
            assert sql("select invoice_stage from orders")=='READY'
            assert verify(number='OTHER')=='REVIEW'
            assert sql("select invoice_number from orders")=='V-123'
            sql("alter sequence invoice_number_seq restart with 99999")
            for n in range(99999,100002):
                assert sql("select generate_invoice_number()").endswith(str(n))
            assert verify()=='READY'
            assert sql(rpc(f"jsonb_array_length(complete_order_timeline('{order}'))=(select count(*) from order_timeline('{order}'))"))=='t'
            standalone = '77777777-7777-7777-7777-777777777777'
            seed(standalone)
            sql(f"update tally_config set issuer_mode='STANDALONE',is_enabled=false,standalone_authorized_by='{admin_id}'")
            version = sql('select config_version from tally_config')
            reserve = f"reserve_invoice_day('{standalone}',1,'STANDALONE',{version},jsonb_build_object('opening','-75','credit','20'))"
            sql("update app_settings set seller_address=''")
            assert_fails(rpc(reserve),'seller','missing profile')
            sql("update app_settings set seller_address='Original',invoice_prefix='TEST'")
            jobs=race(reserve)
            assert all('requires_day' not in j['snapshot'] and j['snapshot']['print']['opening']=='-75'
                       and j['snapshot']['print']['credit']=='20' for j in jobs)
            assert all(j['state']=='PDF_PENDING' and j['token'] is None for j in jobs)
            number, = {j['number'] for j in jobs}
            assert number.startswith('TEST-') and number.endswith('100002')
            sql("update app_settings set seller_address='Changed'")
            assert json.loads(sql(rpc(reserve)))['snapshot']['settings']['seller_address']=='Original'
            assert_fails(rpc(f"invoice_event('{standalone}','SEND',gen_random_uuid())"),'issuer','standalone send')
            assert_fails(rpc(f"reserve_tally_invoice_issuance('{order}',1)"),'permission denied','legacy')
            path = f"invoices/{standalone}_{jobs[0]['id']}.pdf"
            sql(f"insert into storage.objects values(gen_random_uuid(),'invoices','{path}')")
            assert sql(publish.replace(order,standalone))==path
            assert sql(f"select tally_sync_status from orders where id='{standalone}'")=='NOT_POSTED'
            assert json.loads(sql(rpc(reserve)))['state']=='READY'
            assert_fails(rpc(f"publish_invoice('{order}',repeat('a',64),'{admin_id}')"),'permission denied','client publish')
            checks = runpy.run_path(str(ROOT / 'scripts/phase7/checks.py'))
            checks['verify'](sql, rpc, assert_fails, seed, order, standalone, admin_id, cust_id, var_id, evidence)
            catalog = runpy.run_path(str(ROOT / 'scripts/phase8/checks.py'))
            catalog['verify'](sql, rpc, assert_fails, admin_id, cust_id, var_id, order)
            print("Invoice tests passed")
        finally:
            try:
                run('pg_ctl', '-D', str(data), '-m', 'immediate', '-w', 'stop')
            except Exception:
                pass


if __name__ == '__main__':
    main()
