begin;
-- Opt in only on a NEW reservation. Older in-progress documents retain their
-- print protocol, including any previously uploaded but unpublished bytes.
create function reserve_invoice_day(p_order uuid,p_revision int,p_mode text,p_version bigint,p_details jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare existing boolean; job jsonb;
begin
 perform require_accounts();
 perform 1 from orders where id=p_order for update;
 existing:=exists(select from invoice_jobs where order_id=p_order);
 if p_mode='TALLY' then p_details:=p_details-'opening'-'credit'; end if;
 job:=issue_print_invoice(p_order,p_revision,p_mode,p_version,p_details);
 if not existing and job->>'issuer'='TALLY' then
   update invoice_jobs set snapshot=snapshot||'{"requires_day":true}'::jsonb
    where order_id=p_order returning jsonb_set(job,'{snapshot}',snapshot) into job;
 end if;
 if job->>'state'='PDF_PENDING' and job#>>'{snapshot,requires_day}'='true'
    and job#>'{snapshot,ledger_day}' is null then
   if not exists(select from tally_config c join invoice_route_versions v on v.version=(job->>'config_version')::bigint
       where c.config_version=p_version and v.route=invoice_route_digest(c))
   then raise exception 'Original Tally route required'; end if;
   job:=job||jsonb_build_object('config_version',p_version);
 end if;
 return job;
end $$;

-- Only confirmed original vouchers may acquire a balance statement.
-- No settlement, credit-limit or stock records are changed here.
create function freeze_invoice_day(p_order uuid,p_job uuid,p_version bigint,p_day jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare j invoice_jobs; cfg tally_config; d jsonb;
begin
 perform require_accounts();
 perform 1 from orders where id=p_order for update;
 select * into strict j from invoice_jobs where order_id=p_order and id=p_job for update;
 if j.issuer<>'TALLY' or j.state not in ('PDF_PENDING','READY')
    or j.snapshot->>'requires_day' is distinct from 'true' then raise exception 'Confirmed Tally original required'; end if;
 if j.snapshot ? 'ledger_day' then return j.snapshot->'ledger_day'; end if;
 select * into strict cfg from tally_config for share;
 if j.state<>'PDF_PENDING' or p_version is distinct from cfg.config_version or
    not exists(select from invoice_route_versions v where v.version=j.config_version and v.route=invoice_route_digest(cfg))
 then raise exception 'Original Tally route required'; end if;
 if (p_day->>'date'=to_char(j.issued_on,'YYYYMMDD')
    and p_day->>'company'=j.company and j.company=cfg.company_name
    and nullif(p_day->>'company_guid','') is not null
    and (nullif(trim(cfg.company_guid),'') is null or cfg.company_guid=p_day->>'company_guid')
    and p_day->>'ledger_guid'=j.snapshot#>>'{customer,tally_guid}'
    and p_day->>'voucher_guid'=j.evidence->>'guid'
    and p_day->'invoice'=j.evidence->'amount'
    and p_day->>'opening' ~ '^-?[0-9]{1,16}$' and p_day->>'closing' ~ '^-?[0-9]{1,16}$'
    and p_day->>'debit' ~ '^[0-9]{1,16}$' and p_day->>'credit' ~ '^[0-9]{1,16}$'
    and (p_day->>'debit')::bigint >= (j.evidence->>'amount')::bigint
    and (p_day->>'opening')::bigint+(p_day->>'debit')::bigint-(p_day->>'credit')::bigint=(p_day->>'closing')::bigint) is not true
 then raise exception 'Ledger day could not be verified'; end if;
 d:=jsonb_build_object('opening',(p_day->>'opening')::bigint,'debit',(p_day->>'debit')::bigint,
    'credit',(p_day->>'credit')::bigint,'closing',(p_day->>'closing')::bigint,
    'date',p_day->>'date','company_guid',p_day->>'company_guid','ledger_guid',p_day->>'ledger_guid',
    'voucher_guid',p_day->>'voucher_guid','captured_at',clock_timestamp());
 update invoice_jobs set snapshot=jsonb_set(snapshot,'{ledger_day}',d) where id=j.id;
 insert into invoice_events(job_id,event) values(j.id,'LEDGER_DAY_VERIFIED');
 return d;
end $$;
revoke all on function reserve_invoice_day,freeze_invoice_day from public,anon;
grant execute on function reserve_invoice_day,freeze_invoice_day to authenticated;
create function guard_invoice_day() returns trigger language plpgsql set search_path=public as $$
begin
 if (old.snapshot ? 'ledger_day' and old.snapshot->'ledger_day' is distinct from new.snapshot->'ledger_day')
    or (old.snapshot->>'requires_day'='true' and new.state='READY' and new.snapshot->'ledger_day' is null)
 then raise exception 'Verified invoice day required'; end if;
 return new;
end $$;
create trigger guard_invoice_day before update on invoice_jobs for each row execute function guard_invoice_day();
commit;
