-- Pending bills are observations only. Only explicit, reviewed allocations settle a sale.
begin;
alter type order_status add value if not exists 'CANCELLED';
alter type order_status add value if not exists 'REJECTED';
alter table orders add column dispatched_at timestamptz,
 add column credit_paise bigint not null default 0 check(credit_paise>=0),
 add column outstanding_paise bigint generated always as
 (case when status not in ('SUBMITTED','CHIT_GENERATED','DISCOUNTED','INVOICED','SENT_TO_CUSTOMER') then 0
   when payable_paise is null then null else greatest(0,payable_paise-credit_paise-round(paid_amount*100)::bigint) end) stored;
alter table orders drop constraint orders_payment_status_check;
alter table orders add constraint orders_payment_status_check
 check(payment_status in ('UNPAID','PARTIAL','PAID','CREDITED'));
revoke execute on function update_order_payment_status_manual(uuid,text) from public,anon,authenticated,service_role;

create table receipt_runs(
 id uuid primary key default gen_random_uuid(), company text not null, fiscal_year int not null,
 revision text not null, coverage text not null, complete boolean not null, rows_json jsonb not null,
 staged_by uuid not null references auth.users, staged_at timestamptz not null default now(),
 reviewer uuid references auth.users, reviewed_at timestamptz, review_reason text,
 unique(company,fiscal_year,revision)
);
create table settlement_events(
 id uuid primary key default gen_random_uuid(), order_id uuid not null references orders,
 company text not null, fiscal_year int not null, source_id text not null,
 kind text not null check(kind in ('RECEIPT','REVERSAL','CREDIT','PROVISIONAL')),
 paise bigint not null check((kind='REVERSAL' and paise<0) or (kind<>'REVERSAL' and paise>0)),
 reverses uuid references settlement_events, matches uuid unique references settlement_events,
 actor uuid not null references auth.users, reason text not null, recorded_at timestamptz not null default now(),
 run_id uuid references receipt_runs, evidence jsonb not null
);
create unique index settlement_identity on settlement_events(company,fiscal_year,source_id) where kind<>'PROVISIONAL';
create unique index provisional_identity on settlement_events(company,fiscal_year,source_id) where kind='PROVISIONAL';
-- A single source transaction can cover several bills but cannot settle the
-- same original twice under different allocation IDs.
create unique index receipt_transaction_per_invoice on settlement_events
 (order_id, (trim(evidence->>'transaction_id'))) where run_id is not null;
create index settlement_history on settlement_events(order_id,recorded_at);
create table fulfilment_events(
 id uuid primary key default gen_random_uuid(), order_id uuid not null references orders,
 action text not null, actor uuid not null references auth.users, reason text not null,
 recorded_at timestamptz not null default now(), unique(order_id,action)
);
alter table receipt_runs enable row level security;
alter table settlement_events enable row level security;
alter table fulfilment_events enable row level security;
revoke all on receipt_runs,settlement_events,fulfilment_events from public,anon,authenticated;
grant select on receipt_runs,settlement_events,fulfilment_events to authenticated;
create policy receipt_staff on receipt_runs for select to authenticated using(is_active_user() and (is_admin() or is_accountant()));
create policy settlement_staff on settlement_events for select to authenticated using(is_active_user() and (is_admin() or is_accountant()));
create policy fulfilment_staff on fulfilment_events for select to authenticated using(is_active_user() and (is_admin() or is_accountant()));

create function require_accounts() returns void language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or not coalesce(is_active_user() and (is_admin() or is_accountant()),false)
 then raise exception 'Active accounting role required'; end if;
end $$;
revoke all on function require_accounts from public,anon,authenticated;

-- Use the same lock and balance derivation for manual and imported transactions.
create function allocate_evidence(p_order uuid,p_kind text,p_source text,p_paise bigint,p_reason text,
 p_original text,p_run uuid,p_evidence jsonb) returns uuid
language plpgsql security definer set search_path=public as $$
declare
 o orders; j invoice_jobs; prior settlement_events; provisional settlement_events; original settlement_events;
 event_id uuid; paid bigint; credited bigint; amount_due bigint;
begin
 perform require_accounts();
 if nullif(trim(p_reason),'') is null or nullif(trim(p_source),'') is null or p_paise is null
    or p_paise=0 or (p_paise<0) is distinct from (p_kind='REVERSAL')
    or (p_kind='REVERSAL') is distinct from (nullif(trim(p_original),'') is not null)
 then raise exception 'Source, signed paise, reversal link and reason must be valid'; end if;
 p_source:=trim(p_source);
 perform 1 from customers where id=(select customer_id from orders where id=p_order) for update;
 select * into strict o from orders where id=p_order for update;
 select * into strict j from invoice_jobs where order_id=p_order;
 if o.status not in ('INVOICED','SENT_TO_CUSTOMER') or j.state<>'READY' or o.payable_paise is null
 then raise exception 'Verified original invoice required'; end if;
 if (o.paid_amount<>0 or o.payment_status<>'UNPAID') and not exists(
   select from settlement_events where order_id=p_order and kind<>'PROVISIONAL')
 then raise exception 'Legacy balance requires reconciliation before allocation'; end if;
 if j.issuer='TALLY' and p_run is null and p_kind<>'PROVISIONAL' then
   raise exception 'Tally allocations require reviewed evidence';
 end if;
 select * into prior from settlement_events where company=j.company and fiscal_year=j.period
   and source_id=p_source and kind<>'PROVISIONAL';
 if found then
   if prior.order_id=p_order and prior.kind=p_kind and prior.paise=p_paise
     and prior.evidence=p_evidence then return prior.id; end if;
   raise exception 'Conflicting allocation identity';
 end if;
 select * into provisional from settlement_events where company=j.company and fiscal_year=j.period
   and source_id=p_source and kind='PROVISIONAL';
 if found then
   if provisional.order_id<>p_order or provisional.paise<>p_paise or p_kind not in ('RECEIPT','PROVISIONAL')
   then raise exception 'Conflicting provisional receipt'; end if;
   if p_kind='PROVISIONAL' then return provisional.id; end if;
 end if;
 if p_kind='REVERSAL' then
   select * into original from settlement_events where order_id=p_order and source_id=trim(p_original) and kind='RECEIPT';
   if not found or original.paise+p_paise+coalesce((select sum(paise) from settlement_events where reverses=original.id),0)<0
   then raise exception 'Unknown or excessive reversal'; end if;
 end if;
 insert into settlement_events(order_id,company,fiscal_year,source_id,kind,paise,reverses,matches,actor,reason,run_id,evidence)
 values(p_order,j.company,j.period,p_source,p_kind,p_paise,original.id,provisional.id,auth.uid(),trim(p_reason),p_run,p_evidence)
 returning id into event_id;
 if p_kind='PROVISIONAL' then return event_id; end if;
 select coalesce(sum(paise) filter(where kind in ('RECEIPT','REVERSAL')),0),
        coalesce(sum(paise) filter(where kind='CREDIT'),0) into paid,credited from settlement_events where order_id=p_order;
 amount_due:=o.payable_paise-credited-paid;
 if paid<0 or amount_due<0 then raise exception 'Allocation exceeds invoice balance'; end if;
 perform set_config('app.trusted_order_write','1',true);
 perform set_config('app.invoice_transition','1',true);
 perform set_config('app.settlement_write','1',true);
 update orders set paid_amount=paid/100.0, credit_paise=credited,
   payment_status=case when amount_due=0 and credited>0 then 'CREDITED' when amount_due=0 then 'PAID'
     when paid>0 then 'PARTIAL' else 'UNPAID' end where id=p_order;
 perform set_config('app.settlement_write','0',true);
 perform set_config('app.invoice_transition','0',true);
 perform set_config('app.trusted_order_write','0',true);
 return event_id;
end $$;
revoke all on function allocate_evidence from public,anon,authenticated,service_role;

create function record_manual_allocation(p_order uuid,p_kind text,p_source text,p_paise bigint,
 p_reason text,p_original text default null) returns uuid
language plpgsql security definer set search_path=public as $$
declare mode text;
begin
 perform require_accounts();
 select issuer into strict mode from invoice_jobs where order_id=p_order;
 if p_kind not in ('RECEIPT','REVERSAL','CREDIT') or (mode='TALLY' and p_kind<>'RECEIPT')
 then raise exception 'Review external evidence for this action'; end if;
 return allocate_evidence(p_order,case when mode='TALLY' then 'PROVISIONAL' else p_kind end,
   p_source,p_paise,p_reason,p_original,null,jsonb_build_object('original',p_original,'reason',trim(p_reason)));
end $$;

-- One report covers a single company and original invoice fiscal year. A row identifies
-- a source allocation, not an invoice number or a payment voucher shared by multiple bills.
create function stage_receipts(p_company text,p_year int,p_revision text,p_coverage text,p_complete boolean,p_rows jsonb)
returns uuid language plpgsql security definer set search_path=public as $$
declare r receipt_runs;
begin
 perform require_accounts();
 if nullif(trim(p_revision),'') is null or nullif(trim(p_coverage),'') is null or p_year is null
   or jsonb_typeof(p_rows) is distinct from 'array' or not exists(select from tally_config
   where is_enabled and issuer_mode='TALLY' and company_name=p_company)
 then raise exception 'Invalid source report or company'; end if;
 insert into receipt_runs(company,fiscal_year,revision,coverage,complete,rows_json,staged_by)
 values(p_company,p_year,trim(p_revision),p_coverage,p_complete,p_rows,auth.uid())
 on conflict(company,fiscal_year,revision) do nothing;
 select * into strict r from receipt_runs where company=p_company and fiscal_year=p_year and revision=trim(p_revision);
 if r.rows_json<>p_rows or r.coverage<>p_coverage or r.complete<>p_complete then raise exception 'Changed source revision'; end if;
 return r.id;
end $$;

create function review_receipts(p_run uuid,p_reason text) returns int
language plpgsql security definer set search_path=public as $$
declare r receipt_runs; row_data jsonb; j invoice_jobs; n int;
begin
 perform require_accounts();
 select * into strict r from receipt_runs where id=p_run for update;
 if r.reviewed_at is not null then return 0; end if;
 n:=jsonb_array_length(r.rows_json);
 if not r.complete or n=0 or nullif(trim(p_reason),'') is null or
    n<>(select count(distinct trim(x->>'allocation_id')) from jsonb_array_elements(r.rows_json) x)
    or not exists(select from tally_config where is_enabled and issuer_mode='TALLY' and company_name=r.company)
 then raise exception 'Incomplete, duplicate or unverified report'; end if;
 perform 1 from customers where id in (
   select customer_id from orders where id in
     (select (x->>'order_id')::uuid from jsonb_array_elements(r.rows_json) x))
 order by id for update;
 -- Lock all originals in a deterministic order before processing signed events in report order.
 perform 1 from orders where id in (select (x->>'order_id')::uuid from jsonb_array_elements(r.rows_json) x)
 order by id for update;
 for row_data in select * from jsonb_array_elements(r.rows_json) loop
   select * into j from invoice_jobs where order_id=(row_data->>'order_id')::uuid;
   if not found or (j.issuer='TALLY' and j.company=r.company and j.period=r.fiscal_year
      and j.kind=row_data->>'voucher_type' and j.evidence->>'guid'=row_data->>'voucher_guid'
      and j.evidence->>'party'=row_data->>'party' and j.evidence->>'bill'=row_data->>'bill'
      and j.snapshot#>>'{customer,tally_guid}'=row_data->>'ledger_guid'
      and jsonb_typeof(row_data->'transaction_id')='string'
      and jsonb_typeof(row_data->'allocation_id')='string'
      and trim(row_data->>'ledger_guid')<>'' and trim(row_data->>'transaction_id')<>''
      and row_data->>'kind' in ('RECEIPT','REVERSAL','CREDIT')
      and jsonb_typeof(row_data->'paise')='number' and row_data->>'paise' ~ '^-?[0-9]+$') is not true
   then raise exception 'Unmatched receipt identity or malformed evidence'; end if;
   perform allocate_evidence(j.order_id,row_data->>'kind',row_data->>'allocation_id',
     (row_data->>'paise')::bigint,p_reason,row_data->>'reverses',r.id,row_data);
 end loop;
 update receipt_runs set reviewer=auth.uid(),reviewed_at=now(),review_reason=trim(p_reason) where id=r.id;
 return n;
end $$;

-- Never infer an external movement from a newer timestamp alone.
alter table order_line_items add column stock_notice text;
create table stock_matches(
 line_id uuid primary key references order_line_items,
 observation_id uuid not null references tally_stock_observations,
 movement_ref text not null, actor uuid not null references auth.users,
 reviewed_at timestamptz not null default now()
);
alter table stock_matches enable row level security;
revoke all on stock_matches from public,anon,authenticated;
grant select on stock_matches to authenticated;
create policy stock_match_staff on stock_matches for select to authenticated using(is_active_user() and (is_admin() or is_accountant()));
create index stock_observation_latest on tally_stock_observations(variant_id,company_name,imported_at desc);
create index stock_commitment_variant on order_line_items(variant_id,order_id);

create function recent_stock(p_variant uuid) returns tally_stock_observations
language plpgsql security definer set search_path=public as $$
declare obs tally_stock_observations; v variants;
begin
 select * into strict v from variants where id=p_variant;
 select s.* into obs from tally_stock_observations s join tally_config t on t.company_name=s.company_name
 where t.is_enabled and s.variant_id=v.id order by s.imported_at desc,s.id limit 1;
 if (not exists(select from tally_stock_observations newer where newer.variant_id=v.id
      and newer.company_name=obs.company_name and newer.source_observed_at>obs.source_observed_at)
    and obs.status in ('VALID','ZERO','NEGATIVE') and obs.source_observed_at between now()-interval '24 hours' and clock_timestamp()
    and obs.converted_qty is not null and obs.master_guid=v.tally_guid and trim(obs.master_guid)<>''
    and lower(trim(obs.target_unit))=lower(trim(v.tally_unit)) and trim(obs.source_unit)<>''
    and obs.conversion_factor>0 and round(obs.source_qty*obs.conversion_factor,4)=obs.converted_qty) is true
 then return obs; end if;
 return null;
end $$;
revoke all on function recent_stock from public,anon,authenticated;

create function check_stock_commitment() returns trigger language plpgsql security definer set search_path=public as $$
declare obs tally_stock_observations; committed numeric; uncertain boolean;
begin
 if tg_op='UPDATE' and new.qty=old.qty and new.variant_id=old.variant_id then
   new.stock_notice:=old.stock_notice; return new;
 end if;
 perform 1 from variants where id=new.variant_id for no key update;
 obs:=recent_stock(new.variant_id);
 if obs.id is null or lower(trim(coalesce(new.unit_snapshot,obs.target_unit)))<>lower(trim(obs.target_unit)) then
   new.stock_notice:='UNKNOWN'; return new;
 end if;
 select coalesce(sum(l.qty),0),coalesce(bool_or(o.tally_sync_status in ('POSTED','UNCERTAIN')
   or o.dispatched_at is not null or lower(trim(coalesce(l.unit_snapshot,obs.target_unit)))<>lower(trim(obs.target_unit))),false)
 into committed,uncertain
 from order_line_items l join orders o on o.id=l.order_id
 left join stock_matches m on m.line_id=l.id
 where l.variant_id=new.variant_id and l.id<>new.id and o.status in
 ('SUBMITTED','CHIT_GENERATED','DISCOUNTED','INVOICED','SENT_TO_CUSTOMER') and m.line_id is null;
 new.stock_notice:=case when uncertain then 'UNRECONCILED'
    when obs.converted_qty-committed<new.qty then 'SHORT' else null end;
 return new;
end $$;
create trigger stock_commitment before insert or update on order_line_items
 for each row execute function check_stock_commitment();

create function protect_fulfilment() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if tg_table_name='order_line_items' then
   if exists(select from orders where id=coalesce(new.order_id,old.order_id) and status::text in ('CANCELLED','REJECTED'))
   then raise exception 'Closed order'; end if;
 elsif tg_op<>'INSERT' and old.status::text in ('CANCELLED','REJECTED') then
   raise exception 'Closed order';
 elsif tg_op<>'DELETE' and current_setting('app.settlement_write',true) is distinct from '1' then
   if (tg_op='INSERT' and (new.paid_amount<>0 or new.credit_paise<>0 or new.payment_status<>'UNPAID' or new.dispatched_at is not null))
     or (tg_op='UPDATE' and (new.paid_amount,new.credit_paise,new.payment_status,new.dispatched_at)
       is distinct from (old.paid_amount,old.credit_paise,old.payment_status,old.dispatched_at))
     or new.status::text in ('CANCELLED','REJECTED')
   then raise exception 'Use reviewed settlement or fulfilment action'; end if;
 end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
create trigger zz_protect_fulfilment before insert or update or delete on orders for each row execute function protect_fulfilment();
create trigger zz_protect_closed_lines before insert or update or delete on order_line_items for each row execute function protect_fulfilment();

create function fulfil_order(p_order uuid,p_revision int,p_action text,p_reason text)
returns uuid language plpgsql security definer set search_path=public as $$
declare o orders; event fulfilment_events; l order_line_items; obs tally_stock_observations; j invoice_jobs;
begin
 perform require_accounts();
 if nullif(trim(p_reason),'') is null then raise exception 'Reason or movement reference required'; end if;
 perform 1 from customers where id=(select customer_id from orders where id=p_order) for update;
 select * into strict o from orders where id=p_order for update;
 if o.current_price_revision is distinct from p_revision then raise exception 'Stale order'; end if;
 select * into event from fulfilment_events where order_id=p_order and action=p_action;
 if found then
   if event.reason<>trim(p_reason) then raise exception 'Action already recorded'; end if;
   return event.id;
 end if;
 select * into j from invoice_jobs where order_id=p_order;
 perform set_config('app.trusted_order_write','1',true);
 perform set_config('app.invoice_transition','1',true);
 perform set_config('app.settlement_write','1',true);
 if p_action in ('REJECTED','CANCELLED') then
   if o.status not in ('SUBMITTED','CHIT_GENERATED','DISCOUNTED') or j.id is not null or o.invoice_stage is not null
      or o.tally_sync_status<>'NOT_POSTED' or o.invoice_number is not null or o.issuance_attempt_id is not null
   then raise exception 'Cannot cancel an issued or pending invoice'; end if;
   update orders set status=p_action::order_status where id=p_order;
 elsif p_action='DISPATCHED' and o.invoice_stage='READY' and o.status in ('INVOICED','SENT_TO_CUSTOMER')
       and o.dispatched_at is null and o.credit_paise=0 then
   update orders set dispatched_at=now() where id=p_order;
 elsif p_action='STOCK_MATCHED' and o.dispatched_at is not null and o.invoice_stage='READY' and j.issuer='TALLY' then
   if trim(p_reason)<>j.evidence->>'guid' then raise exception 'Use the original Tally movement GUID'; end if;
   for l in select * from order_line_items where order_id=p_order order by variant_id loop
     perform 1 from variants where id=l.variant_id for no key update;
     obs:=recent_stock(l.variant_id);
     if obs.id is null or obs.company_name<>j.company or obs.source_observed_at<o.dispatched_at
       or lower(trim(obs.target_unit))<>lower(trim(coalesce(l.unit_snapshot,obs.target_unit)))
       or not exists(select from jsonb_array_elements(j.snapshot#>'{order,order_line_items}') x
          where x->>'id'=l.id::text and x#>>'{variants,tally_guid}'=obs.master_guid)
     then raise exception 'Fresh matching stock observation required'; end if;
     insert into stock_matches(line_id,observation_id,movement_ref,actor) values(l.id,obs.id,trim(p_reason),auth.uid());
   end loop;
 else raise exception 'Invalid fulfilment transition'; end if;
 insert into fulfilment_events(order_id,action,actor,reason) values(p_order,p_action,auth.uid(),trim(p_reason)) returning * into event;
 perform set_config('app.settlement_write','0',true);
 perform set_config('app.invoice_transition','0',true);
 perform set_config('app.trusted_order_write','0',true);
 return event.id;
end $$;
revoke all on function fulfil_order,record_manual_allocation,stage_receipts,review_receipts from public,anon;
grant execute on function fulfil_order,record_manual_allocation,stage_receipts,review_receipts to authenticated;

create or replace function invoice_guard() returns trigger language plpgsql security definer set search_path=public as $$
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
       or (to_jsonb(new)-array['outstanding_paise','updated_at','payment_status','status','sent_at','paid_at','amount_paid','payment_date'])
       is distinct from (to_jsonb(old)-array['outstanding_paise','updated_at','payment_status','status','sent_at','paid_at','amount_paid','payment_date'])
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
CREATE OR REPLACE FUNCTION compute_dealer_exposure_paise_internal(p_customer_id UUID)
RETURNS BIGINT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_default_gst NUMERIC(5,2) := 18.0;
  v_exposure_p  BIGINT := 0;
BEGIN
  SELECT COALESCE(default_gst_rate_pct, 18.0) INTO v_default_gst FROM app_settings LIMIT 1;

  SELECT COALESCE(SUM(
    GREATEST(
      COALESCE(
        o.payable_paise,
        (
          SELECT COALESCE(ROUND(SUM(
            ROUND(
              oli.mrp_snapshot::NUMERIC(20,8)
              * (1 - oli.std_discount_rate_snapshot::NUMERIC(20,8) / 100.0)
              * (1 - COALESCE(oli.additional_discount_rate, 0)::NUMERIC(20,8) / 100.0)
              * (1 - COALESCE(o.order_discount_pct, 0)::NUMERIC(20,8) / 100.0)
              * oli.qty * 100
            ) * (1 + COALESCE(oli.gst_rate_pct_snapshot, vv.gst_rate_pct, v_default_gst) / 100.0)
          ), 0)::BIGINT, 0)
          FROM order_line_items oli
          LEFT JOIN variants vv ON vv.id = oli.variant_id
          WHERE oli.order_id = o.id
        )
      ) - o.credit_paise - ROUND(COALESCE(o.paid_amount, 0) * 100)::BIGINT,
      0
    )
  ), 0)::BIGINT
  INTO v_exposure_p
  FROM orders o
  WHERE o.customer_id = p_customer_id
    AND o.status IN ('SUBMITTED', 'CHIT_GENERATED', 'DISCOUNTED', 'INVOICED', 'SENT_TO_CUSTOMER'); -- A legacy status alone is never evidence that the amount was settled.

  RETURN v_exposure_p;
END;
$$;

REVOKE ALL ON FUNCTION compute_dealer_exposure_paise_internal(UUID) FROM PUBLIC, anon, authenticated;

-- No unscoped invoice-number fallback. A pending report cannot attest a receipt.
create function payment_comparison(p_company text) returns jsonb
language plpgsql security definer set search_path=public as $$
begin
 perform require_accounts();
 if not exists(select from tally_config where company_name=p_company and is_enabled and issuer_mode='TALLY')
 then raise exception 'Company unavailable'; end if;
 return (select coalesce(jsonb_agg(jsonb_build_object('bill',j.evidence->>'bill',
   'party',j.evidence->>'party','balance',o.outstanding_paise,'state',j.state)),'[]')
   from orders o left join invoice_jobs j on j.order_id=o.id
   where o.tally_sync_status='POSTED' and (j.company=p_company or j.id is null));
end $$;
revoke all on function payment_comparison from public,anon;
grant execute on function payment_comparison to authenticated;
-- Keep the original receipt fields and idempotency checks in the original command.
alter function submit_order_atomic(uuid,jsonb,text,text,timestamptz,bigint,bigint,bigint,bigint,text)
 rename to submit_order_with_quote;
revoke all on function submit_order_with_quote from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION submit_order_atomic(
  p_customer_id               UUID,
  p_items                     JSONB,
  p_local_draft_id            TEXT DEFAULT NULL,
  p_notes                     TEXT DEFAULT NULL,
  p_client_created_at         TIMESTAMPTZ DEFAULT NULL,
  p_expected_payable_paise    BIGINT DEFAULT NULL,
  p_expected_taxable_paise    BIGINT DEFAULT NULL,
  p_expected_total_tax_paise  BIGINT DEFAULT NULL,
  p_expected_round_off_paise  BIGINT DEFAULT NULL,
  p_expected_tax_regime       TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
declare result jsonb; warning text;
begin
 result:=submit_order_with_quote(p_customer_id,p_items,p_local_draft_id,p_notes,p_client_created_at,
    p_expected_payable_paise,p_expected_taxable_paise,p_expected_total_tax_paise,
    p_expected_round_off_paise,p_expected_tax_regime);
 select case when bool_or(stock_notice='SHORT') then 'SHORT'
    when bool_or(stock_notice is not null) then 'UNKNOWN' end into warning
 from order_line_items where order_id=(result->>'order_id')::uuid;
 return result||jsonb_build_object('stock_notice',warning);
end $$;
revoke all on function submit_order_atomic from public,anon;
grant execute on function submit_order_atomic to authenticated;
CREATE OR REPLACE FUNCTION get_dashboard_summary()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_submitted_count     INT := 0;
  v_chit_count          INT := 0;
  v_discounted_count    INT := 0;
  v_invoiced_orders     INT := 0;
  v_unpaid_invoices     INT := 0;
  v_total_revenue       NUMERIC(16,2) := 0;
  v_active_customers    INT := 0;
  v_pending_approvals   INT := 0;
  v_recent_orders       JSONB := '[]'::JSONB;
BEGIN
  IF NOT is_active_user() OR NOT (is_admin() OR is_accountant()) THEN
    RAISE EXCEPTION 'Forbidden: admin or accountant access required';
  END IF;

  WITH order_totals AS (
    SELECT
      o.id,
      o.status::TEXT AS status,
      o.payment_status,
      o.outstanding_paise,
      o.created_at,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(
        ((o.payable_paise - o.credit_paise) / 100.0)::NUMERIC(14,2),
        COALESCE(SUM(
          li.mrp_snapshot
          * (1 - li.std_discount_rate_snapshot / 100.0)
          * (1 - COALESCE(li.additional_discount_rate, 0) / 100.0)
          * li.qty
          * (1 - COALESCE(o.order_discount_pct, 0) / 100.0)
          * (1 + COALESCE(li.gst_rate_pct_snapshot, v.gst_rate_pct, 18.0) / 100.0)
        ), 0)::NUMERIC(14,2)
      ) AS approx_total
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    LEFT JOIN variants v ON v.id = li.variant_id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, o.status, o.payment_status, o.created_at, c.name, o.payable_paise
  )
  SELECT
    COUNT(*) FILTER (WHERE status = 'SUBMITTED')::INT,
    COUNT(*) FILTER (WHERE status = 'CHIT_GENERATED')::INT,
    COUNT(*) FILTER (WHERE status = 'DISCOUNTED')::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER'))::INT,
    COUNT(*) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER') AND coalesce(outstanding_paise>0,payment_status not in ('PAID','CREDITED')))::INT,
    COALESCE(SUM(approx_total) FILTER (WHERE status IN ('INVOICED', 'SENT_TO_CUSTOMER')), 0)::NUMERIC(16,2)
  INTO
    v_submitted_count,
    v_chit_count,
    v_discounted_count,
    v_invoiced_orders,
    v_unpaid_invoices,
    v_total_revenue
  FROM order_totals;

  SELECT
    COUNT(*) FILTER (WHERE lifecycle_state = 'ACTIVE')::INT,
    COUNT(*) FILTER (WHERE lifecycle_state = 'PENDING' AND COALESCE(review_required, FALSE) = FALSE)::INT
  INTO v_active_customers, v_pending_approvals
  FROM customers;

  IF is_admin() THEN
    v_pending_approvals := v_pending_approvals + (
      SELECT COUNT(*)::INT FROM profiles WHERE lifecycle_state = 'PENDING'
    );
  END IF;

  SELECT COALESCE(jsonb_agg(row_to_json(r)), '[]'::JSONB)
  INTO v_recent_orders
  FROM (
    SELECT
      o.id,
      o.status::TEXT AS status,
      o.created_at,
      COALESCE(c.name, 'Walk-in / Direct') AS customer_name,
      COALESCE(SUM(li.qty), 0)::INT AS item_count,
      COALESCE(
        ((o.payable_paise - o.credit_paise) / 100.0)::NUMERIC(14,2),
        0::NUMERIC(14,2)
      ) AS approx_total
    FROM orders o
    LEFT JOIN customers c ON c.id = o.customer_id
    LEFT JOIN order_line_items li ON li.order_id = o.id
    WHERE o.status <> 'DRAFT'
    GROUP BY o.id, o.status, o.created_at, c.name, o.payable_paise
    ORDER BY o.created_at DESC
    LIMIT 10
  ) r;

  RETURN jsonb_build_object(
    'submitted_count', v_submitted_count,
    'chit_count', v_chit_count,
    'discounted_count', v_discounted_count,
    'invoiced_orders', v_invoiced_orders,
    'unpaid_invoices', v_unpaid_invoices,
    'total_revenue', v_total_revenue,
    'active_customers', v_active_customers,
    'pending_approvals', v_pending_approvals,
    'recent_orders', v_recent_orders
  );
END;
$$;

commit;
