-- Single read-only statement. Use a consistent, authorized copy with full
-- visibility. Restrict results to the reviewer. No names, links or tokens.
WITH review AS (
  SELECT o.id, o.status, o.invoice_number, o.tally_voucher_number,
         o.local_draft_id, o.tally_sync_status, o.invoice_pdf_url,
         o.tally_master_id, o.tally_voucher_guid,
         (SELECT count(*) FROM order_line_items l WHERE l.order_id = o.id) AS line_count,
         count(*) OVER (PARTITION BY local_draft_id) AS drafts,
         count(*) OVER (PARTITION BY lower(trim(invoice_number))) AS invoices,
         count(*) OVER (PARTITION BY lower(trim(tally_voucher_number))) AS vouchers
    FROM orders o
), cases AS (
  SELECT id, 'EMPTY_ORDER' AS reason FROM review WHERE line_count = 0
  UNION ALL
  SELECT id, 'REPEATED_DRAFT' FROM review
    WHERE drafts > 1 AND trim(local_draft_id) <> ''
  UNION ALL
  SELECT id, 'REPEATED_INVOICE' FROM review
    WHERE invoices > 1 AND trim(invoice_number) <> ''
  UNION ALL
  SELECT id, 'REPEATED_VOUCHER' FROM review
    WHERE vouchers > 1 AND trim(tally_voucher_number) <> ''
  UNION ALL
  SELECT id, 'CHECK_POST' FROM review
    WHERE tally_sync_status = 'FAILED' OR (tally_sync_status = 'POSTED' AND (
      coalesce(trim(tally_voucher_number), '') = '' OR
      upper(trim(tally_voucher_number)) LIKE 'TALLY-%' OR
      (coalesce(trim(tally_master_id), '') = '' AND
       coalesce(trim(tally_voucher_guid), '') = '')))
  UNION ALL
  SELECT id, 'CHECK_INVOICE' FROM review
    WHERE (status IN ('INVOICED', 'SENT_TO_CUSTOMER') OR tally_sync_status = 'POSTED') AND (
      coalesce(trim(invoice_number), '') = '' OR coalesce(trim(invoice_pdf_url), '') = '')
)
SELECT r.id, r.status, r.line_count, c.reason
  FROM cases c JOIN review r ON r.id = c.id
 ORDER BY r.id, c.reason;
