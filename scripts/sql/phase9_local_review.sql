-- SQLite only. Run against an offline backup, opened read-only.
-- Count only. No customer names, user IDs or payload data.
select environment, sync_state,
  case when sync_state='CONFIRMED' and pending_sync=0
       and nullif(trim(owner_user_id),'') is not null
       and nullif(trim(remote_id),'') is not null
       and nullif(trim(payload_hash),'') is not null
       and lease_owner is null
       and exists(select 1 from local_order_line_items l where l.order_id=o.id)
    then 'VERIFY_RECEIPT' else 'PROTECT' end as disposition,
  count(*) as records
from local_orders o
group by 1,2,3 order by 1,2,3;
