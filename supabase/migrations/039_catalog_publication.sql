begin;
alter table brands add column archived_at timestamptz;
alter table series add column archived_at timestamptz;
alter table variants add column archived_at timestamptz, add column free_reason text,
 add column free_approved_by uuid references auth.users, add column catalog_version bigint not null default 1;
-- Existing invalid prices are retained for reconciliation, never offered for sale.
update variants set is_active=false where mrp<=0 or mrp='NaN'::numeric;
alter table variants add constraint active_price check(not is_active or
 (archived_at is null and mrp<>'NaN'::numeric and (mrp>0 or
 (mrp=0 and nullif(trim(free_reason),'') is not null and free_approved_by is not null))));
create table catalog_revision(singleton boolean primary key default true check(singleton), revision bigint not null);
insert into catalog_revision values(true,1);
create table catalog_previews(
 id uuid primary key default gen_random_uuid(), actor uuid not null references auth.users,
 created_at timestamptz not null default now(), revision bigint not null,
 request jsonb not null, targets uuid[], summary jsonb not null, published_at timestamptz, affected int
);
create table catalog_audit(
 id bigint generated always as identity primary key, actor uuid, changed_at timestamptz not null default statement_timestamp(),
 entity text not null, entity_id uuid not null, previous jsonb, replacement jsonb, preview_id uuid references catalog_previews
);
alter table catalog_revision enable row level security;
alter table catalog_previews enable row level security;
alter table catalog_audit enable row level security;
revoke all on catalog_revision,catalog_previews,catalog_audit from public,anon,authenticated;
grant select on catalog_audit,catalog_previews to authenticated;
create policy catalog_review on catalog_previews for select to authenticated using(is_active_user() and (is_admin() or actor=auth.uid()));
create policy catalog_audit_read on catalog_audit for select to authenticated using(is_active_user() and (is_admin() or is_accountant()));
revoke delete on brands,series,variants from anon,authenticated;
revoke insert,update,delete on variants,variant_spec_attributes,discount_rate_history from anon,authenticated;
revoke execute on function apply_bulk_discount_rate,apply_bulk_gst_hsn from public,anon,authenticated,service_role;

-- All writers serialize against the revision used for preview. No API page limits.
create function catalog_bump() returns trigger language plpgsql security definer set search_path=public as $$
begin
 update catalog_revision set revision=revision+1;
 return null;
end $$;
create function catalog_log() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if tg_op='UPDATE' and to_jsonb(old)=to_jsonb(new) then return null; end if;
 insert into catalog_audit(actor,entity,entity_id,previous,replacement,preview_id)
 values(auth.uid(),tg_table_name,coalesce(new.id,old.id),to_jsonb(old),to_jsonb(new),
   nullif(current_setting('app.catalog_preview',true),'')::uuid);
 return null;
end $$;
do $$
declare t text;
begin
 foreach t in array array['brands','series','variants','variant_spec_attributes','discount_rate_history'] loop
  execute format('create trigger catalog_revision_write before insert or update or delete on %I for each statement execute function catalog_bump()',t);
  execute format('create trigger catalog_log_write after insert or update or delete on %I for each row execute function catalog_log()',t);
 end loop;
end $$;

create function protect_catalog() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if tg_op='DELETE' then raise exception 'Archive catalog products instead'; end if;
 if tg_op='UPDATE' and old.archived_at is not null and new.archived_at is distinct from old.archived_at
 then raise exception 'Archived identity is immutable'; end if;
 if new.archived_at is not null and (tg_op='INSERT' or old.archived_at is null)
   and current_setting('app.catalog_archive',true) is distinct from '1'
 then raise exception 'Use archive_catalog'; end if;
 if tg_table_name='series' and new.archived_at is null then
   if not exists(select from brands where id=new.brand_id and archived_at is null) then raise exception 'Inactive brand'; end if;
 elsif tg_table_name='variants' then
   if tg_op='UPDATE' then
     if old.sku is not null and old.sku is distinct from new.sku then raise exception 'Verified SKU cannot change'; end if;
     new.catalog_version:=old.catalog_version+1;
   end if;
   if new.is_active and not exists(select from series s join brands b on b.id=s.brand_id
     where s.id=new.series_id and b.archived_at is null and s.archived_at is null)
   then raise exception 'Inactive series'; end if;
 end if;
 return new;
end $$;
create trigger protect_brands before insert or update or delete on brands for each row execute function protect_catalog();
create trigger protect_series before insert or update or delete on series for each row execute function protect_catalog();
create trigger protect_variants before insert or update or delete on variants for each row execute function protect_catalog();

create function archive_catalog(p_table text,p_ids uuid[]) returns int language plpgsql security definer set search_path=public as $$
declare n int; series_ids uuid[];
begin
 perform require_accounts();
 if p_table not in ('brands','series','variants') or p_table is null or coalesce(cardinality(p_ids),0)=0
 then raise exception 'Invalid archive target'; end if;
 perform 1 from catalog_revision for update;
 perform set_config('app.catalog_archive','1',true);
 if p_table='brands' then
   update brands set archived_at=now() where id=any(p_ids) and archived_at is null;
   get diagnostics n=row_count;
   select array_agg(id) into series_ids from series where brand_id=any(p_ids);
 else series_ids:=p_ids; end if;
 if p_table<>'variants' then
   update series set archived_at=now() where id=any(series_ids) and archived_at is null;
   if p_table='series' then get diagnostics n=row_count; end if;
   update variants set is_active=false,archived_at=now() where series_id=any(series_ids) and archived_at is null;
 else
   update variants set is_active=false,archived_at=now() where id=any(p_ids) and archived_at is null;
   get diagnostics n=row_count;
 end if;
 if n<>cardinality(p_ids) then raise exception 'Archive selection changed'; end if;
 perform set_config('app.catalog_archive','0',true);
 return n;
end $$;

create function save_catalog_variant(p_id uuid,p_version bigint,p_data jsonb,p_specs jsonb)
returns uuid language plpgsql security definer set search_path=public as $$
declare
 v variants; item uuid; sku_value text:=nullif(trim(p_data->>'sku'),'');
 reason text:=nullif(trim(p_data->>'free_reason'),''); price numeric:=(p_data->>'mrp')::numeric;
begin
 perform require_accounts();
 perform 1 from catalog_revision for update;
 if nullif(trim(p_data->>'name'),'') is null or sku_value is null or price is null or price<0 or price='NaN'::numeric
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
   update variants set name=trim(p_data->>'name'),mrp=price,sku=sku_value,std_pkg_qty=(p_data->>'std_pkg_qty')::int,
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

create function catalog_scope(p_scope jsonb) returns uuid[] language sql stable set search_path=public as $$
 select coalesce(array_agg(v.id order by v.id),'{}') from variants v join series s on v.series_id=s.id
 join brands b on b.id=s.brand_id where v.is_active and s.archived_at is null and b.archived_at is null
 and (p_scope->>'brand_id' is null or s.brand_id=(p_scope->>'brand_id')::uuid)
 and (p_scope->>'series_id' is null or s.id=(p_scope->>'series_id')::uuid)
 and (p_scope->>'variant_id' is null or v.id=(p_scope->>'variant_id')::uuid)
 and (coalesce(p_scope->>'category','All')='All' or s.category=p_scope->>'category')
$$;
revoke all on function catalog_scope from public,anon,authenticated;
create function catalog_count(p_scope jsonb) returns int language plpgsql security definer set search_path=public as $$
begin perform require_accounts(); return cardinality(catalog_scope(p_scope)); end $$;


create index catalog_brand_name on brands(lower(trim(name)));
create index catalog_series_name on series(brand_id,lower(trim(name)));
create index catalog_specs_variant on variant_spec_attributes(variant_id);

-- Run the same resolver during review and publication. Never guess an existing SKU
-- from a name. Blank optional values preserve existing settings on reimport.
create function catalog_import_rows(p_rows jsonb,p_publish boolean)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
 r jsonb; bid uuid; sid uuid; vid uuid; v variants;
 brand_name text; series_name text; product text; code text; unit_name text;
 size_value text; prior_size text; price numeric; gst numeric; pkg int; box int; hsn text;
 disposition text; result jsonb:='[]'; default_gst numeric;
begin
 if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)=0
   or jsonb_array_length(p_rows)<>(select count(distinct lower(trim(x->>'sku'))) from jsonb_array_elements(p_rows) x)
 then raise exception 'Empty batch or duplicate SKU'; end if;
 select default_gst_rate_pct into strict default_gst from app_settings;
 for r in select * from jsonb_array_elements(p_rows) loop
   brand_name:=nullif(trim(r->>'brand'),''); series_name:=nullif(trim(r->>'series'),'');
   product:=nullif(trim(r->>'name'),''); code:=nullif(trim(r->>'sku'),'');
   unit_name:=nullif(trim(r->>'unit'),''); size_value:=nullif(trim(r->>'size'),'');
   if brand_name is null or brand_name ~* '^(generic|unspecified|unknown)([^a-z]|$)' or series_name is null
      or code is null or product is null or unit_name is null or coalesce((r->>'row')::int,0)<2
      or coalesce(r->'errors','[]')<>'[]' or coalesce(r->>'mrp','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
      or (r->>'mrp')::numeric<=0 or (r->'raw' ? 'brand' and trim(r#>>'{raw,brand}') is distinct from brand_name)
   then raise exception 'Invalid catalog row %',r->>'row'; end if;
   price:=(r->>'mrp')::numeric;
   if (select count(*) from brands where lower(trim(name))=lower(brand_name))>1
   then raise exception 'Ambiguous brand at row %',r->>'row'; end if;
   bid:=(select id from brands where lower(trim(name))=lower(brand_name));
   if (select count(*) from series where brand_id=bid and lower(trim(name))=lower(series_name))>1
   then raise exception 'Ambiguous series at row %',r->>'row'; end if;
   sid:=(select id from series where brand_id=bid and lower(trim(name))=lower(series_name));
   if exists(select from brands where id=bid and archived_at is not null)
      or exists(select from series where id=sid and archived_at is not null)
   then raise exception 'Retired hierarchy at row %',r->>'row'; end if;
   select * into v from variants where lower(trim(sku))=lower(code);
   if v.id is not null and (v.series_id is distinct from sid or not v.is_active or v.archived_at is not null
      or lower(trim(v.tally_unit))<>lower(unit_name))
   then raise exception 'SKU % has a different series, unit or retired identity',code; end if;
   if v.id is null and exists(select from variants where series_id=sid and nullif(trim(sku),'') is null
      and lower(trim(name))=lower(product)) then raise exception 'Assign a verified SKU to existing product % first',product; end if;
   pkg:=coalesce(nullif(r->>'std_pkg_qty','')::int,v.std_pkg_qty,1);
   box:=coalesce(nullif(r->>'box_pkg_qty','')::int,v.box_pkg_qty,1);
   gst:=coalesce(nullif(r->>'gst_rate_pct','')::numeric,v.gst_rate_pct,default_gst);
   hsn:=coalesce(nullif(trim(r->>'hsn_code'),''),v.hsn_code);
   if pkg<=0 or box<=0 or gst not between 0 and 28 or gst<>round(gst,2)
   then raise exception 'Invalid packaging or tax at row %',r->>'row'; end if;
   prior_size:=(select value from variant_spec_attributes where variant_id=v.id and lower(trim(key))='size');
   disposition:=case when v.id is null then 'ADD'
      when (v.name,v.mrp,v.std_pkg_qty,v.box_pkg_qty,v.hsn_code,v.gst_rate_pct,prior_size)
        is distinct from (product,price,pkg,box,hsn,gst,coalesce(size_value,prior_size)) then 'UPDATE'
      else 'UNCHANGED' end;
   result:=result||jsonb_build_array(jsonb_build_object('row',r->'row','action',disposition,
     'old_mrp',v.mrp,'id',v.id,'gst',gst,'pkg',pkg,'box',box));
   if not p_publish or disposition='UNCHANGED' then continue; end if;
   if bid is null then insert into brands(name) values(brand_name) returning id into bid; end if;
   if sid is null then insert into series(brand_id,name) values(bid,series_name) returning id into sid; end if;
   if v.id is null then
     insert into variants(series_id,sku,name,mrp,std_pkg_qty,box_pkg_qty,hsn_code,gst_rate_pct,tally_unit)
     values(sid,code,product,price,pkg,box,hsn,gst,unit_name) returning id into vid;
   else
     vid:=v.id;
     update variants set name=product,mrp=price,std_pkg_qty=pkg,box_pkg_qty=box,hsn_code=hsn,gst_rate_pct=gst,
       free_reason=null,free_approved_by=null where id=vid;
   end if;
   if size_value is not null and prior_size is distinct from size_value then
     update variant_spec_attributes set value=size_value where variant_id=vid and lower(trim(key))='size';
     if not found then insert into variant_spec_attributes(variant_id,key,value) values(vid,'Size',size_value); end if;
   end if;
 end loop;
 return result;
end $$;
revoke all on function catalog_import_rows from public,anon,authenticated,service_role;

create function preview_catalog(p_request jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare kind text:=p_request->>'kind'; scope jsonb:=p_request->'scope'; rev bigint;
 ids uuid[]; token uuid; summary jsonb; rate numeric; gst numeric; hsn text;
begin
 perform require_accounts();
 select revision into strict rev from catalog_revision for share;
 if kind='import' then
   if not is_admin() or nullif(trim(p_request->>'file'),'') is null then raise exception 'Admin and source required'; end if;
   summary:=jsonb_build_object('changes',catalog_import_rows(p_request->'rows',false));
 elsif kind in ('discount','tax') then
   if jsonb_typeof(scope) is distinct from 'object' or scope-array['brand_id','series_id','variant_id','category']<>'{}'
     or scope='{}' then raise exception 'Explicit catalog scope required'; end if;
   ids:=catalog_scope(scope);
   if cardinality(ids)=0 then raise exception 'No active variants in selection'; end if;
   if kind='discount' then
     rate:=(p_request->>'rate')::numeric;
     if rate is null or rate not between 0 and 100 or rate<>round(rate,2) then raise exception 'Invalid rate'; end if;
   else
     gst:=(p_request->>'gst')::numeric; hsn:=nullif(trim(p_request->>'hsn'),'');
     if (gst is null and hsn is null) or gst not between 0 and 28 or gst<>round(gst,2)
     then raise exception 'Invalid GST or HSN'; end if;
   end if;
   summary:=jsonb_build_object('count',cardinality(ids));
 else raise exception 'Unknown change type'; end if;
 insert into catalog_previews(actor,revision,request,targets,summary)
 values(auth.uid(),rev,p_request,ids,summary) returning id into token;
 return summary||jsonb_build_object('token',token,'revision',rev);
end $$;

create function publish_catalog(p_token uuid,p_request jsonb) returns int
language plpgsql security definer set search_path=public as $$
declare plan catalog_previews; rev bigint; n int; effective timestamptz; changes jsonb;
begin
 perform require_accounts();
 select * into strict plan from catalog_previews where id=p_token and actor=auth.uid() for update;
 if plan.request is distinct from p_request then raise exception 'Changed selection, preview again'; end if;
 if plan.published_at is not null then return plan.affected; end if;
 select revision into strict rev from catalog_revision for update;
 if plan.revision<>rev then raise exception 'Stale catalog preview'; end if;
 perform set_config('app.catalog_preview',p_token::text,true);
 if p_request->>'kind'='import' then
   if not is_admin() then raise exception 'Admin required'; end if;
   changes:=catalog_import_rows(p_request->'rows',true);
   if changes is distinct from plan.summary->'changes' then raise exception 'Changed import plan'; end if;
   select count(*) into n from jsonb_array_elements(changes) x where x->>'action'<>'UNCHANGED';
 else
   if plan.targets is distinct from catalog_scope(p_request->'scope') then raise exception 'Stale target set'; end if;
   if p_request->>'kind'='discount' then
     effective:=clock_timestamp();
     insert into discount_rate_history(variant_id,rate_pct,effective_from,set_by)
       select id,(p_request->>'rate')::numeric,effective,auth.uid() from unnest(plan.targets) id;
     get diagnostics n=row_count;
   else
     update variants set gst_rate_pct=coalesce((p_request->>'gst')::numeric,gst_rate_pct),
       hsn_code=coalesce(nullif(trim(p_request->>'hsn'),''),hsn_code) where id=any(plan.targets);
     get diagnostics n=row_count;
   end if;
   if n<>cardinality(plan.targets) then raise exception 'Target count changed'; end if;
 end if;
 update catalog_previews set affected=n,published_at=clock_timestamp() where id=p_token;
 perform set_config('app.catalog_preview','',true);
 return n;
end $$;

create function search_catalog(p_query text,p_page int default 0) returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare term text:=lower(trim(p_query));
begin
 if not is_active_user() or auth.uid() is null or term is null or term='' or p_page<0 or p_page is null
 then raise exception 'Invalid search'; end if;
 return coalesce((select jsonb_agg(x.item order by x.brand,x.series_name,x.product,x.id) from (
   select lower(b.name) brand,lower(s.name) series_name,lower(v.name) product,v.id,
     jsonb_build_object('id',v.id,'name',v.name,'series_id',v.series_id,'sku',v.sku,'mrp',v.mrp,
       'created_at',v.created_at,'image_url',v.image_url,'gst_rate_pct',v.gst_rate_pct,
       'std_pkg_qty',v.std_pkg_qty,'box_pkg_qty',v.box_pkg_qty,'hsn_code',v.hsn_code,'tally_unit',v.tally_unit,
       'series',jsonb_build_object('hero_image_url',s.hero_image_url,'name',s.name,'brands',jsonb_build_object('name',b.name)),
       'current_discount_rate',d.current_discount_rate,
       'variant_spec_attributes',(select jsonb_agg(jsonb_build_object('id',a.id,'variant_id',a.variant_id,
          'key',a.key,'value',a.value,'sort_order',a.sort_order) order by a.sort_order,a.id)
          from variant_spec_attributes a where a.variant_id=v.id)) item
    from variants v join series s on s.id=v.series_id join brands b on b.id=s.brand_id
    join variants_with_current_discount d on d.id=v.id
    where v.is_active and s.archived_at is null and b.archived_at is null and
      (strpos(lower(concat_ws(' ',b.name,s.name,v.sku,v.name)),term)>0
       or exists(select from variant_spec_attributes a where a.variant_id=v.id and strpos(lower(a.key||' '||a.value),term)>0))
    order by lower(b.name),lower(s.name),lower(v.name),v.id limit 51 offset p_page::bigint*50
 ) x),'[]');
end $$;
revoke all on function preview_catalog,publish_catalog,archive_catalog,save_catalog_variant,catalog_count,search_catalog from public,anon;
grant execute on function preview_catalog,publish_catalog,archive_catalog,save_catalog_variant,catalog_count,search_catalog to authenticated;
CREATE OR REPLACE VIEW variants_with_current_discount AS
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
  END AS current_discount_rate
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
 -- Preserve a coherent catalog through quote validation and order acceptance.
 perform 1 from catalog_revision for share;
 result:=submit_order_with_quote(p_customer_id,p_items,p_local_draft_id,p_notes,p_client_created_at,
    p_expected_payable_paise,p_expected_taxable_paise,p_expected_total_tax_paise,
    p_expected_round_off_paise,p_expected_tax_regime);
 select case when bool_or(stock_notice='SHORT') then 'SHORT'
    when bool_or(stock_notice is not null) then 'UNKNOWN' end into warning
 from order_line_items where order_id=(result->>'order_id')::uuid;
 return result||jsonb_build_object('stock_notice',warning);
end $$;

commit;
