# Phase 9 operations and scale

Implementation on top of cfe246c, migration 040. See [acceptance criteria](REMEDIATION_TRACKER.md#phase-9). Local engineering evidence is separate from production acceptance.

## Operator guide

Open Operations Overview and select Review operations. A case shows a support ID, responsible team and next action. Copy the ID into the private incident record. For orders, open the history icon to inspect the order, invoice, settlement and fulfilment events together. Look up a known order with public.order_timeline(order_uuid) as an active admin or accountant. Never send raw worker responses, personal details or credentials with a case.

- If the queue stops changing, use Refresh. Check the last order on a second session. Reconnect and resume the app. Run [publication verification](scripts/sql/phase9_order_publication.sql) as the publication owner in staging. It adds public.orders only if absent. Do not remove other subscriptions.
- For expired claims, reconciliation, review or uncertain worker cases, halt posting and locate the original external transaction. Never infer a failed send from a missing response.
- For PDF_PENDING, resume publication of the original document. A completed invoice with a failed print requires reprint only. Reconcile a missing legacy file before linking any replacement.
- For provisional balances, verify a receipt or reversal against the original bill. No automatic settlement follows from an absent bill.

## Findings and implementation

| ID | Local implementation | Further acceptance |
| --- | --- | --- |
| R01 | History and queue use creation time and UUID. Customer caching pages by UUID before sorting. Credit checks stop if authoritative exposure is unavailable. | Compare scoped aggregates and representative lookup results under a low PostgREST cap in staging. |
| R02 | Migration 040 adds order publication where available. Queue subscriptions and resume trigger a fresh read. History and KPIs support resume and explicit refresh. | Disconnect two real clients and verify recovery after status changes. |
| R03 | accounting_queue_page joins representative and customer names in one authorized request per page. Server-side credit and transactional discounts. Removed duplicate image propagation already performed by migration 015. | Measure production-shaped latency and request counts. Set budgets after observing staging. |
| R04 | Append-only client permissions for order_activity. Restricted operation_cases and order_timeline combine records from migrations 037 and 038. | Trace a real test-company recovery through reprint and reversal. External and older records can lack an actor. Offline issues and authorization denials still need separate review. |
| R05 | BillingCommands owns issuance, publication, chit creation and discounts. AdminCommands owns direct table writes. The boundary test checks feature files for direct table mutations and billing calls. | Review other RPCs invoked by widgets and confirm parity on the signed build. |
| R11 | Queue errors have explicit recovery actions. Billing differentiates refresh, accounting review, PDF resumption and reprinting. | Exercise network loss and printer failures. Remaining admin paths need a full error-message review. |
| R12 | [Asset review](scripts/sql/phase9_asset_review.sql) and [local draft review](scripts/sql/phase9_local_review.sql) are read-only. | Agree retention periods and demonstrate restoration on a representative copy. No automated deletion is authorized. |

## Retention and verification

Run the asset report on a restored database with complete visibility. It considers only brand, series and product images. Treat each returned object ID as a review candidate. Verify encoded URLs, catalog history, pending uploads and offline replicas. Retain issued invoices, chits, receipts, unresolved attempts and business records. Run the local report on a read-only copy of the device database. PROTECT excludes the entry from cleanup. VERIFY_RECEIPT requires matching owner, remote order, line data and receipt before any later decision. Preserve all originals until backup and restoration are verified.

[Database checks](scripts/sql/phase9_checks.sql) are synthetic and belong only in the disposable test cluster. PGlite applied 001 through 040 both cleanly and with the pre-037 legacy fixture. SAFE-1 and sold.pdf survived. The tests checked 1,051 tied orders in seven-row pages, exposure of 12,974,595 paise, unauthorized access, event history, redaction and client write restrictions. The SQLite fixture protected five records and selected one for receipt review. The linked database was inspected read-only. A separate in-memory copy upgraded from 015 through 040 preserved the checked order, invoice, payment and line fields. The admin invoice access check succeeded for existing orders. request_invoice_document records authorization, which does not prove download or printing.

## Pricing imported items

An administrator opens the series, edits the item, enters a positive MRP and selects Save. Migration 039 keeps unpriced rows inactive. Migration 040 activates a nonarchived zero-price item on that save. A missing SKU can remain empty for an existing imported item. New products still require verified SKUs. Never enter a free-item reason as a placeholder for missing prices. The isolated test priced all unpriced items and rolled back the transaction.
