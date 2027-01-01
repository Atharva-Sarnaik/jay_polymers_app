"""Exercise the same billing fixture with different JWT subjects before issuance."""
import json


def verify(sql, assert_fails, as_admin, admin, accountant, customer, variant, order, issue):
    items = json.dumps([dict(variant_id=variant, qty=1)])
    args = f"'{customer}', '{items}'::jsonb"
    counter = f"submit_counter_order({args}, 'parity')"
    discount = f"apply_discounts_atomic('{order}',true,5,'[]',1)"
    # Match the hosted table grants so the disposable cluster exercises RLS.
    setup = """
        begin;
        grant usage on schema storage to authenticated;
        grant select on orders, order_line_items, storage.objects to authenticated;
        alter table storage.objects enable row level security;
        insert into storage.objects values(gen_random_uuid(),'invoices','unlinked.pdf');
        update app_settings set max_accountant_discount_pct=5;
        update customers set state_code='27';
    """
    pdf = "select count(*) from storage.objects where name='unlinked.pdf';"
    for uid in (admin, accountant):
        start = setup + as_admin.replace(admin, uid)
        assert sql(start + f"""
            select count(*) from orders where id='{order}';
            select count(*) from order_line_items where order_id='{order}';
            {pdf}
            rollback;
        """).splitlines() == ['1', '1', '1']
        assert_fails(start + f"select apply_discounts_atomic('{order}',true,6,'[]',1);",
                     'exceeds configured limit', 'discount cap')
        assert sql(start + f"""
            select {discount};
            select current_price_revision from orders where id='{order}';
            rollback;
        """).splitlines()[-1] == '2'
        result = sql(start + f"""
            select approve_checkout('{customer}','parity','{items}'::jsonb,
                preview_order_quote({args})->>'quote_version');
            select {counter};
            select {counter};
            rollback;
        """).splitlines()
        assert json.loads(result[-1])['order_id'] == json.loads(result[-2])['order_id']

    for role in ('employee', 'customer', 'disabled', 'dealer_only', 'anon'):
        if role == 'anon':
            start = 'begin; set local role anon;'
        elif role == 'customer':
            buyer = 'eeeeeeee-bbbb-4444-8888-000000000001'
            start = setup + f"""
                insert into auth.users(id,email,raw_user_meta_data)
                  values('{buyer}','buyer@test.local','{{"full_name":"Buyer","skip_auto_customer":true}}');
                insert into dealer_memberships(user_id,customer_id,lifecycle_state,is_primary)
                  values('{buyer}','{customer}','ACTIVE',false);
            """ + as_admin.replace(admin, buyer)
        elif role in ('disabled', 'dealer_only'):
            start = setup
            if role == 'dealer_only':
                start += f"""
                    insert into dealer_memberships(user_id,customer_id,lifecycle_state,is_primary)
                    values('{accountant}','{customer}','ACTIVE',false);
                """
            start += as_admin + f"""
                do $$ begin
                    perform manage_staff_account('{accountant}', 'DISABLE');
                end $$;
                set local request.jwt.claim.sub = '{accountant}';
                set local request.jwt.claims = '{{"sub":"{accountant}","app_role":"accountant"}}';
            """
            if role == 'disabled':
                assert sql(start + f"select count(*) from orders where id='{order}'; rollback;") == '0'
            else:
                assert sql(start + "select get_my_role(); rollback;") == 'customer'
        else:
            start = (setup + f"update profiles set role='employee' where id='{accountant}';"
                     + as_admin.replace(admin, accountant))
        if role != 'anon':
            assert sql(start + pdf + 'rollback;') == '0', role
        for expr, error in [(issue, 'forbidden'), (counter, 'accounting role'),
                            (discount, 'forbidden')]:
            assert_fails(start + f"select {expr};",
                         'permission denied' if role == 'anon' else error, role)
    print('Billing role parity checks passed')
