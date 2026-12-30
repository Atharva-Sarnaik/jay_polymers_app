begin;
-- Batch only previously unlinked, unchanged rows. Never overwrite a manual link.
create function public.match_tally_stock_batch(
 p_matches jsonb, p_expected_config_version bigint, p_expected_company_name text
) returns integer language plpgsql security definer set search_path=public as $$
declare cfg tally_config; affected integer;
begin
 perform require_accounts();
 if jsonb_typeof(p_matches) is distinct from 'array' or jsonb_array_length(p_matches) not between 1 and 100
 then raise exception 'Invalid stock mapping batch'; end if;
 select * into strict cfg from tally_config for share;
 if cfg.is_enabled is not true or cfg.issuer_mode is distinct from 'TALLY'
    or cfg.config_version is distinct from p_expected_config_version
    or nullif(trim(cfg.company_name),'') is null or trim(cfg.company_name) is distinct from trim(p_expected_company_name)
 then raise exception 'Tally configuration changed'; end if;

 -- Serialize competing catalog writers before checking identity and ownership.
 perform 1 from catalog_revision for update;
 with candidates as (
   select *, count(*) over(partition by id) as id_count,
     count(*) over(partition by lower(trim(guid))) as guid_count,
     count(*) over(partition by lower(trim(item))) as item_count
   from jsonb_to_recordset(p_matches) as m(id uuid,version bigint,item text,guid text,unit text,hsn text)
 ), names as (
   select lower(regexp_replace(trim(name),'[[:space:]]+',' ','g')) as k,count(*) as n
   from variants where is_active group by 1
 )
 update variants v set tally_stock_item_name=trim(m.item),tally_guid=trim(m.guid)
 from candidates m join names on names.k=lower(regexp_replace(trim(m.item),'[[:space:]]+',' ','g')) and names.n=1
 where v.id=m.id and v.catalog_version=m.version and v.is_active and v.archived_at is null
   and m.id_count=1 and m.guid_count=1 and m.item_count=1
   and nullif(trim(v.tally_stock_item_name),'') is null
   and nullif(trim(m.guid),'') is not null and nullif(trim(m.item),'') is not null
   and (nullif(trim(v.tally_guid),'') is null or lower(trim(v.tally_guid))=lower(trim(m.guid)))
   and lower(regexp_replace(trim(v.name),'[[:space:]]+',' ','g'))=names.k
   and nullif(trim(m.unit),'') is not null and lower(trim(v.tally_unit))=lower(trim(m.unit))
   and (nullif(trim(m.hsn),'') is null or nullif(trim(v.hsn_code),'') is null or trim(m.hsn)=trim(v.hsn_code))
   and not exists(select from variants other where other.id<>v.id and lower(trim(other.tally_guid))=lower(trim(m.guid)))
   and not exists(select from variants other where lower(trim(other.tally_stock_item_name))=lower(trim(m.item)));
 get diagnostics affected=row_count;
 return affected;
end $$;
revoke all on function public.match_tally_stock_batch(jsonb,bigint,text) from public,anon;
grant execute on function public.match_tally_stock_batch(jsonb,bigint,text) to authenticated;
grant execute on function public.map_variant_tally_stock_item(uuid,text,bigint,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
