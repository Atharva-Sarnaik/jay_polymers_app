-- Disposable migration rehearsal only. Never run this seed on a linked project.
begin;
insert into auth.users(id,email,raw_user_meta_data)
  values('91000000-0000-4000-8000-000000000001','audit@example.invalid','{"full_name":"Fixture"}');
insert into profiles(id,full_name,role,is_active,lifecycle_state)
  values('91000000-0000-4000-8000-000000000001','Fixture','admin',true,'ACTIVE')
  on conflict (id) do update set role='admin',is_active=true,lifecycle_state='ACTIVE';
select set_config('request.jwt.claim.sub','91000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
do $$
declare b uuid; sid uuid; item variants; payload jsonb;
begin
  insert into brands(name) values ('Fixture '||gen_random_uuid()) returning id into b;
  insert into series(brand_id,name) values (b,'Fixture') returning id into sid;
  insert into variants(series_id,name,mrp,is_active,sku,std_pkg_qty,box_pkg_qty)
    values(sid,'Unpriced',0,false,null,1,1) returning * into item;
  payload := to_jsonb(item);
  payload := payload || '{"mrp":125.50}'::jsonb;
  perform save_catalog_variant(item.id,item.catalog_version,payload,'[]');
  if not exists(select from variants where id=item.id and is_active and mrp=125.50 and sku is null)
    then raise exception 'Admin pricing lost imported item identity'; end if;
end $$;
insert into customers(id,name,is_active,lifecycle_state)
  values('91000000-0000-4000-8000-000000000002','Fixture',true,'ACTIVE');
insert into orders(customer_id,status,payable_paise,created_at)
  select '91000000-0000-4000-8000-000000000002','SUBMITTED',12345,now() from generate_series(1,1051);
insert into tally_worker_jobs(environment,company_name,job_type,status,last_error,requested_by)
  values('local','Hidden company','TEST_CONNECTION','FAILED','Hidden error',auth.uid());
do $$
declare
  buyer uuid := '91000000-0000-4000-8000-000000000002';
  sample uuid;
  prev uuid;
  batch uuid[];
  n int:=0;
  page jsonb;
  boundary timestamptz;
begin
  if compute_dealer_exposure_paise(buyer) is distinct from 1051*12345 then
    raise exception 'exposure disagrees with control total';
  end if;
  loop
    page:=accounting_queue_page('SUBMITTED',boundary,prev,7);
    exit when jsonb_array_length(page)=0;
    if jsonb_array_length(page)>7 or (page->0) ? 'invoice_pdf_url' then raise exception 'queue projection'; end if;
    select array_agg((r->>'id')::uuid order by i) into batch
      from jsonb_array_elements(page) with ordinality x(r,i);
    boundary:=(page->-1->>'created_at')::timestamptz;
    n:=n+(select count(*) from orders where id=any(batch) and customer_id=buyer);
    if prev is not null and (page->-1->>'id')::uuid=prev then raise exception 'stuck cursor'; end if;
    prev:=batch[cardinality(batch)];
  end loop;
  if n<>1051 then raise exception 'cursor count mismatch'; end if;
  select id into sample from orders where customer_id=buyer limit 1;
  if not exists(select from order_timeline(sample) where actor_id=auth.uid() and source='order')
    then raise exception 'missing order event'; end if;
  if has_table_privilege('authenticated','order_activity','UPDATE') or
     has_table_privilege('authenticated','order_activity','DELETE') then raise exception 'mutable history'; end if;
  if not exists(select from operation_cases() where issue='FAILED')
    or exists(select from operation_cases() c where row_to_json(c)::text like '%Hidden%')
    then raise exception 'support queue missing or unsafe'; end if;
  perform set_config('request.jwt.claim.sub','',true);
  begin
    perform accounting_queue_page();
    raise exception 'unauthorized queue';
  exception when insufficient_privilege then null;
  end;
  if exists(select from operation_cases()) or exists(select from order_timeline(sample)) then
    raise exception 'unauthorized support data'; end if;
end $$;
rollback;
