"""Catalog checks on the shared disposable PostgreSQL fixture."""
from concurrent.futures import ThreadPoolExecutor
import json


def verify(sql, rpc, assert_fails, admin_id, cust_id, var_id, order):
    def literal(value):
        return "'" + json.dumps(value, ensure_ascii=False).replace("'", "''") + "'::jsonb"

    def preview(request):
        return json.loads(sql(rpc(f"preview_catalog({literal(request)})")))

    def publish(plan, request):
        return rpc(f"publish_catalog('{plan['token']}',{literal(request)})")

    def run(request):
        return sql(publish(preview(request), request))

    def row(sku, brand="Vendor A", number=2, mrp=100, **overrides):
        return dict(dict(row=number, sku=sku, brand=brand, series="Reducers", name="Threaded tee",
                         unit="Nos", mrp=mrp, size="90x75mm", std_pkg_qty="4", box_pkg_qty="20",
                         errors=[], raw={"brand": brand}), **overrides)

    def batch(*rows):
        return dict(kind="import", file="reviewed.csv", format="catalog-v1", rows=rows)

    bad = batch(row("FIRST"), row("LAST", number=3, mrp=0))
    assert_fails(rpc(f"preview_catalog({literal(bad)})"), "invalid catalog row 3", "bad final row")
    assert sql("select count(*) from variants where sku='FIRST'") == "0"
    assert_fails(rpc(f"preview_catalog({literal(batch(row('DUP'), row('dup', number=3)))})"),
                 "duplicate sku", "ambiguous key")
    first = batch(row("A-TEE"), row("B-TEE", brand="Vendor B", number=3, mrp=207.50))
    assert_fails(rpc(f"preview_catalog({literal(first)})").replace(admin_id, cust_id), "accounting role", "nonstaff")
    plan = preview(first)
    # Abort after publication while the transaction is still open.
    interrupted = publish(plan, first).replace("commit;", "select 1/0; commit;")
    assert_fails(interrupted, "division by zero", "interrupted publication")
    assert sql("select count(*) from variants where sku in ('A-TEE','B-TEE')") == "0"
    assert sql(f"select count(*) from catalog_audit where preview_id='{plan['token']}'") == "0"
    competing = preview(first)
    assert sql("select count(*) from variants where sku in ('A-TEE','B-TEE')") == "0"
    assert [x["action"] for x in plan["changes"]] == ["ADD", "ADD"]
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(sql, [publish(plan, first), publish(plan, first)]))
    assert results == ["2", "2"]
    assert_fails(publish(competing, first), "stale", "overlapping import")
    overlap = batch(row("RACE-1", series="Race group"))
    candidates = [preview(overlap), preview(overlap)]
    def try_publish(candidate):
        try:
            return sql(publish(candidate, overlap))
        except RuntimeError as error:
            if "Stale catalog preview" not in str(error):
                raise
            return "stale"
    with ThreadPoolExecutor(max_workers=2) as pool:
        assert sorted(pool.map(try_publish, candidates)) == ["1", "stale"]
    assert sql("select count(*) from variants where sku='RACE-1'") == "1"
    sku = sql("select id from variants where sku='A-TEE'")
    assert sql("select count(distinct s.brand_id) from variants v join series s on s.id=v.series_id where v.sku in ('A-TEE','B-TEE')") == "2"
    assert run(first) == "0"
    assert sql("select id from variants where sku='A-TEE'") == sku
    assert sql(f"select value from variant_spec_attributes where variant_id='{sku}'") == "90x75mm"

    sql(f"update variants set sku='VERIFIED-PIPE' where id='{var_id}'")
    assert_fails(rpc(f"preview_catalog({literal(batch(row('A-TEE', brand='Other brand')))})"),
                 "different series", "misassigned sku")
    renamed = batch(row("VERIFIED-PIPE", brand="TestBrand", series="TestSeries", name="Renamed pipe", mrp=280.25))
    plan = preview(renamed)
    assert plan["changes"][0]["action"] == "UPDATE" and plan["changes"][0]["old_mrp"] == 100
    assert sql(publish(plan, renamed)) == "1"
    assert sql(f"select name||'/'||tally_guid from variants where id='{var_id}'") == "Renamed pipe/guid-v1"
    assert sql(f"select mrp_snapshot::int from order_line_items where order_id='{order}'") == "100"

    series = sql(f"select series_id from variants where id='{sku}'")
    version = sql(f"select catalog_version from variants where id='{sku}'")
    product = dict(series_id=series, name="Edited tee", sku="A-TEE", mrp=150, std_pkg_qty=4, box_pkg_qty=20)
    def save(data, specs, key=sku, rev=version):
        identity = f"'{key}'" if key else "null"
        return rpc(f"save_catalog_variant({identity},{rev},{literal(data)},{literal(specs)})")
    assert_fails(save(product,[{"key":"Size","value":"90"},{"key":"Wall","value":""}]), "specification", "atomic spec edit")
    assert sql(f"select mrp::int from variants where id='{sku}'") == "100"
    assert sql(save(product,[{"key":"Size","value":"90 mm"}])) == sku
    assert_fails(save(product,[]), "stale", "edit race")
    assert_fails(save(dict(product,mrp=0,sku="FREE-1"),[],key=None), "invalid", "zero without approval")
    free = sql(save(dict(product,mrp=0,sku="FREE-1",free_reason="Approved sample"),[],key=None))
    assert sql(f"select free_approved_by from variants where id='{free}'") == admin_id
    assert_fails("insert into variants(series_id,name,mrp) values ('"+series+"','accidental zero',0)", "active_price", "direct zero")
    assert_fails(f"update variants set sku='NEW-KEY' where id='{sku}'", "verified sku", "identity rename")

    sql(f"""
       insert into variants(series_id,sku,name,mrp)
       select '{series}','PAGED-'||n,'Pipetest '||lpad(n::text,4,'0'),100
       from generate_series(1,1429) n;
       insert into variants(series_id,sku,name,mrp,is_active) values ('{series}','INACTIVE-1','Pipetest inactive',100,false)
    """)
    scope = {"series_id": series}
    assert sql(rpc(f"catalog_count({literal(scope)})")) == "1431"
    discount = dict(kind="discount", scope=scope, rate=8.25)
    plan = preview(discount)
    assert plan["count"] == 1431
    assert_fails(publish(plan, dict(discount, scope={"variant_id":sku})), "changed selection", "filters changed")
    sql(f"update variants set name='Pipetest renamed' where sku='PAGED-1429'")
    assert_fails(publish(plan, discount), "stale", "catalog changed")
    assert run(discount) == "1431"
    assert sql(f"select count(distinct d.variant_id) from discount_rate_history d join variants v on v.id=d.variant_id where v.series_id='{series}' and d.set_by='{admin_id}' and d.rate_pct=8.25") == "1431"
    assert sql("select count(*) from discount_rate_history d join variants v on v.id=d.variant_id where v.sku='INACTIVE-1'") == "0"
    assert run(dict(kind="discount", scope={"variant_id":sku}, rate=15)) == "1"
    # Reproduce the customer series screen under the authenticated role.
    # Roll back each case so catalog revisions and other fixtures stay intact.
    def url(value):
        return "NULL" if value is None else f"'{value}'"

    for image, hero, expected in [
        ("variant.jpg", "series.jpg", "variant.jpg"),
        ("   ", "series.jpg", "series.jpg"),
        (None, "series.jpg", "series.jpg"),
        (None, None, None),
    ]:
        result = sql(f"""
            begin;
            insert into auth.users(id,email,raw_user_meta_data)
              values ('{cust_id}','buyer@test.local','{{"full_name":"Buyer","skip_auto_customer":true}}')
              on conflict do nothing;
            insert into dealer_memberships(user_id,customer_id,lifecycle_state,is_primary)
              values ('{cust_id}','{cust_id}','ACTIVE',true) on conflict do nothing;
            update app_settings set customer_show_discounts=false;
            update series set hero_image_url={url(hero)} where id='{series}';
            update variants set image_url={url(image)} where id='{sku}';
            set local request.jwt.claim.sub='{cust_id}';
            set local request.jwt.claim.role='authenticated';
            set local role authenticated;
            select json_build_array(get_my_role(),image_url,current_discount_rate)
              from variants_with_current_discount where id='{sku}' and is_active;
            rollback;
        """)
        assert json.loads(result) == ["customer", expected, 0], result
    assert run(dict(kind="tax", scope=scope, gst=12, hsn="1234")) == "1431"
    for page in [0,1]:
        result = json.loads(sql(rpc(f"search_catalog('Pipetest',{page})")))
        assert len(result) == 51
        if page == 0:
            page1 = {r['id'] for r in result[:50]}
        else:
            assert not page1.intersection(r['id'] for r in result[:50])
    assert json.loads(sql(rpc("search_catalog('90 mm',0)")))[0]["sku"] == "A-TEE"
    matches = json.loads(sql(rpc("search_catalog('Threaded tee',0)")))
    assert [(match["sku"], match["series"]["brands"]["name"]) for match in matches] == [
        ("RACE-1", "Vendor A"), ("B-TEE", "Vendor B"),
    ]

    assert_fails(f"delete from variants where id='{var_id}'","archive","physical delete")
    assert sql(rpc(f"archive_catalog('variants',array['{var_id}','{sku}']::uuid[])")) == "2"
    assert sql(f"select count(*) from order_line_items where order_id='{order}' and variant_id='{var_id}'") == "1"
    assert sql(f"select count(*) from orders where id='{order}' and invoice_pdf_url is not null") == "1"
    assert sql(f"select tally_guid from variants where id='{var_id}'") == "guid-v1"
    assert sql(rpc(f"catalog_count({literal({'variant_id':sku})})")) == "0"
    bid = sql("select id from brands where name='Vendor A'")
    assert sql(rpc(f"archive_catalog('brands',array['{bid}']::uuid[])")) == "1"
    assert sql(f"select count(*) from variants where series_id='{series}' and is_active") == "0"
    assert sql(f"select count(*) from catalog_audit where actor='{admin_id}' and entity='discount_rate_history'") == "1432"
    # The complete import passes through one JSON preview and transaction across the API page limit.
    large = batch(*(row(f"IMPORT-{i:04}", brand="Large catalog", number=i+1, name=f"Item {i}") for i in range(1, 1101)))
    assert run(large) == "1100"
    assert run(large) == "0"
    assert sql("select count(*) from variants where sku like 'IMPORT-%'") == "1100"
    print("Phase 8 catalog validation, publication, pricing, search and retirement passed")
