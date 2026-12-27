-- Run on an authorized, isolated Supabase copy. Retain output privately.
-- Compare the migration history with files 001–011 and separately verify
-- whether the Auth dashboard has actually enabled the access token hook.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT current_database(), current_user, current_setting('server_version');
SELECT to_regclass('supabase_migrations.schema_migrations') AS history_table;
-- When present, also capture SELECT version FROM supabase_migrations.schema_migrations ORDER BY version.
SELECT schemaname, tablename, rowsecurity FROM pg_tables
 WHERE schemaname IN ('public','storage') ORDER BY 1,2;
SELECT table_schema, table_name, grantee, privilege_type
  FROM information_schema.table_privileges
 WHERE table_schema IN ('public','storage') ORDER BY 1,2,3,4;
SELECT routine_schema, routine_name, grantee, privilege_type
  FROM information_schema.routine_privileges WHERE routine_schema = 'public'
 ORDER BY 1,2,3,4;
SELECT schemaname, tablename, policyname, roles, cmd, qual, with_check
  FROM pg_policies WHERE schemaname IN ('public','storage') ORDER BY 1,2,3;
SELECT pubname, schemaname, tablename FROM pg_publication_tables ORDER BY 1,2,3;
SELECT b.id, b.public, count(o.id) AS objects
  FROM storage.buckets b LEFT JOIN storage.objects o ON o.bucket_id = b.id
 GROUP BY b.id, b.public ORDER BY b.id;
SELECT status, count(*) AS orders, count(invoice_number) AS invoice_ids,
       count(invoice_pdf_url) AS pdf_links, count(chit_pdf_url) AS chit_links,
       sum(paid_amount) AS recorded_payments FROM public.orders GROUP BY status;
SELECT count(*) AS lines, sum(qty) AS units FROM public.order_line_items;
SELECT is_enabled, company_name, sales_voucher_type, sales_ledger_name,
       cgst_ledger_name, sgst_ledger_name, igst_ledger_name, round_off_ledger_name
  FROM public.tally_config;
ROLLBACK;
