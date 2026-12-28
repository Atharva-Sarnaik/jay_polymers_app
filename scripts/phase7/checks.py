"""Run against the issued originals in the disposable Phase 6 PostgreSQL harness."""
from concurrent.futures import ThreadPoolExecutor
import json


def verify(sql, rpc, assert_fails, seed, order, standalone, admin_id, cust_id, var_id, evidence):
    sql("update tally_config set issuer_mode='TALLY',is_enabled=true")
    year = sql(f"select period from invoice_jobs where order_id='{order}'")

    def balance(key=order):
        return sql(f"""select payment_status||'/'||round(paid_amount*100)::int||'/'||outstanding_paise
                       from orders where id='{key}'""")

    def exposure():
        return int(sql(f"select compute_dealer_exposure_paise_internal('{cust_id}')"))

    def manual(key, source, amount, kind='RECEIPT', original=''):
        return rpc(f"record_manual_allocation('{key}','{kind}','{source}',{amount},'bank proof','{original}')")

    def stage(revision, rows, complete=True, period=year, company='Sandbox Co'):
        return rpc(f"""stage_receipts('{company}',{period},'{revision}','day close',{complete},'{json.dumps(rows)}')""")

    def review(key):
        return rpc(f"review_receipts('{key}','checked against original vouchers')")

    def action(key, name, reason='reviewed'):
        return rpc(f"fulfil_order('{key}',1,'{name}','{reason}')")

    row = dict(order_id=order, voucher_type='Sales', voucher_guid=evidence['guid'], party='Dealer 1',
               ledger_guid='guid-c1', bill=evidence['bill'], transaction_id='txn-1',
               allocation_id='a1', kind='RECEIPT', paise=100)
    assert exposure() == 23600
    assert_fails(stage('wrong', [row], company='Other'), 'company', 'wrong company')
    for key, data, complete in [('empty', [], True), ('partial', [row], False), ('dup', [row, row], True)]:
        assert_fails(review(sql(stage(key, data, complete))), 'incomplete', key)
    for field in ['party','ledger_guid','voucher_guid','bill','voucher_type','transaction_id','paise']:
        bad = dict(row, allocation_id='a2', transaction_id='txn-2')
        bad[field] = None
        assert_fails(review(sql(stage(field, [row, bad]))), 'malformed', field)
        assert balance() == 'UNPAID/0/11800'
    assert_fails(review(sql(stage('period', [row], period=1999))), 'unmatched', 'year')
    assert_fails(review(sql(stage('other-party', [dict(row, party='Other')]))), 'unmatched','party')
    assert_fails(manual(order,'a1',100).replace(admin_id,cust_id),'accounting role','permission')
    assert_fails(rpc(f"update_order_payment_status_manual('{order}','PAID')"),'permission denied','status')
    assert_fails(f"update orders set paid_amount=2 where id='{order}'",'frozen','bypass')
    provisional = sql(manual(order,'a1',100))
    assert balance()=='UNPAID/0/11800' and exposure()==23600
    run = sql(stage('one',[row]))
    assert sql(review(run))=='1'
    assert sql(review(run))=='0'
    assert sql(f"select matches from settlement_events where source_id='a1' and kind='RECEIPT'")==provisional
    sql(review(sql(stage('replayed',[row]))))
    assert balance()=='PARTIAL/100/11700' and exposure()==23500
    assert_fails(review(sql(stage('alias',[dict(row,allocation_id='alias')]))),'receipt_transaction_per_invoice','duplicate transaction')
    assert_fails(review(sql(stage('amend',[dict(row,paise=200)]))),'conflicting','edited receipt')
    def post(source,amount,kind='RECEIPT',**extra):
        entry=dict(row,allocation_id=source,transaction_id='txn-'+source,paise=amount,kind=kind,**extra)
        return review(sql(stage(source,[entry])))
    # Concurrent reviewers must observe one durable application.
    concurrent=post('a2',11699)
    with ThreadPoolExecutor(max_workers=2) as pool:
        assert sorted(pool.map(sql,[concurrent,concurrent]))==['0','1']
    assert balance()=='PARTIAL/11799/1'
    comparison=json.loads(sql(rpc("payment_comparison('Sandbox Co')")))
    assert len(comparison)==1 and comparison[0]['balance']==1
    sql(post('a3',1))
    assert balance()=='PAID/11800/0'
    assert json.loads(sql(rpc("payment_comparison('Sandbox Co')")))[0]['balance']==0
    assert_fails(post('bad',-101,'REVERSAL',reverses='a1'),'excessive','over-reversal')
    for index,amount in enumerate([100,11699,1],1):
        sql(post('r'+str(index),-amount,'REVERSAL',reverses='a'+str(index)))
    assert balance()=='UNPAID/0/11800' and exposure()==23600
    sql(post('corrected',200))
    assert_fails(action(order,'CANCELLED'),'cannot cancel','posted')
    assert sql(action(order,'DISPATCHED'))==sql(action(order,'DISPATCHED'))
    assert_fails(action(order,'STOCK_MATCHED','guid-1'),'fresh','missing stock')
    sql(post('credit',11600,'CREDIT'))
    assert balance()=='CREDITED/200/0' and exposure()==11800
    dashboard=json.loads(sql(rpc('get_dashboard_summary()')))
    assert dashboard['unpaid_invoices']==1 and dashboard['total_revenue']==120, dashboard
    assert sql(f"select invoice_number from orders where id='{order}'")=='V-123'

    assert sql(manual(standalone,'m1',11800))==sql(manual(standalone,'m1',11800))
    assert balance(standalone)=='PAID/11800/0' and exposure()==0
    sql(manual(standalone,'m2',-11800,'REVERSAL','m1'))
    assert balance(standalone)=='UNPAID/0/11800' and exposure()==11800
    assert_fails(manual(standalone,'m3',11801),'exceeds','overpayment')

    def observe(age):
        sql(f"""insert into tally_stock_observations(company_name,variant_id,master_guid,source_qty,source_unit,
          target_unit,converted_qty,status,source_observed_at)
          values('Sandbox Co','{var_id}','guid-v1',2,'Nos','Nos',2,'VALID',now()-interval '{age}')""")

    def notice(key):
        return sql(f"select coalesce(stock_notice,'OK') from order_line_items where order_id='{key}'")

    keys=[f'99999999-9999-9999-9999-99999999999{i}' for i in range(6)]
    observe('2 days')
    seed(keys[0])
    assert notice(keys[0])=='UNKNOWN'
    sql(action(keys[0],'REJECTED'))
    observe('0 seconds')
    seed(keys[1])
    assert notice(keys[1])=='UNRECONCILED'
    sql(action(keys[1],'CANCELLED'))
    sql(action(order,'STOCK_MATCHED','guid-1'))
    observe('0 seconds')
    # Two observed units minus one outstanding standalone order leaves one.
    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(seed,keys[2:4]))
    assert sorted(map(notice,keys[2:4]))==['OK','SHORT']
    for key in keys[2:4]:
        sql(action(key,'CANCELLED'))
        assert_fails(f"update orders set status='SUBMITTED' where id='{key}'",'closed','reopening')
    assert exposure()==11800
    seed(keys[4])
    assert notice(keys[4])=='OK'
    print('Phase 7 receipt, reversal, exposure, correction and stock checks passed')
