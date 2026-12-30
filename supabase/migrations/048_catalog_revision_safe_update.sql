-- Preserve the catalog preview lock and comply with Supabase safe updates.
begin;
create or replace function public.catalog_bump()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  update public.catalog_revision
     set revision = revision + 1
   where singleton is true;
  if not found then
    raise exception 'Catalog revision row is missing';
  end if;
  return null;
end $$;
commit;
