begin;
-- Private, per-GSTIN payment instructions. Never place bank data in public app settings.
create table invoice_print_profiles(
 gstin text primary key, details jsonb not null, changed_by uuid not null,
 changed_at timestamptz not null default now()
);
alter table invoice_print_profiles enable row level security;
revoke all on invoice_print_profiles from public, anon, authenticated;

create function invoice_print_profile(p_gstin text,p_save jsonb default null,p_expected jsonb default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare current_data jsonb; seller text;
begin
 if not coalesce(is_active_user() and is_admin(),false) then raise exception 'Admin required'; end if;
 select upper(trim(seller_gstin)) into strict seller from app_settings for update;
 if nullif(seller,'') is null or seller is distinct from upper(trim(p_gstin)) then raise exception 'Save seller GSTIN first'; end if;
 select details into current_data from invoice_print_profiles where gstin=seller;
 current_data:=coalesce(current_data,'{}');
 if p_save is null then return current_data; end if;
 if p_expected is distinct from current_data then raise exception 'Refresh payment details'; end if;
 if jsonb_typeof(p_save)<>'object' or exists(select from jsonb_each(p_save)
   where key not in ('udyam','holder','bank','account','branch','ifsc','upi')
     or jsonb_typeof(value)<>'string' or length(value#>>'{}')>90)
   or (coalesce(p_save->>'upi','')<>'' and (p_save->>'upi' !~ '^[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+$'
       or nullif(trim(p_save->>'holder'),'') is null))
 then raise exception 'Invalid payment profile'; end if;
 insert into invoice_print_profiles values(seller,p_save,auth.uid(),now())
 on conflict(gstin) do update set details=excluded.details,changed_by=excluded.changed_by,changed_at=excluded.changed_at;
 return p_save;
end $$;

-- Serialize on the same order as issue_invoice. Never rewrite an existing job on retry.
create function issue_print_invoice(p_order uuid,p_revision int,p_mode text,p_version bigint,p_details jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare job jsonb; existing boolean; profile jsonb;
begin
 perform require_accounts();
 perform 1 from orders where id=p_order for update;
 existing:=exists(select from invoice_jobs where order_id=p_order);
 job:=issue_invoice(p_order,p_revision,p_mode,p_version);
 if existing then return job; end if;
 if jsonb_typeof(p_details) is distinct from 'object' or exists(select from jsonb_each_text(p_details)
   where key not in ('shipName','shipAddress','shipGstin','shipState','delivery','payment','reference','other',
     'po','poDate','dispatch','deliveryDate','through','destination','terms','remarks','opening','credit')
   or jsonb_typeof(p_details->key)<>'string' or length(value)>case when key in ('shipAddress','remarks','terms') then 180 else 70 end
   or (key='opening' and value !~ '^-?[0-9]{1,11}([.][0-9]{1,2})?$')
   or (key='credit' and value !~ '^[0-9]{1,11}([.][0-9]{1,2})?$'))
 then raise exception 'Invalid invoice print details'; end if;
 select details into profile from invoice_print_profiles where gstin=upper(trim(job#>>'{snapshot,settings,seller_gstin}'));
 update invoice_jobs set snapshot=snapshot||jsonb_build_object('print',coalesce(profile,'{}')||p_details)
 where order_id=p_order returning jsonb_set(job,'{snapshot}',snapshot) into job;
 return job;
end $$;
revoke all on function invoice_print_profile,issue_print_invoice from public,anon;
grant execute on function invoice_print_profile,issue_print_invoice to authenticated;
commit;
