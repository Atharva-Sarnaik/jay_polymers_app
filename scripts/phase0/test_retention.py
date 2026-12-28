"""Run the offline retention inventory on synthetic records only."""
import sqlite3
from pathlib import Path

report = (Path(__file__).parents[1] / 'sql/phase9_local_review.sql').read_text()
db = sqlite3.connect(':memory:')
db.executescript("""
create table local_orders(id int, environment text, sync_state text,
 pending_sync int, owner_user_id text, remote_id text, payload_hash text, lease_owner text);
create table local_order_line_items(order_id int);
insert into local_orders values
(1,'local','CONFIRMED',0,'owner','remote','hash',null),
(2,'local','CONFIRMED',0,null,'remote','hash',null),
(3,'local','QUEUED',1,'owner',null,'hash',null),
(4,'local','NEEDS_REVIEW',1,null,null,null,null),
(5,'local','CONFIRMED',0,'owner','remote','hash','active'),
(6,'local','CONFIRMED',0,'owner','remote','hash',null);
insert into local_order_line_items values (1),(2),(3),(4),(5);
pragma query_only=on;
""")
rows = db.execute(report).fetchall()
assert sum(row[3] for row in rows if row[2]=='PROTECT') == 5, rows
assert sum(row[3] for row in rows if row[2]=='VERIFY_RECEIPT') == 1, rows
print('Protected pending, legacy, incomplete and leased drafts.')
