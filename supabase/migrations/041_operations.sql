begin;
create index orders_history_customer_cursor on public.orders(customer_id,created_at desc,id desc);
create index orders_history_employee_cursor on public.orders(employee_id,created_at desc,id desc);
create index orders_queue_cursor on public.orders(created_at desc,id desc);
create index orders_status_cursor on public.orders(status,created_at desc,id desc);
create index invoice_event_history on public.invoice_events(job_id,at_time,id);

-- A durable correlation key survives changes to the voucher and PDF.
create table public.order_activity (
  sequence_id bigint generated always as identity primary key,
  order_id uuid not null,
  actor uuid,
  occurred_at timestamptz not null default clock_timestamp(),
  operation text not null,
  state text not null,
  payment_state text,
  invoice_stage text
);
create index order_activity_history on public.order_activity(order_id,sequence_id);
alter table public.order_activity enable row level security;
revoke all on public.order_activity from public,anon,authenticated;
grant select on public.order_activity to authenticated;
create policy read_activity on public.order_activity for select to authenticated
  using (public.is_active_user() and (public.is_admin() or public.is_accountant()));

create function public.record_order_activity() returns trigger
language plpgsql security definer set search_path='' as $$
declare r public.orders;
begin
  if tg_op='DELETE' then r:=old; else r:=new; end if;
  insert into public.order_activity(order_id,actor,operation,state,payment_state,invoice_stage)
    values(r.id,auth.uid(),tg_op,r.status::text,r.payment_status,r.invoice_stage);
  return null;
end $$;
create trigger record_order_activity after insert or update or delete on public.orders
  for each row execute function public.record_order_activity();

-- Never expose payloads, raw connector errors, party names, paths or receipt evidence.
create function public.operation_cases(p_after text default '', p_limit integer default 50)
returns table(support_id text, order_id uuid, issue text, owner_role text, next_action text)
language sql stable security definer set search_path=pg_catalog,public,pg_temp as $$
  with cases as (
    select 'invoice/'||j.id as ref, j.order_id as oid, j.state as reason,
      'Accounting' as owner_name,
      case when j.state='PDF_PENDING' then 'Resume the original PDF publication'
        else 'Reconcile the original voucher before retrying' end as action
    from public.invoice_jobs j
    where j.state in ('RECONCILE','REVIEW','PDF_PENDING')
      or (j.state='CLAIMED' and j.expires_at < now())
    union all
    select 'worker/'||w.id,null,w.status,'Integration','Inspect the worker lease and reconcile external state'
    from public.tally_worker_jobs w where w.status in ('UNCERTAIN','FAILED','BLOCKED')
      or (w.status='CLAIMED' and w.lease_expires_at < now())
    union all
    select 'document/'||o.id,o.id,'MISSING_PDF','Accounting','Recover the original document without reposting'
    from public.orders o where o.status in ('INVOICED','SENT_TO_CUSTOMER')
      and nullif(trim(o.invoice_pdf_url),'') is null
    union all
    select 'receipt/'||s.id,s.order_id,'PROVISIONAL','Accounting','Match to a verified receipt'
    from public.settlement_events s where s.kind='PROVISIONAL'
      and not exists(select from public.settlement_events m where m.matches=s.id or m.reverses=s.id)
  )
  select * from cases where public.is_active_user() and (public.is_admin() or public.is_accountant())
    and ref > coalesce(p_after,'') order by ref limit greatest(1,least(p_limit,100))
$$;

create function public.order_timeline(p_order uuid)
returns table(event_time timestamptz,source text,event_id text,actor_id uuid,outcome text)
language sql stable security definer set search_path=pg_catalog,public,pg_temp as $$
  with history as (
    select occurred_at t,'order' origin,sequence_id::text eid,actor who,
      concat_ws('/',operation,state,payment_state,invoice_stage) result
      from public.order_activity where order_id=p_order
    union all
    select e.at_time,'invoice',e.id::text,e.actor,e.event
      from public.invoice_events e join public.invoice_jobs j on j.id=e.job_id where j.order_id=p_order
    union all
    select recorded_at,'settlement',id::text,actor,kind from public.settlement_events where order_id=p_order
    union all
    select recorded_at,'fulfilment',id::text,actor,action from public.fulfilment_events where order_id=p_order
  )
  select * from history where public.is_active_user() and (public.is_admin() or public.is_accountant())
    order by t,origin,eid
$$;
revoke all on function public.operation_cases(text,integer), public.order_timeline(uuid) from public,anon;
grant execute on function public.operation_cases(text,integer), public.order_timeline(uuid) to authenticated;


-- Log successful authorization separately from a print or a successful download.
create function public.request_invoice_document(p_order_id uuid)
returns text language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare resolved text;
begin
  resolved:=public.get_authorized_invoice_path(p_order_id);
  if nullif(trim(resolved),'') is null then raise exception 'Document unavailable'; end if;
  insert into public.order_activity(order_id,actor,operation,state,payment_state,invoice_stage)
    select id,auth.uid(),'DOCUMENT_AUTHORIZED',status::text,payment_status,invoice_stage
    from public.orders where id=p_order_id;
  return resolved;
end $$;
revoke all on function public.request_invoice_document(uuid) from public,anon;
grant execute on function public.request_invoice_document(uuid) to authenticated;

-- Return one small JSON page so a low PostgREST row cap cannot split a batch
-- of representative names from its orders. No snapshots or private paths.
create function public.accounting_queue_page(p_status public.order_status default null,
  p_before timestamptz default null, p_id uuid default null, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
declare result jsonb;
begin
  if auth.uid() is null or not coalesce(public.is_active_user() and
    (public.is_admin() or public.is_accountant()),false) then
    raise exception 'Active accounting staff required' using errcode='42501';
  end if;
  if (p_before is null) <> (p_id is null) then raise exception 'Incomplete cursor'; end if;
  with page as materialized (
    select id,customer_id,employee_id,status,created_at,updated_at,invoice_number,
      payment_status,invoice_stage,tally_sync_status,credit_paise,dispatched_at
    from public.orders
    where status<>'DRAFT' and (p_status is null or status=p_status)
      and (p_before is null or (created_at,id)<(p_before,p_id))
    order by created_at desc,id desc limit greatest(1,least(coalesce(p_limit,50),100))
  )
  select coalesce(jsonb_agg(to_jsonb(q) || jsonb_build_object(
    'customers',jsonb_build_object('name',c.name),
    'profiles',jsonb_build_object('full_name',p.full_name))
    order by q.created_at desc,q.id desc),'[]'::jsonb) into result
  from page q left join public.customers c on c.id=q.customer_id
  left join public.profiles p on p.id=q.employee_id;
  return result;
end $$;
revoke all on function public.accounting_queue_page(public.order_status,timestamptz,uuid,integer) from public,anon;
grant execute on function public.accounting_queue_page(public.order_status,timestamptz,uuid,integer) to authenticated;

-- Plain PostgreSQL rehearsals have no Supabase publication.
do $$
begin
  if exists(select from pg_publication where pubname='supabase_realtime')
    and not exists(select from pg_publication_tables where pubname='supabase_realtime'
      and schemaname='public' and tablename='orders') then
    alter publication supabase_realtime add table public.orders;
  end if;
end $$;

-- Existing imports can lack SKUs. Preserve their identity when an admin prices them.
create or replace function save_catalog_variant(p_id uuid,p_version bigint,p_data jsonb,p_specs jsonb)
returns uuid language plpgsql security definer set search_path=public as $$
declare
 v variants; item uuid; sku_value text:=nullif(trim(p_data->>'sku'),'');
 reason text:=nullif(trim(p_data->>'free_reason'),''); price numeric:=(p_data->>'mrp')::numeric;
begin
 perform require_accounts();
 perform 1 from catalog_revision for update;
 if nullif(trim(p_data->>'name'),'') is null or (p_id is null and sku_value is null) or price is null or price<0 or price>='Infinity'::numeric
   or price<>round(price,2) or (price=0 and (not is_admin() or reason is null))
   or jsonb_typeof(p_specs) is distinct from 'array'
 then raise exception 'Invalid name, SKU, price or specs'; end if;
 if p_id is null then
   insert into variants(series_id,name,sku,mrp,std_pkg_qty,box_pkg_qty,hsn_code,image_url,free_reason,free_approved_by)
   values((p_data->>'series_id')::uuid,trim(p_data->>'name'),sku_value,price,(p_data->>'std_pkg_qty')::int,
     (p_data->>'box_pkg_qty')::int,p_data->>'hsn_code',p_data->>'image_url',
     case when price=0 then reason end,case when price=0 then auth.uid() end) returning id into item;
 else
   select * into strict v from variants where id=p_id and archived_at is null for update;
   if p_version is distinct from v.catalog_version or v.series_id is distinct from (p_data->>'series_id')::uuid
   then raise exception 'Stale variant, reopen the editor'; end if;
   if sku_value is null and (v.sku is not null or is_admin() is not true or price<=0)
   then raise exception 'Verified SKU required'; end if;
   if not v.is_active and v.mrp=0 and price>0 and is_admin() is not true
   then raise insufficient_privilege; end if;
   update variants set is_active=v.is_active or (v.mrp=0 and price>0), name=trim(p_data->>'name'),mrp=price,sku=sku_value,std_pkg_qty=(p_data->>'std_pkg_qty')::int,
     box_pkg_qty=(p_data->>'box_pkg_qty')::int,hsn_code=p_data->>'hsn_code',image_url=p_data->>'image_url',
     free_reason=case when price=0 then reason end,free_approved_by=case when price=0 then auth.uid() end
     where id=p_id returning id into item;
   delete from variant_spec_attributes where variant_id=item;
 end if;
 if exists(select from jsonb_array_elements(p_specs) x where nullif(trim(x->>'key'),'') is null or nullif(trim(x->>'value'),'') is null)
   or jsonb_array_length(p_specs)<>(select count(distinct lower(trim(x->>'key'))) from jsonb_array_elements(p_specs) x)
 then raise exception 'Invalid or duplicate specification'; end if;
 insert into variant_spec_attributes(variant_id,key,value,sort_order)
 select item,trim(x->>'key'),trim(x->>'value'),i from jsonb_array_elements(p_specs) with ordinality t(x,i);
 return item;
end $$;

commit;
