begin;

DROP VIEW IF EXISTS variants_with_current_discount;
CREATE VIEW variants_with_current_discount AS
SELECT
  v.id,
  v.series_id,
  v.name,
  v.mrp,
  v.std_pkg_qty,
  v.box_pkg_qty,
  v.hsn_code,
  v.is_active,
  v.created_at,
  CASE
    WHEN NOT is_active_user() THEN 0::NUMERIC(5,2)
    WHEN get_my_role() = 'customer' AND NOT COALESCE((SELECT customer_show_discounts FROM app_settings LIMIT 1), TRUE)
      THEN 0::NUMERIC(5,2)
    ELSE COALESCE(d.rate_pct, 0)::NUMERIC(5,2)
  END AS current_discount_rate, v.gst_rate_pct, v.sku, v.image_url, v.tally_unit
FROM variants v
LEFT JOIN LATERAL (
  SELECT rate_pct
  FROM discount_rate_history
  WHERE variant_id = v.id
    AND effective_from <= statement_timestamp()
  ORDER BY effective_from DESC, created_at DESC, id DESC
  LIMIT 1
) d ON TRUE
WHERE is_active_user();
GRANT SELECT ON variants_with_current_discount TO authenticated;

-- Existing drafts and explicitly provisional offline orders retain their original protocol.
-- A reviewed online draft is bound to every line and tax component across restarts.
create table checkout_approvals (
 actor uuid not null, draft text not null, dealer uuid not null, fingerprint text not null,
 approved_at timestamptz not null default now(), primary key(actor,draft)
);
alter table checkout_approvals enable row level security;
revoke all on checkout_approvals from public,anon,authenticated;

create function quote_fingerprint(q jsonb) returns text language sql immutable
set search_path=pg_catalog as $$
 select encode(sha256(convert_to((q-'pricing_as_of')::text,'UTF8')),'hex')
$$;

alter function preview_order_quote rename to internal_preview_042;
revoke all on function internal_preview_042 from public,anon,authenticated;
create function preview_order_quote(
  p_customer_id          UUID,
  p_items                JSONB DEFAULT '[]'::JSONB,
  p_order_id             UUID DEFAULT NULL,
  p_use_order_flat       BOOLEAN DEFAULT TRUE,
  p_order_discount_pct   NUMERIC DEFAULT 0,
  p_line_discounts       JSONB DEFAULT '[]'::JSONB,
  p_clear_order_discount BOOLEAN DEFAULT FALSE
)
returns jsonb language plpgsql security definer set search_path=public as $$
declare q jsonb;
begin
 q:=internal_preview_042(p_customer_id,p_items,p_order_id,p_use_order_flat,p_order_discount_pct,p_line_discounts,p_clear_order_discount);
 q:=q||jsonb_build_object('quote_version',quote_fingerprint(q));
 if get_my_role()='customer' and (select customer_show_discounts from app_settings) is not true then
   return q-'lines'-'order_discount_pct';
 end if;
 return q;
end $$;

create function approve_checkout(p_customer_id uuid,p_draft text,p_items jsonb,p_version text)
returns void language plpgsql security definer set search_path=public as $$
declare q jsonb;
begin
 q:=preview_order_quote(p_customer_id,p_items);
 if nullif(trim(p_draft),'') is null or p_version is distinct from q->>'quote_version'
 then raise exception 'QUOTE_CHANGED: refresh before confirming'; end if;
 insert into checkout_approvals values(auth.uid(),trim(p_draft),p_customer_id,p_version,now())
 on conflict(actor,draft) do update set fingerprint=excluded.fingerprint,approved_at=now()
 where checkout_approvals.dealer=excluded.dealer;
 if not found then raise exception 'Conflicting checkout dealer'; end if;
end $$;
revoke all on function preview_order_quote,approve_checkout from public,anon;
grant execute on function preview_order_quote,approve_checkout to authenticated;

create function check_accepted_quote() returns trigger language plpgsql security definer set search_path=public as $$
declare a checkout_approvals; o orders;
begin
 select * into strict o from orders where id=new.order_id;
 select * into a from checkout_approvals where actor=o.submitted_by_user_id and draft=o.local_draft_id for update;
 if found then
   if a.dealer<>o.customer_id or a.fingerprint is distinct from quote_fingerprint(new.snapshot_json)
   then raise exception 'QUOTE_CHANGED: review the updated order'; end if;
   delete from checkout_approvals where actor=a.actor and draft=a.draft;
 end if;
 return new;
end $$;
create trigger check_accepted_quote before insert on order_price_revisions
for each row when (new.revision_type='ACCEPTED') execute function check_accepted_quote();

-- Only grant readback on an identical route. Never renew SEND after crossing the boundary.
alter function issue_invoice rename to issue_invoice_040;
revoke all on function issue_invoice_040 from public,anon,authenticated;
create function issue_invoice(p_order uuid,p_revision int,p_mode text,p_version bigint)
returns jsonb language plpgsql security definer set search_path=public as $$
declare result jsonb;
begin
 result:=issue_invoice_040(p_order,p_revision,p_mode,p_version);
 if result->>'issuer'='TALLY' and result->>'state' in ('RECONCILE','REVIEW','READY')
 and exists(select from tally_config c join invoice_route_versions v on v.version=(result->>'config_version')::bigint
 where c.config_version=p_version and v.route=invoice_route_digest(c)) then
   result:=result||jsonb_build_object('config_version',p_version);
 end if;
 return result;
end $$;
revoke all on function issue_invoice from public,anon;
grant execute on function issue_invoice to authenticated;

create or replace function invoice_event(p_order uuid,p_action text,p_token uuid default null,p_data jsonb default null)
returns text language plpgsql security definer set search_path=public as $$
declare j invoice_jobs; cfg tally_config; expected jsonb; ref text; o jsonb;
begin
 if auth.uid() is null or not coalesce(is_active_user() and (is_admin() or is_accountant()),false)
 then raise exception 'Forbidden'; end if;
 perform 1 from orders where id=p_order for update;
 select * into strict j from invoice_jobs where order_id=p_order for update;
 select * into strict cfg from tally_config for share;
 if p_action='SEND' and j.issuer='TALLY' and j.state<>'CLAIMED' then raise exception 'Invalid send lease'; end if;
 if j.issuer<>'TALLY' or (cfg.config_version<>j.config_version and
   (p_action is distinct from 'READBACK' or not exists(
     select from invoice_route_versions v where v.version=j.config_version and v.route=invoice_route_digest(cfg)))) or cfg.company_name<>j.company
   or not cfg.is_enabled or cfg.issuer_mode<>'TALLY' or cfg.worker_mode_enabled or cfg.direct_client_tally_disabled
 then raise exception 'Issuer changed or unavailable'; end if;
 if p_action='SEND' then
   if j.state<>'CLAIMED' or j.claim is distinct from p_token or p_token is null or
      j.operator_id<>auth.uid() or j.expires_at<=clock_timestamp() then raise exception 'Invalid send lease'; end if;
   j.state:='RECONCILE';
 elsif p_action='READBACK' and j.state in ('RECONCILE','REVIEW','PDF_PENDING','READY') then
   -- Connectivity is not contradictory voucher evidence. Never erase an established state.
   if p_data ? 'error' then
     insert into invoice_events(job_id,claim,event) values(j.id,j.claim,'READBACK_UNAVAILABLE');
     return 'UNAVAILABLE';
   end if;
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

-- Invoker views require underlying SELECT. Migration 016 limits reads to active staff.
alter table discount_rate_history enable row level security;
grant select on discount_rate_history to authenticated;
create view discount_schedule with (security_invoker=true) as
 select d.*,case when effective_from>statement_timestamp() then 'Scheduled'
 when id=(select id from discount_rate_history h where h.variant_id=d.variant_id and h.effective_from<=statement_timestamp()
 order by effective_from desc,created_at desc,id desc limit 1) then 'Current' else 'Previous' end as rate_state
 from discount_rate_history d;
grant select on discount_schedule to authenticated;

-- Aggregate the already authorized history in one consistent snapshot.
create function complete_order_timeline(p_order uuid) returns jsonb
language sql stable security invoker set search_path=public as $$
 select coalesce(jsonb_agg(e order by event_time,source,event_id),'[]') from order_timeline(p_order) e
$$;
revoke all on function complete_order_timeline from public,anon;
grant execute on function complete_order_timeline to authenticated;

commit;
