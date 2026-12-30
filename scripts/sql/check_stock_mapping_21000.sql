-- Read-only verification after migration 048. Both columns should be true.
select (select count(*)=1 from public.catalog_revision where singleton is true) as revision_present,
       (select lower(prosrc) ~ 'where[[:space:]]+singleton[[:space:]]+is[[:space:]]+true'
        from pg_proc where oid='public.catalog_bump()'::regprocedure) as update_scoped;
