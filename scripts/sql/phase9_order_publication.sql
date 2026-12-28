-- Staging deployment step for R02. Run with the publication owner's privileges.
begin;
do $$
begin
  if not exists (select from pg_publication where pubname='supabase_realtime'
    and pubinsert and pubupdate and pubdelete) then
    raise exception 'Check the Supabase Realtime publication and event types';
  end if;
  if not exists (select from pg_publication_tables where pubname='supabase_realtime'
    and schemaname='public' and tablename='orders') then
    alter publication supabase_realtime add table public.orders;
  end if;
end $$;
select pubname, schemaname, tablename from pg_publication_tables
where pubname='supabase_realtime' and schemaname='public' and tablename='orders';
commit;
