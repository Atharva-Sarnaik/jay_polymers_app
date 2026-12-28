-- One original per order. Mutable delivery state is separate from the frozen input.
begin;
-- New catalog items inherit the business default unless an explicit slab is supplied.
create function invoice_default_gst() returns numeric language sql stable security definer
set search_path=public as $$ select (select default_gst_rate_pct from app_settings) $$;
alter table variants alter column gst_rate_pct set default invoice_default_gst();
alter table variants add column sku text;
create unique index variant_sku on variants(lower(trim(sku))) where nullif(trim(sku),'') is not null;
create table invoice_jobs (
  order_id uuid primary key references orders,
  id uuid unique not null default gen_random_uuid(),
  issuer text not null check (issuer in ('TALLY','STANDALONE')),
  company text not null, period int not null, kind text not null,
  issued_on date not null, config_version bigint not null,
  snapshot jsonb not null, state text not null check
    (state in ('CLAIMED','RECONCILE','REVIEW','PDF_PENDING','READY')),
  claim uuid, operator_id uuid references auth.users, expires_at timestamptz,
  number text, evidence jsonb, pdf_sha256 text,
  unique(issuer,company,period,kind,number)
);
create unique index invoice_external_identity on invoice_jobs(company, (evidence->>'guid'))
  where issuer='TALLY';
create table invoice_events (
  id bigint generated always as identity primary key,
  job_id uuid not null references invoice_jobs(id), at_time timestamptz not null default clock_timestamp(),
  actor uuid default auth.uid(), claim uuid, event text not null, detail jsonb
);
alter table invoice_jobs enable row level security;
alter table invoice_events enable row level security;
revoke all on invoice_jobs, invoice_events from public,anon,authenticated;
grant select on invoice_jobs, invoice_events to service_role;
alter table orders add column invoice_stage text, add column invoice_bill_reference text;

-- Retire all legacy writer overloads, including the service-role path.
do $$
declare f regprocedure;
begin
 for f in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace
 and proname in ('reserve_tally_invoice_issuance','record_tally_voucher_posted',
 'record_tally_voucher_outcome','finalize_tally_invoice','finalize_legacy_tally_invoice_pdf',
 'reserve_standalone_invoice_issuance','finalize_standalone_invoice',
 'resolve_tally_reservation_supervised','release_tally_reservation_before_send','release_standalone_invoice_reservation','generate_invoice_number')
 loop execute format('revoke execute on function %s from public,anon,authenticated,service_role',f); end loop;
end $$;

create or replace function generate_invoice_number() returns text language plpgsql
set search_path=public as $$
declare n text; prefix text; candidate text;
begin
 select trim(invoice_prefix) into strict prefix from app_settings;
 if nullif(prefix,'') is null then raise exception 'Missing invoice prefix'; end if;
 loop
   n:=nextval('invoice_number_seq')::text;
   candidate:=prefix||'-'||to_char(now() at time zone 'Asia/Kolkata','YYYY')||'-'||lpad(n,greatest(5,length(n)),'0');
   exit when not exists(select from orders where invoice_number=candidate);
 end loop;
 return candidate;
end $$;

create function invoice_guard() returns trigger language plpgsql security definer set search_path=public as $$
declare locked boolean;
begin
 if tg_table_name='order_line_items' then
   if tg_op='UPDATE' and new.order_id<>old.order_id then raise exception 'Cannot move order lines'; end if;
   select invoice_stage is not null or status in ('INVOICED','SENT_TO_CUSTOMER')
     or tally_sync_status in ('POSTED','UNCERTAIN','RESERVING') into locked
     from orders where id=coalesce(new.order_id,old.order_id) for update;
   if locked then raise exception 'Invoice lines are frozen'; end if;
 elsif tg_op='INSERT' then
   if new.invoice_stage is not null or new.invoice_bill_reference is not null or new.invoice_number is not null
      or new.status in ('INVOICED','SENT_TO_CUSTOMER') or new.invoice_pdf_url is not null
   then raise exception 'Use invoice workflow'; end if;
 elsif old.invoice_stage is not null or old.status in ('INVOICED','SENT_TO_CUSTOMER')
      or old.tally_sync_status in ('POSTED','UNCERTAIN','RESERVING') then
   if tg_op='DELETE' then raise exception 'Cannot delete issued order'; end if;
   if current_setting('app.invoice_transition',true) is distinct from '1' then
     if (new.status<>old.status and not (old.status='INVOICED' and new.status='SENT_TO_CUSTOMER'))
       or (to_jsonb(new)-array['updated_at','payment_status','status','sent_at','paid_at','amount_paid','payment_date'])
       is distinct from (to_jsonb(old)-array['updated_at','payment_status','status','sent_at','paid_at','amount_paid','payment_date'])
     then raise exception 'Invoice is frozen'; end if;
   end if;
 elsif tg_op='UPDATE' and (new.invoice_stage is not null or new.invoice_bill_reference is not null
    or new.status in ('INVOICED','SENT_TO_CUSTOMER') or new.invoice_number is distinct from old.invoice_number
    or new.invoice_pdf_url is distinct from old.invoice_pdf_url or new.invoiced_at is distinct from old.invoiced_at
    or new.tally_sync_status is distinct from old.tally_sync_status
    or new.tally_voucher_number is distinct from old.tally_voucher_number)
    and current_setting('app.invoice_transition',true) is distinct from '1'
 then raise exception 'Use invoice workflow'; end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
create trigger invoice_order_guard before insert or update or delete on orders for each row execute function invoice_guard();
create trigger invoice_line_guard before insert or update or delete on order_line_items for each row execute function invoice_guard();

create function issue_invoice(p_order uuid,p_revision int,p_mode text,p_version bigint)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
 o orders; c customers; s app_settings; cfg tally_config; j invoice_jobs;
 lines jsonb; d date:=(now() at time zone 'Asia/Kolkata')::date;
 token uuid; standalone boolean:=p_mode='STANDALONE';
begin
 if auth.uid() is null or not coalesce(is_active_user() and (is_admin() or is_accountant()),false)
 then raise exception 'Forbidden'; end if;
 select * into strict o from orders where id=p_order for update;
 if p_revision is distinct from o.current_price_revision then raise exception 'Stale order'; end if;
 select * into j from invoice_jobs where order_id=p_order for update;
 if not found then
   select * into strict cfg from tally_config for share;
   select * into strict s from app_settings for share;
   select * into strict c from customers where id=o.customer_id for update;
   if cfg.config_version is distinct from p_version or cfg.issuer_mode is distinct from p_mode
     or p_mode not in ('TALLY','STANDALONE') or cfg.is_enabled is distinct from (not standalone)
     or (standalone and cfg.standalone_authorized_by is null)
   then raise exception 'Issuer not authorized or stale'; end if;
   if o.status not in ('SUBMITTED','CHIT_GENERATED','DISCOUNTED') or o.invoice_number is not null
     or o.tally_sync_status in ('POSTED','RESERVING','UNCERTAIN') or o.issuance_attempt_id is not null or o.tally_voucher_number is not null or o.invoice_pdf_url is not null
     or (s.require_chit_before_invoice and nullif(trim(o.chit_pdf_url),'') is null)
     or o.payable_paise is null or o.payable_paise<=0 or o.tax_regime is null or o.tax_regime='AMBIGUOUS'
     or not exists(select from order_price_revisions where order_id=p_order and revision_no=p_revision and payable_paise=o.payable_paise
       and taxable_paise=o.taxable_paise and total_tax_paise=o.total_tax_paise
       and round_off_paise=o.round_off_paise and tax_regime=o.tax_regime
       and cgst_paise=coalesce(o.cgst_paise,0) and sgst_paise=coalesce(o.sgst_paise,0)
       and igst_paise=coalesce(o.igst_paise,0))
   then raise exception 'Order not ready for issuance'; end if;
   if not c.is_active or c.lifecycle_state<>'ACTIVE' or
    (s.enforce_credit_limit and not coalesce(c.is_unlimited_credit,false)
     and compute_dealer_exposure_paise_internal(c.id)>coalesce(c.credit_limit,0)*100)
   then raise exception 'Customer inactive or credit exceeded'; end if;
   if trim(s.company_name)='' or trim(c.name)='' or trim(s.seller_address)='' or trim(s.seller_gstin)=''
   then raise exception 'Incomplete seller profile'; end if;
   if not standalone and (cfg.worker_mode_enabled or cfg.direct_client_tally_disabled
      or coalesce(trim(cfg.company_name),'')='' or trim(cfg.sales_voucher_type)=''
      or trim(cfg.sales_ledger_name)='' or coalesce(trim(c.tally_ledger_name),'')=''
      or exists(select from order_line_items l join variants v on v.id=l.variant_id
        where l.order_id=p_order and coalesce(trim(v.tally_stock_item_name),'')=''))
   then raise exception 'Tally route or master setup required'; end if;
   select jsonb_agg(to_jsonb(l)||jsonb_build_object('variants',to_jsonb(v)) order by l.id)
    into lines from order_line_items l join variants v on v.id=l.variant_id where l.order_id=p_order;
   if lines is null or exists(select from order_line_items where order_id=p_order and
     (qty<=0 or line_taxable_paise is null or gst_rate_pct_snapshot is null))
     or (select sum(line_taxable_paise) from order_line_items where order_id=p_order) is distinct from o.taxable_paise
     or o.taxable_paise+o.total_tax_paise+o.round_off_paise is distinct from o.payable_paise
   then raise exception 'Incomplete invoice lines'; end if;
   insert into invoice_jobs(order_id,issuer,company,period,kind,issued_on,config_version,snapshot,state,number)
   values(p_order,p_mode,case when standalone then s.seller_gstin else cfg.company_name end,
     extract(year from d - interval '3 months'),case when standalone then s.invoice_prefix else cfg.sales_voucher_type end,
     d,p_version,jsonb_build_object('order',to_jsonb(o)||jsonb_build_object('order_line_items',lines,'invoiced_at',d),
       'customer',to_jsonb(c),'settings',to_jsonb(s)),
     case when standalone then 'PDF_PENDING' else 'CLAIMED' end,
     case when standalone then generate_invoice_number() end) returning * into j;
   insert into invoice_events(job_id,event) values(j.id,'RESERVED');
   perform set_config('app.trusted_order_write','1',true);
   perform set_config('app.invoice_transition','1',true);
   update orders set issuance_attempt_id=j.id, issuance_operator_id=auth.uid(), issuance_reserved_at=now(),
     issuance_issuer_mode=p_mode, issuance_company_name=j.company, issuance_config_version=p_version,
     invoice_stage=j.state,invoice_number=j.number,tally_sync_status='RESERVING',
     invoiced_at=case when standalone then d::timestamp at time zone 'Asia/Kolkata' end where id=p_order;
   perform set_config('app.invoice_transition','0',true);
   perform set_config('app.trusted_order_write','0',true);
 end if;
 if j.state='CLAIMED' and (j.expires_at is null or j.expires_at<=clock_timestamp()) then
   token:=gen_random_uuid();
   update invoice_jobs set operator_id=auth.uid(), claim=token,expires_at=clock_timestamp()+interval '2 minutes'
     where order_id=p_order;
   insert into invoice_events(job_id,event,claim) values(j.id,'CLAIMED',token);
 end if;
 return (to_jsonb(j)-'claim')||jsonb_build_object('token',token);
end $$;
revoke all on function issue_invoice from public,anon;
grant execute on function issue_invoice to authenticated;
-- Only the current lease can cross the Create boundary. No transition back.
create function invoice_event(p_order uuid,p_action text,p_token uuid default null,p_data jsonb default null)
returns text language plpgsql security definer set search_path=public as $$
declare j invoice_jobs; cfg tally_config; expected jsonb; ref text; o jsonb;
begin
 if auth.uid() is null or not coalesce(is_active_user() and (is_admin() or is_accountant()),false)
 then raise exception 'Forbidden'; end if;
 perform 1 from orders where id=p_order for update;
 select * into strict j from invoice_jobs where order_id=p_order for update;
 select * into strict cfg from tally_config for share;
 if j.issuer<>'TALLY' or cfg.config_version<>j.config_version or cfg.company_name<>j.company
   or not cfg.is_enabled or cfg.issuer_mode<>'TALLY' or cfg.worker_mode_enabled or cfg.direct_client_tally_disabled
 then raise exception 'Issuer changed or unavailable'; end if;
 if p_action='SEND' then
   if j.state<>'CLAIMED' or j.claim is distinct from p_token or p_token is null or
      j.operator_id<>auth.uid() or j.expires_at<=clock_timestamp() then raise exception 'Invalid send lease'; end if;
   j.state:='RECONCILE';
 elsif p_action='READBACK' and j.state in ('RECONCILE','REVIEW','PDF_PENDING','READY') then
   ref:='ORD-'||upper(p_order::text);
   o:=j.snapshot->'order';
   select jsonb_agg(jsonb_build_object('item',l#>>'{variants,tally_stock_item_name}',
     'qty',l->'qty','unit',coalesce(l->>'unit_snapshot',l#>>'{variants,tally_unit}','Nos'),
     'paise',l->'line_taxable_paise','sales',cfg.sales_ledger_name)) into expected
     from jsonb_array_elements(o->'order_line_items') l;
   if (p_data->>'company'=j.company and p_data->>'type'=j.kind
      and p_data->>'reference'=ref and p_data->>'bill'=ref
      and p_data->>'party'=j.snapshot#>>'{customer,tally_ledger_name}'
      and p_data->>'date'=to_char(j.issued_on,'YYYYMMDD')
      and p_data->'amount'=o->'payable_paise' and p_data->'bill_amount'=o->'payable_paise'
      and p_data->'lines' = expected
      and p_data->'taxes'=(select coalesce(jsonb_object_agg(k,v),'{}') from
        (values (cfg.cgst_ledger_name,o->'cgst_paise'),(cfg.sgst_ledger_name,o->'sgst_paise'),
          (cfg.igst_ledger_name,o->'igst_paise'),(cfg.round_off_ledger_name,o->'round_off_paise')) t(k,v)
        where v<>'0'::jsonb and v<>'null'::jsonb)
      and trim(p_data->>'guid')<>'' and p_data->>'master' ~ '^[1-9][0-9]*$'
      and trim(p_data->>'number')<>'' and trim(p_data->>'number') !~* '^TALLY-'
      and (j.evidence is null or j.evidence=p_data)) is true then
     j.evidence:=p_data; j.number:=p_data->>'number';
     j.state:=case when j.pdf_sha256 is null then 'PDF_PENDING' else 'READY' end;
   else j.state:='REVIEW'; end if;
 else raise exception 'Invalid invoice transition'; end if;
 insert into invoice_events(job_id,claim,event,detail) values(j.id,j.claim,j.state,p_data);
 update invoice_jobs set state=j.state,evidence=j.evidence,number=j.number where id=j.id;
 perform set_config('app.trusted_order_write','1',true);
 perform set_config('app.invoice_transition','1',true);
 update orders set invoice_stage=j.state,tally_sync_status=case when j.evidence is null then 'UNCERTAIN' else 'POSTED' end,
   invoice_number=j.number,tally_voucher_number=j.number,tally_master_id=j.evidence->>'master',
   tally_voucher_guid=j.evidence->>'guid', invoice_bill_reference=j.evidence->>'bill',
   invoiced_at=case when j.evidence is not null then j.issued_on::timestamp at time zone 'Asia/Kolkata' end
 where id=p_order;
 perform set_config('app.invoice_transition','0',true);
   perform set_config('app.trusted_order_write','0',true);
 return j.state;
end $$;
revoke all on function invoice_event from public,anon;
grant execute on function invoice_event to authenticated;

-- Preserve legacy originals for supervised accounting review.
create view invoice_legacy_review with (security_invoker=true) as
 select id,invoice_number,tally_voucher_number,tally_sync_status from orders
 where invoice_stage is null and (invoice_number ilike 'TALLY-%' or tally_voucher_number ilike 'TALLY-%'
   or tally_sync_status in ('RESERVING','UNCERTAIN') or (tally_sync_status='POSTED' and invoice_pdf_url is null));
revoke all on invoice_legacy_review from public,anon,authenticated;
grant select on invoice_legacy_review to service_role;
drop policy if exists invoices_edge_insert on storage.objects;
create policy invoice_no_update on storage.objects as restrictive for update to authenticated
 using (bucket_id<>'invoices') with check (bucket_id<>'invoices');
create policy invoice_no_delete on storage.objects as restrictive for delete to authenticated using (bucket_id<>'invoices');

create function publish_invoice(p_order uuid,p_hash text,p_actor uuid) returns text
language plpgsql security definer set search_path=public as $$
declare j invoice_jobs; path text;
begin
 perform 1 from orders where id=p_order for update;
 select * into strict j from invoice_jobs where order_id=p_order for update;
 path:='invoices/'||p_order||'_'||j.id||'.pdf';
 if j.state='READY' and j.pdf_sha256=p_hash then return path; end if;
 if j.state<>'PDF_PENDING' or j.number is null or p_hash is null or p_hash !~ '^[a-f0-9]{64}$'
   or not exists(select from storage.objects where bucket_id='invoices' and name=path)
 then raise exception 'Invoice not ready for publication'; end if;
 update invoice_jobs set state='READY',pdf_sha256=p_hash where id=j.id;
 insert into invoice_events(job_id,event,actor) values(j.id,'READY',p_actor);
 perform set_config('app.trusted_order_write','1',true);
 perform set_config('app.invoice_transition','1',true);
 update orders set invoice_stage='READY',status='INVOICED',invoice_pdf_url=path,
   tally_sync_status=case when j.issuer='TALLY' then 'POSTED' else 'NOT_POSTED' end where id=p_order;
 perform set_config('app.invoice_transition','0',true);
   perform set_config('app.trusted_order_write','0',true);
 return path;
end $$;
revoke all on function publish_invoice from public,anon,authenticated;
grant execute on function publish_invoice to service_role;
commit;
