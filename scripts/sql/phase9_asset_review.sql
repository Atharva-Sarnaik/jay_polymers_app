-- Run as a full-visibility operator on a restored copy. Never deletes objects.
-- Return opaque IDs only. Unknown encodings or references require manual review.
begin read only;
set local row_security = off;
with refs as (
  select logo_url as url from public.brands
  union all select hero_image_url from public.series
  union all select image_url from public.variants
), paths as (
  select distinct split_part(split_part(trim(url),'?',1),'#',1) as path
  from refs where nullif(trim(url),'') is not null
)
select o.bucket_id, o.id as object_id, 'REVIEW_REFERENCE' as action
from storage.objects o
where o.bucket_id in ('brand-logos','series-images','product-images')
  and o.name ~ '^[A-Za-z0-9_./-]+$'
  and not exists (
    select from paths p
    where p.path = o.name or p.path = o.bucket_id || '/' || o.name
      or right(p.path, length(o.name) + 1) = '/' || o.name
  )
  
order by o.bucket_id, o.id;
rollback;

