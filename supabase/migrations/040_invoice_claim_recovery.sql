-- Keep the original order, fiscal date and financial snapshot. A settings
-- save can renew an expired, unsent claim only for equivalent routing.
begin;

create function invoice_route_digest(c tally_config) returns bytea
language sql stable set search_path=public as $$
 select sha256(convert_to((to_jsonb(c) - array['config_version','updated_at','updated_by'])::text,'UTF8'))
$$;
revoke all on function invoice_route_digest from public,anon,authenticated;

create table invoice_route_versions (
  version bigint primary key, route bytea not null
);
alter table invoice_route_versions enable row level security;
revoke all on invoice_route_versions from public,anon,authenticated;
insert into invoice_route_versions select config_version,invoice_route_digest(c) from tally_config c;

create function remember_invoice_route() returns trigger
language plpgsql security definer set search_path=public as $$
begin
 insert into invoice_route_versions values(new.config_version,invoice_route_digest(new));
 return new;
end $$;
revoke all on function remember_invoice_route from public,anon,authenticated;
create trigger remember_invoice_route after insert or update on tally_config
for each row execute function remember_invoice_route();

alter function issue_invoice(uuid,int,text,bigint) rename to reserve_invoice_037;
revoke all on function reserve_invoice_037 from public,anon,authenticated,service_role;

create function issue_invoice(p_order uuid,p_revision int,p_mode text,p_version bigint)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
 result jsonb; j invoice_jobs; cfg tally_config; buyer customers; frozen_guid text;
begin
 -- The original RPC checks the actor, locks the order and job and rotates
 -- an expired lease. Any exception here rolls all of those changes back.
 result := reserve_invoice_037(p_order,p_revision,p_mode,p_version);
 if result->>'issuer'<>'TALLY' or result->>'state'<>'CLAIMED' or result->>'token' is null
 then return result; end if;

 select * into strict j from invoice_jobs where order_id=p_order for update;
 select * into strict cfg from tally_config for share;
 if p_mode is distinct from 'TALLY' or p_version is distinct from cfg.config_version
    or j.company is distinct from cfg.company_name or cfg.issuer_mode<>'TALLY'
    or not cfg.is_enabled or cfg.worker_mode_enabled or cfg.direct_client_tally_disabled
    or not exists(select 1 from invoice_route_versions v where v.version=j.config_version
                  and v.route=invoice_route_digest(cfg))
 then raise exception 'Issuer changed. Reload or restore the original Tally configuration.'; end if;

 select * into strict buyer from customers where id=(j.snapshot#>>'{customer,id}')::uuid for share;
 frozen_guid := nullif(trim(j.snapshot#>>'{customer,tally_guid}'),'');
 if nullif(trim(buyer.tally_guid),'') is null
    or buyer.tally_ledger_name is distinct from j.snapshot#>>'{customer,tally_ledger_name}'
    or (frozen_guid is not null and frozen_guid<>trim(buyer.tally_guid))
 then raise exception 'Verify the original Tally buyer ledger GUID before invoicing'; end if;

 if j.config_version<>cfg.config_version or frozen_guid is null then
   if j.state<>'CLAIMED' or j.evidence is not null or j.pdf_sha256 is not null or j.number is not null
      or exists(select from invoice_events where job_id=j.id and event not in ('RESERVED','CLAIMED','CLAIM_REFRESH'))
   then raise exception 'Cannot refresh an invoice after send'; end if;
   insert into invoice_events(job_id,claim,event,detail)
    values(j.id,j.claim,'CLAIM_REFRESH',jsonb_build_object('from',j.config_version,
       'to',cfg.config_version,'mapped_missing_guid',frozen_guid is null));
   update invoice_jobs set config_version=cfg.config_version,
     snapshot=case when frozen_guid is null then
       jsonb_set(snapshot,'{customer,tally_guid}',to_jsonb(buyer.tally_guid)) else snapshot end
     where order_id=p_order returning * into j;
   perform set_config('app.trusted_order_write','1',true);
   perform set_config('app.invoice_transition','1',true);
   update orders set issuance_config_version=j.config_version where id=p_order;
   perform set_config('app.invoice_transition','0',true);
   perform set_config('app.trusted_order_write','0',true);
   result := (to_jsonb(j)-'claim') || jsonb_build_object('token',j.claim);
 end if;
 return result;
end $$;
revoke all on function issue_invoice from public,anon;
grant execute on function issue_invoice to authenticated;

-- Fence old clients holding an already-issued token from before this migration.
create function require_invoice_buyer_guid() returns trigger language plpgsql set search_path=public as $$
begin
 if old.state='CLAIMED' and new.state='RECONCILE'
    and nullif(trim(new.snapshot#>>'{customer,tally_guid}'),'') is null
 then raise exception 'Missing original buyer GUID. Verify mapping and renew the unsent claim.'; end if;
 return new;
end $$;
create trigger require_invoice_buyer_guid before update of state on invoice_jobs
for each row execute function require_invoice_buyer_guid();
commit;
