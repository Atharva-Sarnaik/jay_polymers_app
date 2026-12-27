# Jay Polymers · Application and Tally audit

**Review date** 26 December 2026  ·  **Baseline** `008313d` on `main` plus the existing local working tree  ·  **Scope** Windows and Android Flutter app, Supabase backend, TallyPrime integration and supporting data tools

**Recommendation — hold client rollout of automated billing and payment reconciliation.** The app can mark a bill paid on a parseable XML error response, request two vouchers for one order, and report a header-only order as synced. The checked-in policies also leave gaps in staff approval and invoice isolation. The tests show what the client application does with controlled inputs. They do not establish that any live record was affected.

## What matters first

| Decision | Evidence | Why it matters |
| --- | --- | --- |
| Pause payment sync until reconciliation is reliable | B01, B08, T01–T04 | A false paid status hides debt from both future sync and credit checks. Verify posted invoices and receipts against the correct Tally company before relying on app balances. |
| Treat Tally as the sole invoice issuer when single-invoice mode is enabled | B05–B08, B10–B11 | A delay loading settings can switch issuers. Two requests can race. A timeout can leave an external voucher without a local confirmation. Verify the existing voucher before any retry. |
| Verify access controls before opening the portal | B02–B04, A01–A07 | UI approval and order visibility do not ensure database or PDF access follows the same rules. |
| Preserve incomplete orders and local drafts | B09, O01–O04, C01 | A header without lines may be an interrupted submission. The local device may have the only complete copy. Avoid the destructive cleanup and reimport scripts. |
| Reconcile prices before importing | F01–F07, C02–C07 | Tax rules and product identities vary by path. Confirm the authoritative SKU and price file before accepting bulk changes. |

The single-issuer assumption comes from the [admin handover guide](ADMIN_HANDOVER_GUIDE.md#L53). Draft approval, warehouse handling, credit terms, tax treatment, partial receipts and returns still require the client’s business rules. This is an engineering review of the implementation, with no opinion on statutory GST compliance.

## Coverage and evidence

- Inventoried 290 tracked files including 66 handwritten Dart library files (14,849 lines), generated Drift code, 3 existing test files, 11 migrations, 2 Edge Functions, platform and CI configuration, maintenance scripts and handover notes.
- Parsed 21 CSVs containing 15,732 rows across overlapping exports. Inspected workbook structure and the catalog conversion paths. Prices in individual screenshots and workbook cells were not independently reconciled with supplier originals. Generated files, build output and binary assets were not manually reviewed line by line.
- Used Flutter 3.50.4 and Dart 3.14.4 with the locally resolved dependencies. All **19 existing tests passed**. Flutter analysis exited successfully with **61 informational findings** under the CI-style nonfatal setting. PDF generation emitted font warnings.
- Ran **12 additional diagnostic checks** using synthetic HTTP responses, Flutter widgets, a fresh Riverpod container, mock preferences, in-memory SQLite and local CSVs. [Inputs, outputs and runnable diagnostic source](AUDIT_CHECKS.md) are separate from the app tests. A passing diagnostic means it reproduced the observed behavior.
- Parsed Python scripts and platform XML and ran `node --check scripts/upload_catalog.js`. Did not execute any maintenance jobs. No live Tally company, production Supabase, real accounts or client invoice data were queried or changed. The review covered the checked-in migrations and Edge Functions by inspection only. No Android or Windows release build or physical-device test was performed.
- The checkout already had changes in analysis options, the dependency lockfile and three generated Windows plugin files. The findings reflect this working copy. These files were left in place.

## How to read the register

There are **85 findings**. **P0** marks 11 release blockers. **P1** marks 42 high-impact defects or risks. **P2** marks 32 other correctness, usability or operational gaps. Severity is my assessment of potential business impact. Some findings share a root cause.

**Mock** means a controlled local check reproduced the cited behavior or part of the failure chain. **SQL** means the checked-in migrations define the behavior, subject to actual deployment and grants. **Code** means a directly traceable path or missing control. **Data** describes repository files only. **Check** depends on configuration, volume or external-system behavior. Source links point to the reviewed files and starting lines.

| Area | P0 | P1 | P2 | Total |
| --- | ---: | ---: | ---: | ---: |
| [Release blockers](#release-blockers) | 11 | 0 | 0 | 11 |
| [Tally, receivables and stock](#tally-receivables-and-stock) | 0 | 11 | 3 | 14 |
| [Invoices, discounts and credit](#invoices-discounts-and-credit) | 0 | 11 | 4 | 15 |
| [Order capture and offline recovery](#order-capture-and-offline-recovery) | 0 | 5 | 4 | 9 |
| [Roles, settings and account lifecycle](#roles-settings-and-account-lifecycle) | 0 | 5 | 8 | 13 |
| [Catalog data and maintenance](#catalog-data-and-maintenance) | 0 | 6 | 5 | 11 |
| [Architecture, operations and delivery](#architecture-operations-and-delivery) | 0 | 4 | 8 | 12 |
| **Total** | **11** | **42** | **32** | **85** |

## Release blockers

### B01 · Missing bills become payments

**P0** · Mock · [tally_client.dart:810](jay_polymers_app/lib/core/tally/tally_client.dart#L810) · [tally_payment_sync.dart:53](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L53) · [tally_payment_sync.dart:85](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L85) · [credit_limit_helper.dart:23](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L23)

An HTTP 200 XML error with no bill nodes produced a PAID update for ₹118. Missing or unreadable balances also become zero. The sync excludes paid rows on later runs, so an error can persist and release credit.

**Acceptance check** — On an error, partial report or uncertain match, leave balances unchanged and flag the invoice for reconciliation. Require positive settlement evidence.

### B02 · Staff approval does not control database access

**P0** · SQL · [SQL 005:103](supabase/migrations/005_schema_sync_and_security.sql#L103) · [SQL 005:133](supabase/migrations/005_schema_sync_and_security.sql#L133) · [SQL 002:23](supabase/migrations/002_rls_policies.sql#L23) · [SQL 002:168](supabase/migrations/002_rls_policies.sql#L168) · [approval_provider.dart:14](jay_polymers_app/lib/core/auth/approval_provider.dart#L14)

The signup trigger accepts requested employee and accountant roles from [user-supplied metadata](https://supabase.com/docs/guides/database/postgres/row-level-security). The token hook issues the role without checking is_active. Most policies trust that role. A pending or deactivated staff profile can still satisfy staff policies. The two Edge Functions do check active status, but direct database operations use different rules.

**Acceptance check** — Only trusted staff provisioning may grant staff roles. Pending and deactivated users must have no business access, including with an older session. Test every role in an isolated database.

### B03 · Private invoices lack customer isolation

**P0** · SQL · [SQL 005:174](supabase/migrations/005_schema_sync_and_security.sql#L174) · [SQL 002:168](supabase/migrations/002_rls_policies.sql#L168) · [storage_service.dart:11](jay_polymers_app/lib/core/supabase/storage_service.dart#L11)

The final Storage read policy admits every customer and employee role to the entire invoices bucket, without matching the object to an order. Order row permissions do not scope this separate [Storage policy](https://supabase.com/docs/guides/storage/security/access-control).

**Acceptance check** — Only the buyer, authorized staff and explicitly permitted representatives can read or sign that order’s PDF. Include unrelated users and deactivated users in tests.

### B04 · Order and price integrity depend on the device

**P0** · SQL · [SQL 005:29](supabase/migrations/005_schema_sync_and_security.sql#L29) · [SQL 005:57](supabase/migrations/005_schema_sync_and_security.sql#L57) · [SQL 001:112](supabase/migrations/001_initial_schema.sql#L112) · [SQL 001:145](supabase/migrations/001_initial_schema.sql#L145) · [customer_cart_screen.dart:75](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L75) · [cart_screen.dart:62](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L62)

The employee insert policy checks neither assignment nor the recorded rep. The customer branch checks buyer identity but neither branch limits starting status, invoice fields or payment values. Order owners can append lines after submission. Prices and standard discounts come from client snapshots.

**Acceptance check** — Accept only authorized buyer, rep, items and quantities in a trusted order operation. Compute or verify prices there. Reject client-supplied financial states, inactive items and post-submission edits.

### B05 · Two accountants can request two vouchers

**P0** · Mock · [tally_client.dart:609](jay_polymers_app/lib/core/tally/tally_client.dart#L609) · [tally_client.dart:731](jay_polymers_app/lib/core/tally/tally_client.dart#L731) · [generate_invoice_screen.dart:128](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L128) · [SQL 008:23](supabase/migrations/008_tally_integration.sql#L23)

Both concurrent calls completed the reference lookup before either created the voucher. The mock captured two Sales Create requests for one order. There is no exclusive claim in the database. Live Tally duplicate handling was not tested.

**Acceptance check** — Two simultaneous requests and a retry must converge on one durable posting job and one confirmed external voucher. Test the lost-response case too.

### B06 · Tally mode can silently fall back to standalone invoicing

**P0** · Mock · [generate_invoice_screen.dart:38](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L38) · [generate_invoice_screen.dart:205](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L205) · [generate_invoice_screen.dart:365](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L365) · [tally_settings_screen.dart:14](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L14) · [generate-invoice:58](supabase/functions/generate-invoice/index.ts#L58)

With a delayed config, the widget enabled Generate & Print Invoice before showing Post to Tally. A missing row or failed load takes the same null branch. The standalone function never checks the configured mode.

**Acceptance check** — Only an explicit, authorized standalone mode should issue a local invoice. Loading, errors and missing settings must block issuance on both client and server.

### B07 · An invoice can be linked to the wrong Tally voucher

**P0** · Mock · [tally_client.dart:462](jay_polymers_app/lib/core/tally/tally_client.dart#L462) · [tally_client.dart:496](jay_polymers_app/lib/core/tally/tally_client.dart#L496) · [tally_client.dart:609](jay_polymers_app/lib/core/tally/tally_client.dart#L609)

The reference uses eight UUID characters. The first returned voucher with a number is accepted without comparing full identity, party, type, date, lines or amount. A simulated response for another party and amount was accepted as success.

**Acceptance check** — Use a unique business reference scoped to the company. Reconcile the actual voucher and reject ambiguous or mismatched results before producing a PDF.

### B08 · The app invents a Tally invoice number

**P0** · Mock · [tally_client.dart:762](jay_polymers_app/lib/core/tally/tally_client.dart#L762) · [generate_invoice_screen.dart:145](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L145) · [generate_invoice_screen.dart:176](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L176) · [tally_payment_sync.dart:73](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L73)

A successful import without a retrievable number returned TALLY-ORD-AABBCCDD in the test. The result is printed, stored as POSTED and used to look up receivables. A missing match can then trigger B01.

**Acceptance check** — Keep the order awaiting confirmation until the actual voucher number and identity are read back. Never print a synthetic identifier as a confirmed invoice.

### B09 · A failed line upload can disappear from the offline queue

**P0** · Mock · [sync_service.dart:39](jay_polymers_app/lib/core/db/sync_service.dart#L39) · [sync_service.dart:63](jay_polymers_app/lib/core/db/sync_service.dart#L63) · [sync_service.dart:78](jay_polymers_app/lib/core/db/sync_service.dart#L78) · [offline_repository.dart:188](jay_polymers_app/lib/core/db/offline_repository.dart#L188)

After a successful header and a failed line insert, retry found the header, skipped the lines and cleared pendingSync. The test reported one synced, zero pending and zero successful line writes. The local rows remain, but automatic recovery stops.

**Acceptance check** — An interrupted attempt must yield exactly one complete order on retry. A header alone cannot acknowledge delivery. Verify all expected lines before clearing the local flag.

### B10 · A posted voucher can be left without an app invoice

**P0** · Code · [generate_invoice_screen.dart:128](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L128) · [generate_invoice_screen.dart:148](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L148) · [generate_invoice_screen.dart:166](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L166) · [tally_client.dart:753](jay_polymers_app/lib/core/tally/tally_client.dart#L753) · [tally_client.dart:782](jay_polymers_app/lib/core/tally/tally_client.dart#L782)

The device posts to Tally, builds and uploads a PDF, writes lines independently, then saves the voucher identity. A crash at any intermediate step can leave unrecorded external success. A lookup timeout can be labelled FAILED after Tally has accepted a request.

**Acceptance check** — Record the attempt before sending, persist confirmation before rendering and recover each remaining step without another create. Distinguish unknown outcome from definite rejection.

### B11 · Finalized orders can be reopened or overwritten

**P0** · Mock · [generate_invoice_screen.dart:214](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L214) · [generate_invoice_screen.dart:373](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L373) · [generate-chit:56](supabase/functions/generate-chit/index.ts#L56) · [generate-chit:215](supabase/functions/generate-chit/index.ts#L215) · [generate-invoice:62](supabase/functions/generate-invoice/index.ts#L62) · [apply_discount_screen.dart:101](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L101) · [SQL 005:38](supabase/migrations/005_schema_sync_and_security.sql#L38) · [generate-invoice:282](supabase/functions/generate-invoice/index.ts#L282)

An empty already-posted order still showed an enabled posting action when its invoice page was mounted. Neither Edge Function fetches the prior status or requires lines. Chit generation writes CHIT_GENERATED by ID alone. Discount saving and finalization also lack a version or state check.

**Acceptance check** — Reject empty orders, stale writers and invalid transitions at the database boundary. Reprinting must never change the issued record. Route guards alone are insufficient.

## Tally, receivables and stock

### T01 · Payments match only the invoice text

**P1** · Mock · [tally_payment_sync.dart:53](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L53) · [tally_payment_sync.dart:58](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L58) · [tally_client.dart:819](jay_polymers_app/lib/core/tally/tally_client.dart#L819) · [SQL 008:23](supabase/migrations/008_tally_integration.sql#L23)

The pending bill map discards party and overwrites duplicate references. Two parties with T-1 and balances ₹118 and ₹8 caused the app to record ₹110 paid on a ₹118 order. The query lacks company and financial-period scope.

**Acceptance check** — Use a verified company, party, period and bill reference. Return conflicts for human review. A duplicate must never silently win.

### T02 · Voucher submission does not establish the bill it later expects

**P1** · Check · [tally_client.dart:358](jay_polymers_app/lib/core/tally/tally_client.dart#L358) · [tally_client.dart:734](jay_polymers_app/lib/core/tally/tally_client.dart#L734) · [tally_payment_sync.dart:85](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L85)

Customer creation enables bill-wise tracking. Voucher XML sets an order reference but omits party bill allocations. Payment matching later assumes the exported bill reference equals the invoice number. Compare the [Tally invoice XML example](https://help.tallysolutions.com/sample-xml/).

**Acceptance check** — In a test company, verify the reference on an imported credit sale, partial receipt and final receipt before permitting automatic settlement.

### T03 · Reversals and some partial receipts are ignored

**P1** · Code · [tally_payment_sync.dart:64](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L64) · [tally_payment_sync.dart:87](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L87) · [tally_client.dart:814](jay_polymers_app/lib/core/tally/tally_client.dart#L814)

The service omits PAID orders, never restores UNPAID and only records a partial payment when the pending amount is more than ₹1 below the total. An earlier partial amount can survive a full reversal. Globally paired XML node lists can also misalign later bills if a balance is missing.

**Acceptance check** — Test reversed receipts, a ₹1 receipt, small residuals and missing middle balances. Preserve signed source amounts and reconcile every change with a history.

### T04 · Manual payment changes contradict the amount

**P1** · Code · [order_detail_screen.dart:382](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart#L382) · [SQL 006:9](supabase/migrations/006_credit_and_payments.sql#L9) · [credit_limit_helper.dart:30](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L30)

The dropdown changes only payment_status. A paid row moved back to unpaid can keep its full paid_amount, so the credit calculation still finds no debt. PARTIAL has no amount entry or receipt record.

**Acceptance check** — Require a valid receipt or reversal and derive both amount and status together. Record who changed it and why.

### T05 · Blank round-off ledger creates unbalanced XML

**P1** · Mock · [tally_client.dart:674](jay_polymers_app/lib/core/tally/tally_client.dart#L674) · [tally_client.dart:707](jay_polymers_app/lib/core/tally/tally_client.dart#L707) · [tally_client.dart:742](jay_polymers_app/lib/core/tally/tally_client.dart#L742) · [tally_settings_screen.dart:91](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L91)

For ₹101 taxable at 18%, the test captured a party amount of −₹119, sales of ₹101 and two ₹9.09 tax entries with no ₹0.18 adjustment. The logged success was simulated. Actual Tally acceptance is unknown.

**Acceptance check** — Validate required ledgers and reject any nonzero sum of signed accounting entries before posting. Cover both round-off directions.

### T06 · Accountant mapping and stock sync can report false success

**P1** · SQL · [SQL 002:91](supabase/migrations/002_rls_policies.sql#L91) · [SQL 002:142](supabase/migrations/002_rls_policies.sql#L142) · [tally_sync_screen.dart:114](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L114) · [tally_sync_screen.dart:154](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L154) · [tally_sync_screen.dart:210](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L210) · [generate_invoice_screen.dart:89](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L89)

Accountants can open sync, but only admins can update customers and variants under migrations 001–011. The loops increment counters without checking affected rows. Invoice generation even assumes a mapping was saved in memory. [PostgreSQL policies](https://www.postgresql.org/docs/current/sql-createpolicy.html) can filter updates to zero rows.

**Acceptance check** — Use narrowly authorized operations for the intended role or hide unsupported actions. Verify returned IDs and re-read mappings before showing success.

### T07 · Auto-match can merge distinct customers and products

**P1** · Code · [tally_sync_screen.dart:147](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L147) · [tally_sync_screen.dart:207](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L207) · [tally_sync_screen.dart:111](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L111) · [tally_client.dart:646](jay_polymers_app/lib/core/tally/tally_client.dart#L646) · [jay-polymers-consolidated-inventory-2026-v2.csv:20](jay-polymers-consolidated-inventory-2026-v2.csv#L20)

Customer matching takes the first equal name OR GSTIN, even if the other field conflicts. Variant matching and stock pulls use only the name. Posting falls back to names too. The consolidated CSV has 103 normalized item names spanning multiple brand or series combinations.

**Acceptance check** — Require an unambiguous mapping to a stable identity for each company. Quarantine duplicate names and conflicting GSTINs for review.

### T08 · Stock quantities lose unit and validity information

**P1** · Code · [tally_client.dart:319](jay_polymers_app/lib/core/tally/tally_client.dart#L319) · [tally_sync_screen.dart:210](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L210) · [tally_sync_screen.dart:314](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L314) · [SQL 008:17](supabase/migrations/008_tally_integration.sql#L17) · [tally_client.dart:875](jay_polymers_app/lib/core/tally/tally_client.dart#L875) · [tally_sync_screen.dart:569](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L569)

Tally base units are fetched but neither manual nor automatic mapping saves or validates them. Nos is the database default. Unparseable balances become zero, unmatched rows retain old values and the sync UI rounds fractional stock to integers.

**Acceptance check** — Represent unknown, stale and zero separately. Test boxes, metres, pieces, fractions and an item renamed in Tally. Reject unit mismatches without an explicit conversion.

### T09 · A wrong or missing company gets a green connection result

**P1** · Mock · [tally_client.dart:204](jay_polymers_app/lib/core/tally/tally_client.dart#L204) · [tally_settings_screen.dart:91](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L91) · [tally_settings_screen.dart:275](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L275) · [SQL 008:8](supabase/migrations/008_tally_integration.sql#L8)

The connection test returned connected for a different company. No company also returns true. It reports the first company even if another matched. Config can be saved without verification. Existing mappings and posted orders have no company identity to keep them separate after a switch.

**Acceptance check** — Verify the intended company before every write and reconciliation. Refuse ambiguous company changes until mappings and historic invoices are scoped correctly.

### T10 · Master creation failures are skipped

**P1** · Code · [tally_client.dart:353](jay_polymers_app/lib/core/tally/tally_client.dart#L353) · [tally_client.dart:398](jay_polymers_app/lib/core/tally/tally_client.dart#L398) · [tally_client.dart:536](jay_polymers_app/lib/core/tally/tally_client.dart#L536) · [generate_invoice_screen.dart:86](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L86) · [tally_sync_screen.dart:181](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L181) · [tally_sync_screen.dart:236](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L236)

Both upsert helpers emit Create. Failed responses can be ignored while invoice generation continues using names. Bulk pushes count successes without itemized failures. Ledger verification checks names alone, then creates masters while billing.

**Acceptance check** — Require verified master identity, unit and ledger configuration. Stop the affected invoice on unresolved setup. Surface per-record failures and resume safely.

### T11 · Accounting data goes directly to a configurable HTTP endpoint

**P1** · Check · [SQL 008:34](supabase/migrations/008_tally_integration.sql#L34) · [SQL 008:55](supabase/migrations/008_tally_integration.sql#L55) · [tally_client.dart:124](jay_polymers_app/lib/core/tally/tally_client.dart#L124) · [tally_settings_screen.dart:94](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L94)

Every workstation sends XML to the shared configured host, defaulting to localhost. A phone’s localhost refers to the phone. A LAN HTTP address carries customer and invoice data without transport encryption in this client. There is no endpoint identity check in the adapter.

**Acceptance check** — Verify allowed devices, access boundaries and transport in the client environment. Limit posting to a controlled company-side connection and restrict endpoint changes.

### T12 · Stale manual mappings can throw

**P2** · Code · [tally_sync_screen.dart:255](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L255) · [tally_sync_screen.dart:278](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L278) · [tally_sync_screen.dart:290](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L290) · [tally_sync_screen.dart:312](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L312)

The dropdown hides an old name that no longer exists, yet the local selected variable retains it. Saving without a replacement calls firstWhere with no match. Neither manual dialog offers an explicit unlink.

**Acceptance check** — After a Tally rename, show a conflict and allow a deliberate remap or unlink. Saving a missing selection must be safe.

### T13 · Import response validation is incomplete

**P2** · Code · [tally_client.dart:143](jay_polymers_app/lib/core/tally/tally_client.dart#L143) · [tally_client.dart:164](jay_polymers_app/lib/core/tally/tally_client.dart#L164) · [tally_client.dart:268](jay_polymers_app/lib/core/tally/tally_client.dart#L268) · [tally_client.dart:869](jay_polymers_app/lib/core/tally/tally_client.dart#L869)

The parser accepts any positive CREATED or ALTERED count unless a nonempty LINEERROR exists. It ignores error counters, exceptions and unexpected operation counts. Export helpers generally treat parseable XML as valid data.

**Acceptance check** — Validate each response against the requested operation and company. Test mixed-success responses, unexpected shapes and missing IDs.

### T14 · Payment sync works differently when Tally mode is off

**P2** · Code · [kpi_dashboard_screen.dart:131](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L131) · [tally_sync_screen.dart:361](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L361) · [tally_sync_screen.dart:100](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L100) · [tally_sync_screen.dart:229](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L229)

Overview refuses to sync payments when disabled. The same operation on the master sync screen checks only for a non-null config. Stock and push actions also remain available.

**Acceptance check** — Make supported operations explicit for each mode and enforce the same rule from every entry point.

## Invoices, discounts and credit

### F01 · The same order has different totals across screens

**P1** · Code · [customer_order_detail_screen.dart:144](jay_polymers_app/lib/features/customer/screens/customer_order_detail_screen.dart#L144) · [kpi_dashboard_screen.dart:62](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L62) · [order_detail_screen.dart:238](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart#L238) · [generate_invoice_screen.dart:222](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L222)

Customer detail always adds 9% + 9%. Overview multiplies by 1.18. The accountant’s Grand Total excludes tax. Invoice preview calculates per-item rates but always shows split tax. At ₹100 with a configured 12% rate the results are ₹118, ₹118, ₹100 and ₹112 respectively.

**Acceptance check** — Display clearly labelled taxable and payable amounts from the same calculation. Test zero, mixed rates, discounts and both tax presentations.

### F02 · Standalone invoicing uses a different seller and tax model

**P1** · Code · [generate-invoice:15](supabase/functions/generate-invoice/index.ts#L15) · [generate-invoice:65](supabase/functions/generate-invoice/index.ts#L65) · [generate-invoice:128](supabase/functions/generate-invoice/index.ts#L128) · [tally_invoice_pdf.dart:23](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L23) · [ADMIN_HANDOVER_GUIDE.md:12](ADMIN_HANDOVER_GUIDE.md#L12)

The Edge Function reads environment variables with placeholder GSTIN and address defaults, applies one rate to every line and ignores the configured rounding and terms. Tally PDF generation uses a different settings source. The handover guide promises common settings.

**Acceptance check** — For the same approved snapshot, both modes must agree on seller, tax data, totals and terms. Block issue with incomplete required seller details.

### F03 · Business settings can be skipped during checkout and billing

**P1** · Mock · [app_settings_provider.dart:5](jay_polymers_app/lib/core/config/app_settings_provider.dart#L5) · [customer_cart_screen.dart:44](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L44) · [cart_screen.dart:51](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L51) · [apply_discount_screen.dart:60](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L60) · [generate_invoice_screen.dart:123](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L123) · [order_detail_screen.dart:290](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart#L290)

A fresh read of the auto-disposed provider returned null even though its eventual result enforced credit and disabled customer orders. Both carts read valueOrNull without awaiting it. Discounts default to a 100% cap and Tally can lose the configured GSTIN, rounding and terms. The order-detail watch is conditional.

**Acceptance check** — Load a validated configuration before the operation. Failure must not relax a rule. Repeat every protected action from a cold start and with a failed settings query.

### F04 · Historical balances depend on today’s catalog

**P1** · Code · [SQL 001:145](supabase/migrations/001_initial_schema.sql#L145) · [tally_payment_sync.dart:31](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L31) · [tally_payment_sync.dart:62](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L62) · [credit_limit_helper.dart:19](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L19) · [generate_invoice_screen.dart:73](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L73) · [SQL 011:79](supabase/migrations/011_bulk_catalog_controls.sql#L79)

Lines snapshot MRP and standard discount, but the payment and credit calculations join the current variant GST rate. Descriptions, HSN, buyer, seller and units are also read live for documents. A later GST edit can change an old ₹112 invoice into ₹118 in the app’s balance calculation.

**Acceptance check** — Freeze the issued line, party and tax breakdown, rounding and grand total. Changing any master must leave historical totals and reprints unchanged.

### F05 · Rounding and stored line totals have inconsistent meanings

**P1** · Code · [tally_client.dart:653](jay_polymers_app/lib/core/tally/tally_client.dart#L653) · [tally_invoice_pdf.dart:70](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L70) · [tally_payment_sync.dart:45](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L45) · [generate_invoice_screen.dart:165](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L165) · [generate-invoice:267](supabase/functions/generate-invoice/index.ts#L267)

Tally and payment sync always round to rupees. The PDF can retain paise. Preview rounds only at the end. Tally saves line_total after order discount while the Edge Function stores it before. The unit rate is rounded separately from quantity × full-precision rate.

**Acceptance check** — Use one fixed-precision calculation and one documented rounding policy. Reconcile line sums, tax, ledger entries, stored amounts, PDF and receipts to the paise.

### F06 · Credit checks can miss existing debt and the new tax

**P1** · Code · [SQL 002:168](supabase/migrations/002_rls_policies.sql#L168) · [credit_limit_helper.dart:17](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L17) · [cart_provider.dart:135](jay_polymers_app/lib/features/rep/providers/cart_provider.dart#L135) · [cart_screen.dart:52](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L52) · [customer_cart_screen.dart:64](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L64)

The helper reads orders visible to the current user. A rep cannot see other reps’ or direct orders for that buyer. Historical debt includes tax while the cart amount excludes it. With a ₹110 limit and ₹100 taxable at 18%, a ₹118 bill can pass even without other orders.

**Acceptance check** — Compute total exposure for that customer in a trusted operation, with consistent tax treatment and partial receipts. Verify identical results for every ordering channel.

### F07 · Credit and portal settings do not survive offline replay or races

**P1** · Code · [cart_screen.dart:50](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L50) · [customer_cart_screen.dart:63](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L63) · [customer_cart_screen.dart:94](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L94) · [sync_service.dart:32](jay_polymers_app/lib/core/db/sync_service.dart#L32) · [SQL 005:30](supabase/migrations/005_schema_sync_and_security.sql#L30)

Credit checking and submission are separate network operations. Two orders can both pass against one balance. Offline replay sends the saved snapshots without rechecking current credit, ordering permission, approval, customer status or product availability.

**Acceptance check** — Revalidate and reserve credit atomically at acceptance. An offline order that no longer qualifies must stay visible for review. Test simultaneous submissions at the limit.

### F08 · Discount stacking and preview disagree

**P1** · Code · [apply_discount_screen.dart:43](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L43) · [apply_discount_screen.dart:91](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L91) · [apply_discount_screen.dart:107](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L107) · [apply_discount_screen.dart:147](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L147)

The flat preview excludes existing extra line discounts even when save retains them. Per-line save always clears the flat rate. Switching modes does not persist both sets of edits in one save. Clearing a prefilled line rate previews the previous value but saves zero.

**Acceptance check** — For ₹100 with 10% extra line and 10% flat discounts, stacking must preview and save ₹81 before tax. Test both editing orders and clearing a field.

### F09 · Discount edits can partially commit

**P1** · Code · [apply_discount_screen.dart:94](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L94) · [apply_discount_screen.dart:107](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L107) · [SQL 005:69](supabase/migrations/005_schema_sync_and_security.sql#L69)

Flat mode can clear every extra discount before the header update fails. Per-line mode makes independent requests followed by a status change. A failed write leaves a mixture of old and new prices.

**Acceptance check** — Save all discounts and the status in one version-checked transaction. Reject the entire edit on any invalid line or stale order.

### F10 · No reliable fallback for a missing buyer or seller state

**P1** · Code · [tally_client.dart:631](jay_polymers_app/lib/core/tally/tally_client.dart#L631) · [tally_invoice_pdf.dart:34](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L34) · [generate-invoice:123](supabase/functions/generate-invoice/index.ts#L123) · [SQL 001:89](supabase/migrations/001_initial_schema.sql#L89)

Both invoice implementations infer state solely from two leading GSTIN digits. If either is absent or malformed, they silently choose split tax. The customer model stores a free-text address and no explicit supply state.

**Acceptance check** — Have the accountant define the correct state and supply rules. Require the necessary inputs and confirm the same result on preview, voucher and PDF.

### F11 · A new PDF can describe a different transaction from Tally

**P1** · Code · [tally_client.dart:486](jay_polymers_app/lib/core/tally/tally_client.dart#L486) · [tally_client.dart:618](jay_polymers_app/lib/core/tally/tally_client.dart#L618) · [tally_invoice_pdf.dart:20](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L20) · [tally_invoice_pdf.dart:225](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L225) · [generate_invoice_screen.dart:148](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L148)

On an existing reference, the client reads only voucher identifiers and builds a fresh PDF from the current order and today’s date. The footer asserts synchronization. There is no amount, tax or date readback and no reconciliation of later voucher edits or cancellation.

**Acceptance check** — On retry, verify and preserve the original date, party, quantities, amounts and external identity. Flag changes in Tally before another copy is issued.

### F12 · The standalone number sequence eventually repeats

**P2** · Code · [SQL 001:127](supabase/migrations/001_initial_schema.sql#L127) · [SQL 001:186](supabase/migrations/001_initial_schema.sql#L186) · [SQL 010:52](supabase/migrations/010_app_settings.sql#L52) · [generate-invoice:79](supabase/functions/generate-invoice/index.ts#L79)

The sequence never resets and LPAD specifies five positions. PostgreSQL [truncates longer inputs](https://www.postgresql.org/docs/current/functions-string.html), so 100000 and 100001 both produce 10000. There is no uniqueness constraint or atomic per-order reservation. Concurrent calls can also allocate separate numbers for one order.

**Acceptance check** — Exercise the 99999 boundary and parallel requests. Reserve a unique invoice identity once in its defined company and numbering period.

### F13 · Client timestamps can reorder discounts and shift events

**P2** · Code · [discount_rate_screen.dart:63](jay_polymers_app/lib/features/admin/screens/discount_rate_screen.dart#L63) · [accountant_series_list_screen.dart:203](jay_polymers_app/lib/features/accountant/screens/catalog/accountant_series_list_screen.dart#L203) · [SQL 011:35](supabase/migrations/011_bulk_catalog_controls.sql#L35) · [cart_screen.dart:67](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L67) · [generate_invoice_screen.dart:180](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L180)

Local DateTime strings lack an offset. Database timestamps use time zones and bulk discounts use database NOW(). A device and server in different zones can disagree on which rate is newest. See [Dart formatting](https://api.dart.dev/dart-core/DateTime/toIso8601String.html) and [PostgreSQL input rules](https://www.postgresql.org/docs/current/datatype-datetime.html).

**Acceptance check** — Use server timestamps for accepted actions and explicit UTC for offline events. Test a device in India against a UTC server and an invoice at midnight.

### F14 · Future discounts can become active immediately

**P2** · Code · [SQL 005:196](supabase/migrations/005_schema_sync_and_security.sql#L196) · [variant_catalog_screen.dart:28](jay_polymers_app/lib/features/rep/screens/variant_catalog_screen.dart#L28) · [customer_variant_catalog_screen.dart:27](jay_polymers_app/lib/features/customer/screens/customer_variant_catalog_screen.dart#L27) · [variant_search_screen.dart:31](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L31) · [discount_rate_screen.dart:66](jay_polymers_app/lib/features/admin/screens/discount_rate_screen.dart#L66)

The current-discount view and catalog screens pick the newest timestamp with no effective_from cut-off or stable tie-break. A future-dated record can override today’s price. Rate changes invalidate history but leave open catalog providers and existing carts stale.

**Acceptance check** — Use one as-of price query with deterministic ordering and an explicit policy for refreshing unsubmitted carts.

### F15 · Invoice labels omit distinguishing product details

**P2** · Code · [generate-invoice:201](supabase/functions/generate-invoice/index.ts#L201) · [tally_invoice_pdf.dart:58](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L58) · [tally_invoice_pdf.dart:225](jay_polymers_app/lib/core/tally/tally_invoice_pdf.dart#L225) · [tally_test.dart:125](jay_polymers_app/test/tally_test.dart#L125) · [app_settings_test.dart:101](jay_polymers_app/test/app_settings_test.dart#L101)

The standalone PDF truncates brand and variant to 28 characters and omits series. The Tally PDF also omits series and rounds displayed GST rates to whole percentages. Existing PDF tests only examine the file header. The test run logged a missing em dash glyph.

**Acceptance check** — Check extracted and rendered content with long similar names, fractional rates, multi-page orders and local-language text. Include a stable SKU and fonts that cover the required characters.

## Order capture and offline recovery

### O01 · Online orders are visible before their lines arrive

**P1** · Code · [cart_screen.dart:48](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L48) · [cart_screen.dart:62](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L62) · [customer_cart_screen.dart:61](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L61) · [customer_cart_screen.dart:75](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L75) · [SQL 001:123](supabase/migrations/001_initial_schema.sql#L123)

Both carts insert a SUBMITTED header and then make another request for lines. A rejected line write leaves an empty order in the queue. Retrying generates a fresh local ID. The database has no unique constraint on local_draft_id.

**Acceptance check** — Submit header and lines atomically under a stable request ID. Repeat after a lost response and verify there is exactly one complete order.

### O02 · Offline work is attributed to whoever syncs next

**P1** · Mock · [local_database.dart:52](jay_polymers_app/lib/core/db/local_database.dart#L52) · [local_database.dart:105](jay_polymers_app/lib/core/db/local_database.dart#L105) · [offline_repository.dart:165](jay_polymers_app/lib/core/db/offline_repository.dart#L165) · [sync_service.dart:21](jay_polymers_app/lib/core/db/sync_service.dart#L21) · [sync_service.dart:53](jay_polymers_app/lib/core/db/sync_service.dart#L53) · [app.dart:17](jay_polymers_app/lib/app.dart#L17)

One local file contains every pending order without user, role or environment ownership. Replay uses the current user and role. A fixture saved with no owner was sent as the rep active during replay. The sync trigger is above all role shells.

**Acceptance check** — Scope pending work and cached data to the original account and backend. Switching accounts must neither expose nor submit other users’ orders. Resume when the owner returns.

### O03 · One cart is shared by all users and buyers

**P1** · Mock · [cart_provider.dart:10](jay_polymers_app/lib/features/rep/providers/cart_provider.dart#L10) · [cart_provider.dart:139](jay_polymers_app/lib/features/rep/providers/cart_provider.dart#L139) · [auth_provider.dart:113](jay_polymers_app/lib/core/auth/auth_provider.dart#L113) · [my_customers_screen.dart:94](jay_polymers_app/lib/features/rep/screens/my_customers_screen.dart#L94) · [cart_screen.dart:38](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L38)

A new provider session restored the previous cart. The storage key is global and logout clears only auth. The rep flow clears the cart on every customer selection, even when returning to the same buyer. Submission ignores the route customer ID in favor of global state.

**Acceptance check** — Bind each cart to user and buyer. Separate or clear it on sign-out, restore only the owner’s draft and reject any route mismatch.

### O04 · Saved work may never sync automatically

**P1** · Code · [connectivity_provider.dart:7](jay_polymers_app/lib/core/providers/connectivity_provider.dart#L7) · [sync_service.dart:35](jay_polymers_app/lib/core/db/sync_service.dart#L35) · [sync_service.dart:81](jay_polymers_app/lib/core/db/sync_service.dart#L81) · [sync_service.dart:92](jay_polymers_app/lib/core/db/sync_service.dart#L92) · [sync_indicator.dart:38](jay_polymers_app/lib/shared/widgets/sync_indicator.dart#L38)

Automatic sync listens only for a change to online. Startup assumes online, login does not trigger a pass, and one failed order aborts the whole loop. The automatic Future has no error handler or retry schedule. A manual sync control exists but also lacks failure handling.

**Acceptance check** — Test restart while already online, login after reconnect and a failed first order followed by a valid one. Show pending, retry, error and resolution per order.

### O05 · Offline browsing is not wired into the ordering flow

**P1** · Code · [offline_repository.dart:19](jay_polymers_app/lib/core/db/offline_repository.dart#L19) · [brand_catalog_screen.dart:18](jay_polymers_app/lib/features/rep/screens/brand_catalog_screen.dart#L18) · [series_catalog_screen.dart:19](jay_polymers_app/lib/features/rep/screens/series_catalog_screen.dart#L19) · [variant_catalog_screen.dart:21](jay_polymers_app/lib/features/rep/screens/variant_catalog_screen.dart#L21) · [my_customers_screen.dart:16](jay_polymers_app/lib/features/rep/screens/my_customers_screen.dart#L16) · [approval_provider.dart:26](jay_polymers_app/lib/core/auth/approval_provider.dart#L26) · [ARCHITECTURE.md:303](ARCHITECTURE.md#L303)

The Drift catalog methods have no callers. The rep and customer catalogs and customer list fetch directly from Supabase. The approval wrapper also needs a remote lookup before the shell opens. Offline submission is useful only when the data is already in memory.

**Acceptance check** — Test a previously authorized rep reopening offline, selecting a permitted customer and building an order. Define cache expiry and approval handling before promising this workflow.

### O06 · Network presence is treated as backend availability

**P2** · Code · [connectivity_provider.dart:7](jay_polymers_app/lib/core/providers/connectivity_provider.dart#L7) · [cart_screen.dart:47](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L47) · [cart_screen.dart:120](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L120) · [customer_cart_screen.dart:113](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L113)

An active interface or unknown state selects online mode. Failed online writes only show an error. The user must decide whether to retry without knowing whether the first request committed.

**Acceptance check** — Persist a request before sending. Test Wi-Fi without internet, server timeout and response loss after commit. Resume by the same ID.

### O07 · Edits made during submission can be lost

**P2** · Code · [customer_cart_screen.dart:35](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L35) · [customer_cart_screen.dart:103](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L103) · [customer_cart_screen.dart:205](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L205) · [cart_screen.dart:239](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L239) · [customer_order_detail_screen.dart:254](jay_polymers_app/lib/features/customer/screens/customer_order_detail_screen.dart#L254)

The code captures the current list, leaves quantity and remove controls active and later clears the whole cart. Edits made during the request are absent from the submitted snapshot and then discarded. Reordering also overwrites overlapping cart quantities while saying items were added.

**Acceptance check** — Freeze or version the submitted draft. Define and show whether reordering merges or replaces existing quantities.

### O08 · Stock sync has no effect on order acceptance

**P2** · Code · [tally_sync_screen.dart:569](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L569) · [cart_screen.dart:62](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L62) · [customer_cart_screen.dart:75](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L75) · [generate_invoice_screen.dart:76](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L76) · [ARCHITECTURE.md:159](ARCHITECTURE.md#L159)

Stock is displayed in the admin sync screen. No availability check, reservation or backorder decision was found in order submission or posting. The architecture describes pending inventory holds.

**Acceptance check** — Confirm the client’s backorder policy. Test two orders competing for the last units and orders with unknown or stale stock. Document what the customer is promised.

### O09 · Dispatch and correction states are incomplete

**P2** · Code · [SQL 001:10](supabase/migrations/001_initial_schema.sql#L10) · [order_queue_screen.dart:115](jay_polymers_app/lib/features/accountant/screens/order_queue_screen.dart#L115) · [order_detail_screen.dart:374](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart#L374) · [ARCHITECTURE.md:144](ARCHITECTURE.md#L144)

SENT_TO_CUSTOMER exists in the schema but no app action writes it. The Complete filter only includes INVOICED. There is no explicit rejection, cancellation, return or issued-invoice correction path in the reviewed state model.

**Acceptance check** — Define which exceptions belong in this app and which in Tally. Keep original documents and a traceable link to any correction. Make history and queue filters agree.

## Roles, settings and account lifecycle

### A01 · Sales reps cannot complete Create & Order

**P1** · SQL · [my_customers_screen.dart:173](jay_polymers_app/lib/features/rep/screens/my_customers_screen.dart#L173) · [my_customers_screen.dart:187](jay_polymers_app/lib/features/rep/screens/my_customers_screen.dart#L187) · [SQL 002:129](supabase/migrations/002_rls_policies.sql#L129) · [SQL 002:139](supabase/migrations/002_rls_policies.sql#L139) · [SQL 002:156](supabase/migrations/002_rls_policies.sql#L156)

The rep screen inserts a customer, but only admins have an insert policy. The flow also never creates the assignment required for normal rep visibility. Retrying without created_by_employee_id does not address either requirement.

**Acceptance check** — Either remove the action for reps or create the authorized customer and assignment together. Verify the intended approval state and subsequent visibility.

### A02 · Manual customer records and portal accounts can split one dealer

**P1** · SQL · [customer_manager_screen.dart:387](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L387) · [SQL 001:89](supabase/migrations/001_initial_schema.sql#L89) · [SQL 005:114](supabase/migrations/005_schema_sync_and_security.sql#L114) · [customer_provider.dart:6](jay_polymers_app/lib/features/customer/providers/customer_provider.dart#L6)

Admin creation produces a random customer UUID. On signup the trigger inserts a customer using the auth UUID. There is no link or invitation workflow for an existing dealer. The portal resolves by auth UUID alone. Existing orders, credit and mappings can end up on another row.

**Acceptance check** — Invite and verify users against an existing dealer without merging solely on a matching name or email. Test one dealer with existing credit and rep orders.

### A03 · Staff onboarding and admin management are incomplete

**P1** · Code · [signup_screen.dart:29](jay_polymers_app/lib/features/auth/signup_screen.dart#L29) · [team_manager_screen.dart:25](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L25) · [team_manager_screen.dart:99](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L99) · [team_manager_screen.dart:258](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L258) · [SQL 005:108](supabase/migrations/005_schema_sync_and_security.sql#L108)

Signup is fixed to customer. Team lists active reps, active accountants and inactive profiles. It can promote staff to admin, after which the active admin disappears from these lists. There is no trusted in-app staff invite or first-admin bootstrap in the migrations.

**Acceptance check** — Document initial provisioning, invite staff through an authorized path and show every managed role with appropriate safeguards for the last active admin.

### A04 · Accountants can change the controls that limit them

**P1** · SQL · [SQL 010:46](supabase/migrations/010_app_settings.sql#L46) · [SQL 008:59](supabase/migrations/008_tally_integration.sql#L59) · [app_settings_screen.dart:107](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L107) · [apply_discount_screen.dart:60](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart#L60) · [ADMIN_HANDOVER_GUIDE.md:9](ADMIN_HANDOVER_GUIDE.md#L9)

The same role subject to a maximum extra discount can edit that maximum, credit enforcement, seller identity, invoice mode and Tally endpoint. Only the screen enforces the configured cap. The handover permits shared settings, so the intended separation needs client confirmation.

**Acceptance check** — Agree which settings require approval. Make those changes auditable and enforce authorized limits when saving each transaction.

### A05 · Tally configuration and discount visibility are broader than the UI

**P1** · SQL · [SQL 008:55](supabase/migrations/008_tally_integration.sql#L55) · [SQL 002:85](supabase/migrations/002_rls_policies.sql#L85) · [SQL 002:114](supabase/migrations/002_rls_policies.sql#L114) · [SQL 005:183](supabase/migrations/005_schema_sync_and_security.sql#L183)

All authenticated accounts can read tally_config, variants and discount history. The current-price view does not specify security_invoker. Actual view exposure depends on ownership and grants. Hiding a label will not restrict data access. See [Supabase RLS guidance](https://supabase.com/docs/guides/database/postgres/row-level-security).

**Acceptance check** — Test the permitted data projection for each role, including pending accounts, and explicitly review view grants. Expose only the prices and configuration each role needs.

### A06 · Deactivation is indistinguishable from awaiting approval

**P2** · Code · [team_manager_screen.dart:35](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L35) · [team_manager_screen.dart:104](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L104) · [customer_manager_screen.dart:43](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L43) · [customer_manager_screen.dart:254](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L254) · [kpi_dashboard_screen.dart:70](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L70) · [require_approval_wrapper.dart:37](jay_polymers_app/lib/core/auth/require_approval_wrapper.dart#L37) · [app_router.dart:183](jay_polymers_app/lib/core/router/app_router.dart#L183)

Both use is_active = false. Team and customer pending lists and overview then treat disabled accounts as new requests. Approval is a one-time Future and the pending page has no refresh action. The admin shell skips this wrapper entirely.

**Acceptance check** — Represent pending, active and disabled separately. Verify each produces the proper queue, message and permissions immediately after a status change.

### A07 · Unknown roles are routed into the sales workspace

**P2** · Code · [auth_provider.dart:15](jay_polymers_app/lib/core/auth/auth_provider.dart#L15) · [auth_provider.dart:54](jay_polymers_app/lib/core/auth/auth_provider.dart#L54) · [SQL 002:23](supabase/migrations/002_rls_policies.sql#L23) · [widget_test.dart:11](jay_polymers_app/test/widget_test.dart#L11)

The Flutter role parser falls back to employee on missing and unknown roles, and prefers app metadata over the claim read by SQL. A missing token hook can therefore produce a rep UI and inconsistent database access. This does not by itself grant a database role.

**Acceptance check** — Use one authoritative role source. Fail clearly when no recognized role is available. Test stale claims after a role change.

### A08 · Several saved business settings do nothing

**P2** · Code · [app_settings_screen.dart:97](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L97) · [app_settings_screen.dart:308](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L308) · [SQL 005:114](supabase/migrations/005_schema_sync_and_security.sql#L114) · [customer_variant_catalog_screen.dart:152](jay_polymers_app/lib/features/customer/screens/customer_variant_catalog_screen.dart#L152) · [customer_cart_screen.dart:195](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L195) · [models.dart:132](jay_polymers_app/lib/shared/models/models.dart#L132) · [SQL 008:18](supabase/migrations/008_tally_integration.sql#L18)

Auto-approval is ignored by the signup trigger. Customer discount visibility is ignored by catalog, search and cart. Default GST is saved but fallback code and the variant default use 18. Seller phone and email do not reach the two invoice templates.

**Acceptance check** — Toggle each setting and verify visible and persisted behavior across registration, catalog, checkout and both invoice outputs. Remove any unsupported promise.

### A09 · Package quantities depend on the entry screen

**P2** · Code · [app_settings_screen.dart:275](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L275) · [variant_catalog_screen.dart:205](jay_polymers_app/lib/features/rep/screens/variant_catalog_screen.dart#L205) · [customer_variant_catalog_screen.dart:211](jay_polymers_app/lib/features/customer/screens/customer_variant_catalog_screen.dart#L211) · [variant_search_screen.dart:207](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L207) · [customer_cart_screen.dart:205](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L205)

Catalog steppers use the package size regardless of the setting. Search starts at one, and customer cart changes by one. No final package validation uses enforcePkgMultiples. A pack of 12 can become 13.

**Acceptance check** — Use one quantity rule across browse, search, reorder, both carts and final acceptance. Test a 12-unit pack with the setting on and off.

### A10 · Editing unrelated fields can silently change business limits

**P2** · Code · [app_settings_screen.dart:71](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L71) · [app_settings_screen.dart:106](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L106) · [customer_manager_screen.dart:368](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L368) · [customer_manager_screen.dart:395](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L395) · [credit_limit_helper.dart:15](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L15)

Settings convert decimal GST and discount limits to zero decimal places on load. The customer editor does the same for credit. Invalid credit becomes zero, which disables the check. Invalid discount limits default to 100%. Negative credit is also treated as unlimited.

**Acceptance check** — Round-trip 12.50% and ₹500.50 without change. Reject invalid values and distinguish a deliberate unlimited account from input error.

### A11 · Settings are treated as singletons without that guarantee

**P2** · SQL · [SQL 008:34](supabase/migrations/008_tally_integration.sql#L34) · [SQL 010:6](supabase/migrations/010_app_settings.sql#L6) · [SQL 010:57](supabase/migrations/010_app_settings.sql#L57) · [tally_settings_screen.dart:14](jay_polymers_app/lib/features/admin/screens/tally_settings_screen.dart#L14) · [app_settings_provider.dart:6](jay_polymers_app/lib/core/config/app_settings_provider.dart#L6) · [app_settings_screen.dart:119](jay_polymers_app/lib/features/admin/screens/app_settings_screen.dart#L119)

The schema can hold multiple config rows. Clients select an unordered first row and numbering does its own LIMIT 1. There is no version check against concurrent whole-form saves. Missing business settings fall back to defaults.

**Acceptance check** — Enforce one active version per business, detect stale saves and make missing configuration explicit.

### A12 · Accountants see misleading rep and approval information

**P2** · SQL · [SQL 002:46](supabase/migrations/002_rls_policies.sql#L46) · [order_queue_screen.dart:45](jay_polymers_app/lib/features/accountant/screens/order_queue_screen.dart#L45) · [kpi_dashboard_screen.dart:35](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L35) · [kpi_dashboard_screen.dart:70](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L70)

The profiles read policy permits self or admin. The accountant queue queries rep profiles anyway and substitutes Sales Rep for missing or failed lookups. Overview counts only visible inactive profiles as pending staff.

**Acceptance check** — Use a scoped display-name lookup and a permitted aggregate or hide unavailable metrics. Differentiate a failed query from an empty result.

### A13 · Registration can create a nameless dealer

**P2** · Code · [signup_screen.dart:49](jay_polymers_app/lib/features/auth/signup_screen.dart#L49) · [signup_screen.dart:72](jay_polymers_app/lib/features/auth/signup_screen.dart#L72) · [signup_screen.dart:189](jay_polymers_app/lib/features/auth/signup_screen.dart#L189) · [SQL 005:104](supabase/migrations/005_schema_sync_and_security.sql#L104)

Full Name is labelled required, but signup validates only email and password. The trigger accepts the empty string instead of falling back to email. The email expression also rejects suffixes longer than four characters.

**Acceptance check** — Reject blank business names before creation and use suitable email validation. Test whitespace-only names and a long domain suffix.

## Catalog data and maintenance

### C01 · A maintenance script deletes historical order lines

**P1** · Code · [nuke_and_reimport_vectus.dart:71](scripts/dart/nuke_and_reimport_vectus.dart#L71) · [nuke_and_reimport_vectus.dart:117](scripts/dart/nuke_and_reimport_vectus.dart#L117) · [clean_empty_orders.dart:14](scripts/dart/clean_empty_orders.dart#L14) · [SQL 001:147](supabase/migrations/001_initial_schema.sql#L147)

The Vectus reimport deletes order_line_items by variant ID across every status before parsing replacement rows. Its cleanup companion deletes every order it finds empty, with no age or status check. This is a hazard if configured and run with privileges. Neither script was run.

**Acceptance check** — Take these paths out of normal operations. Rehearse an ID-preserving catalog import on a copy and prove that old orders, issued documents, discounts and payments are unchanged.

### C02 · A multi-brand file can be silently imported under one brand

**P1** · Data · [catalog_import_screen.dart:95](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L95) · [catalog_import_screen.dart:150](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L150) · [catalog_import_screen.dart:170](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L170) · [catalog_import_screen.dart:290](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L290) · [jay-polymers-consolidated-inventory-2026-v2.csv:1](jay-polymers-consolidated-inventory-2026-v2.csv#L1)

The consolidated CSV contains 1,315 rows across 22 Brand values. The Flutter importer accepts its headers but ignores Brand and applies the selected brand to all rows. Its normalized key collapses them to 1,062 entries, including 54 keys with conflicting prices. The brand control also stays editable mid-import.

**Acceptance check** — Require a validated brand on every row or explicitly reject mixed-brand files. Freeze the selection and present conflicts before changing anything.

### C03 · First match wins over conflicting prices and price updates

**P1** · Data · [catalog_import_screen.dart:122](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L122) · [catalog_import_screen.dart:170](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L170) · [kisan_catalog_final.csv:909](data/kisan_catalog_final.csv#L909) · [kisan_catalog_final.csv:912](data/kisan_catalog_final.csv#L912) · [procuct_catalog_kisan.csv:1](data/procuct_catalog_kisan.csv#L1)

The importer only inserts missing names. Existing MRPs never update. In kisan_catalog_final the 90×75 mm threaded reducer tee appears at ₹207.50 and ₹281.50 under the same key. The later value is skipped. The other Kisan file has 189 conflicting keys and 936 blank series.

**Acceptance check** — Use a stable SKU and an explicit update policy. Reject duplicate identities with conflicting prices and blank required fields. Provide a preview of new, changed, rejected and unchanged records.

### C04 · Zero or invalid MRPs can become active products

**P1** · Data · [generate_csv.py:99](scripts/generate_csv.py#L99) · [jay_polymers_full_catalog.csv:1](data/jay_polymers_full_catalog.csv#L1) · [jay-polymers-consolidated-inventory-2026-v2.csv:640](jay-polymers-consolidated-inventory-2026-v2.csv#L640) · [catalog_import_screen.dart:137](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L137) · [variant_list_screen.dart:296](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L296) · [SQL 001:53](supabase/migrations/001_initial_schema.sql#L53)

The generated full catalog has 5,280 zero MRPs and its header is incompatible with this screen. The accepted consolidated file has five zero-price rows. Both the importer and variant editor silently convert malformed MRPs to zero. The schema permits them.

**Acceptance check** — Treat unknown prices as unavailable. Require explicit approval for intentional zero-price sales. Reconcile source prices with a client-approved list before import.

### C06 · Catalog edits and imports can save only part of the data

**P1** · Code · [catalog_import_screen.dart:132](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L132) · [catalog_import_screen.dart:154](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L154) · [catalog_import_screen.dart:184](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L184) · [variant_list_screen.dart:308](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L308) · [SQL 001:34](supabase/migrations/001_initial_schema.sql#L34)

Series are inserted during parsing and variants are written in batches of 100. A short row can fail after earlier changes. Editing a variant deletes its specs and then reinserts them one by one. The schema lacks business-key uniqueness for brands, series and variants.

**Acceptance check** — Validate all rows before writing. Apply a consistent change set or resume safely from a logged batch. Reject duplicates even under concurrent import. Preserve specs on failure.

### C07 · Bulk pricing may affect more products than the confirmation shows

**P1** · Check · [bulk_pricing_screen.dart:70](jay_polymers_app/lib/features/admin/screens/bulk_pricing_screen.dart#L70) · [bulk_pricing_screen.dart:102](jay_polymers_app/lib/features/admin/screens/bulk_pricing_screen.dart#L102) · [bulk_pricing_screen.dart:250](jay_polymers_app/lib/features/admin/screens/bulk_pricing_screen.dart#L250) · [SQL 011:35](supabase/migrations/011_bulk_catalog_controls.sql#L35) · [SQL 011:79](supabase/migrations/011_bulk_catalog_controls.sql#L79)

The UI counts IDs returned by a single capped select. Both RPCs apply to every matching row. Counts can also arrive out of order after filter changes. At the [default API cap](https://supabase.com/docs/reference/dart/select), 1,431 matching records can appear as 1,000.

**Acceptance check** — Use the identical server predicate for preview and mutation, prevent stale confirmations and compare the actual affected count. Test 1,431 variants and rapid filter changes.

### C05 · Most bundled CSV formats fail the app’s header check

**P2** · Data · [catalog_import_screen.dart:95](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L95) · [catalog_import_screen.dart:172](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L172) · [split_by_brands.py:104](scripts/split_by_brands.py#L104) · [upload_catalog.js:78](scripts/upload_catalog.js#L78) · [upload_catalog.js:116](scripts/upload_catalog.js#L116)

Only 3 of 21 CSVs match the required names. The brand splits use product_name and the master uses variant_name. The importer also ignores source HSN and package data. The JavaScript uploader constructs names differently and unconditionally inserts variants, so repeat uploads can duplicate them.

**Acceptance check** — Publish one import contract, map supported legacy headers and preserve item attributes. Reimport the same file twice and require no duplicate or unintended price change.

### C08 · There are two incompatible bulk discount workflows

**P2** · Code · [accountant_series_list_screen.dart:195](jay_polymers_app/lib/features/accountant/screens/catalog/accountant_series_list_screen.dart#L195) · [discount_rate_screen.dart:60](jay_polymers_app/lib/features/admin/screens/discount_rate_screen.dart#L60) · [SQL 011:35](supabase/migrations/011_bulk_catalog_controls.sql#L35)

The series shortcut queries all variants, including inactive ones, without pagination. It writes device time and omits set_by. The bulk RPC targets active rows, uses database time and records the actor. Single-item discounts also omit set_by.

**Acceptance check** — Use consistent scope, timestamps and attribution for the same business action. Verify the affected IDs and actor in history.

### C09 · Search cannot reliably distinguish the right SKU

**P2** · Code · [variant_search_screen.dart:21](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L21) · [variant_search_screen.dart:147](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L147) · [variant_search_screen.dart:158](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L158)

Global search matches only the variant name, returns an unordered first 50 and has no further page. It omits brand and series from results. Repeated product names can appear identical to the person ordering or editing a discount.

**Acceptance check** — Include brand, series and stable SKU in the search result. Test a repeated product label, a spec-only term and more than 50 matches.

### C10 · Product retirement is implemented as deletion

**P2** · Code · [variant_list_screen.dart:152](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L152) · [variant_list_screen.dart:291](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L291) · [series_list_screen.dart:191](jay_polymers_app/lib/features/admin/screens/series_list_screen.dart#L191) · [brand_list_screen.dart:142](jay_polymers_app/lib/features/admin/screens/brand_list_screen.dart#L142) · [SQL 001:62](supabase/migrations/001_initial_schema.sql#L62) · [SQL 001:148](supabase/migrations/001_initial_schema.sql#L148)

The admin screen deletes variants directly. Orders reference variants, so a previously sold SKU can fail to delete. Unreferenced deletion cascades into specs and discount history. Catalog screens know about is_active, but the editor does not offer retirement.

**Acceptance check** — Archive discontinued SKUs, exclude them from new orders and preserve their history. Check brand and series removal with sold and unsold items.

### C11 · Some maintenance tools cannot run from this checkout as documented

**P2** · Code · [compare_catalogs.py:5](scripts/compare_catalogs.py#L5) · [generate_csv.py:4](scripts/generate_csv.py#L4) · [migration_script.dart:4](scripts/dart/migration_script.dart#L4) · [clean_empty_orders.dart:3](scripts/dart/clean_empty_orders.dart#L3) · [import_csv.dart:7](scripts/dart/import_csv.dart#L7) · [import_csv.dart:56](scripts/dart/import_csv.dart#L56)

Python utilities and the Dart migration target another developer’s absolute paths. Other scripts reference a missing relative lib directory, placeholder config or CSV locations outside data. Some parse comma-separated fields with a simple split. The cleanup script includes sample-looking login literals whose validity was not tested.

**Acceptance check** — Separate obsolete tools from supported commands. Require explicit environment selection and a dry run. Use proper CSV decoding and managed credentials. Confirm any sample credentials are inactive.

## Architecture, operations and delivery

### R01 · Large datasets can silently disappear from business calculations

**P1** · Check · [kpi_dashboard_screen.dart:29](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L29) · [credit_limit_helper.dart:17](jay_polymers_app/lib/core/config/credit_limit_helper.dart#L17) · [tally_payment_sync.dart:58](jay_polymers_app/lib/core/tally/tally_payment_sync.dart#L58) · [order_history_screen.dart:32](jay_polymers_app/lib/features/rep/screens/order_history_screen.dart#L32) · [tally_sync_screen.dart:45](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L45) · [catalog_import_screen.dart:117](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart#L117)

Dashboard totals, credit exposure, outstanding payments, order history, customer sync and import deduplication all read a single response. The [default select limit is 1,000](https://supabase.com/docs/reference/dart/select). Variant sync does page but sorts only by non-unique name. The configured limit and live volumes are unknown.

**Acceptance check** — Compare API totals against independent database totals past the actual cap. Aggregate on the server and page lists by stable keys. Include equal names and older open orders.

### R04 · Business operations have no durable event history

**P1** · Code · [SQL 001:112](supabase/migrations/001_initial_schema.sql#L112) · [SQL 006:9](supabase/migrations/006_credit_and_payments.sql#L9) · [SQL 008:23](supabase/migrations/008_tally_integration.sql#L23) · [order_queue_screen.dart:23](jay_polymers_app/lib/features/accountant/screens/order_queue_screen.dart#L23) · [order_detail_screen.dart:392](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart#L392)

Orders store mutable status, amount, timestamps and the last Tally error. There is no receipt ledger, posting attempt history, record of who finalized or changed payment, or independent reconciliation log in these migrations. The queue rebuilds Order without sync status or error fields.

**Acceptance check** — Make an interrupted posting, prior manual payment, subsequent reversal and actor traceable. Surface exceptions in a recoverable accounting queue with correlation IDs.

### R06 · Installation instructions yield inconsistent databases

**P1** · Code · [README.md:172](README.md#L172) · [ADMIN_HANDOVER_GUIDE.md:65](ADMIN_HANDOVER_GUIDE.md#L65) · [ARCHITECTURE.md:433](ARCHITECTURE.md#L433) · [fix_customer_orders_rls.sql:11](scripts/sql/fix_customer_orders_rls.sql#L11) · [SQL 005:30](supabase/migrations/005_schema_sync_and_security.sql#L30)

README stops at migration 004. The app needs 005–011, including approval, customer orders, Tally, payment and settings fields. The role hook requires activation. An old standalone SQL fix can replace the newer customer ownership check. The handover mentions all migrations but omits full bootstrap checks.

**Acceptance check** — Rehearse a clean deployment and upgrade with a verified migration list, role hook, first authorized admin, replication, storage and both functions. Keep deprecated SQL out of the rollout path.

### R07 · Android release builds use debug signing

**P1** · Code · [build.gradle.kts:37](jay_polymers_app/android/app/build.gradle.kts#L37)

The release build type selects the debug signing configuration. There is no separate release identity configured in this file.

**Acceptance check** — Verify the release signer and update path for the intended client distribution before installing a production build.

### R02 · The live queue depends on an undocumented deployment step

**P2** · Check · [order_queue_screen.dart:18](jay_polymers_app/lib/features/accountant/screens/order_queue_screen.dart#L18) · [order_history_screen.dart:18](jay_polymers_app/lib/features/rep/screens/order_history_screen.dart#L18) · [kpi_dashboard_screen.dart:29](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L29) · [kpi_dashboard_screen.dart:120](jay_polymers_app/lib/features/admin/screens/kpi_dashboard_screen.dart#L120)

The accountant queue uses a stream but the migrations do not configure publication of orders. [Supabase stream documentation](https://supabase.com/docs/reference/dart/stream) describes the replication requirement. History and Overview are one-shot reads even where described as live.

**Acceptance check** — Verify a second device receives submission and status changes, including after reconnect. Provide refresh and stale indicators where data is fetched once.

### R03 · Several hot paths make one request per record

**P2** · Code · [order_queue_screen.dart:40](jay_polymers_app/lib/features/accountant/screens/order_queue_screen.dart#L40) · [tally_sync_screen.dart:110](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L110) · [generate_invoice_screen.dart:166](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L166) · [variant_list_screen.dart:14](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L14) · [variant_search_screen.dart:24](jay_polymers_app/lib/shared/screens/variant_search_screen.dart#L24)

Queue rows request customer and rep names separately. Sync loops write each stock row individually. Billing launches one concurrent update per line. Catalog queries transfer and sort all historical discounts in the client. Long lists increase latency and partial-failure exposure.

**Acceptance check** — Measure query counts on a realistic catalog and large order. Return current rates and permitted names in projections. Batch related writes with bounded retries.

### R05 · One business rule is implemented separately in many screens

**P2** · Code · [cart_screen.dart:34](jay_polymers_app/lib/features/rep/screens/cart_screen.dart#L34) · [customer_cart_screen.dart:34](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L34) · [sync_service.dart:18](jay_polymers_app/lib/core/db/sync_service.dart#L18) · [generate_invoice_screen.dart:71](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L71) · [models.dart:358](jay_polymers_app/lib/shared/models/models.dart#L358) · [generate-invoice:94](supabase/functions/generate-invoice/index.ts#L94)

Checkout is duplicated across carts and offline replay. Pricing is independently implemented in Dart models, screens, PDF, Tally, payments and TypeScript. Thirty-six handwritten Dart files directly query Supabase tables. Billing orchestration depends on a widget and providers defined by other screens.

**Acceptance check** — Keep one authoritative order command and immutable invoice calculation. Share transport-independent representations and compare every renderer against the same fixtures. Keep screen state out of durable work.

### R08 · Local, test and client environments are easy to confuse

**P2** · Code · [app_config.dart:11](jay_polymers_app/lib/core/config/app_config.dart#L11) · [upload_catalog.js:6](scripts/upload_catalog.js#L6) · [project-ref:1](supabase/.temp/project-ref#L1)

Flutter defaults to a concrete Supabase project, the direct SQL uploader names a project and linked project metadata is tracked. Missing launch options can target a shared backend. The embedded key has the anon role. I found no evidence here of a leaked service key.

**Acceptance check** — Require explicit deployment targets for administrative tools and make test builds visibly distinct. Confirm target before any import. Keep local linkage artifacts out of source control.

### R09 · The documented Flutter setup is inconsistent

**P2** · Code · [README.md:91](README.md#L91) · [README.md:145](README.md#L145) · [pubspec.yaml:6](jay_polymers_app/pubspec.yaml#L6) · [local_database.dart:6](jay_polymers_app/lib/core/db/local_database.dart#L6) · [main.dart:22](jay_polymers_app/lib/main.dart#L22)

The README advertises Chrome and a Flutter 3.10 minimum. There is no web runner in the checkout, startup imports native Drift and dart:io, and the project asks for Dart ^3.10.4. Documented toolchain numbers conflate Flutter and Dart.

**Acceptance check** — Pin and document a tested toolchain and supported platforms. Build the Android and Windows targets on clean machines.

### R10 · CI does not exercise the client’s critical workflows

**P2** · Code · [ci.yml:14](.github/workflows/ci.yml#L14) · [widget_test.dart:9](jay_polymers_app/test/widget_test.dart#L9) · [tally_test.dart:76](jay_polymers_app/test/tally_test.dart#L76) · [app_settings_test.dart:51](jay_polymers_app/test/app_settings_test.dart#L51)

CI runs Flutter analysis and tests only. The 19 existing tests cover helpers, calculations, cart operations and PDF signatures. There is no migrated database role matrix, function test, Tally contract, end-to-end checkout or release build check. PDF assertions cannot detect incorrect tax or identity.

**Acceptance check** — Make role isolation, amount parity, concurrent posting, interrupted sync, malformed reports and representative release builds repeatable gates. The diagnostic probes in this review intentionally demonstrate existing faults.

### R11 · User-facing errors can be hidden or misclassified

**P2** · Code · [customer_manager_screen.dart:29](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L29) · [login_screen.dart:48](jay_polymers_app/lib/features/auth/login_screen.dart#L48) · [generate_invoice_screen.dart:56](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L56) · [generate_invoice_screen.dart:64](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L64) · [generate_invoice_screen.dart:191](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart#L191)

The rep-onboarded customer query turns any failure into an empty list. Login labels unexpected failures as invalid credentials. Several UI actions show raw exceptions. A printing error after finalization is caught by the same handler as a failed posting.

**Acceptance check** — Show the actual stage and a safe recovery action. Distinguish empty lists, permission issues, connection failures, committed invoices and failed printing without exposing raw service responses.

### R12 · Uploaded assets and stored orders have no cleanup lifecycle

**P2** · Code · [brand_list_screen.dart:270](jay_polymers_app/lib/features/admin/screens/brand_list_screen.dart#L270) · [series_list_screen.dart:322](jay_polymers_app/lib/features/admin/screens/series_list_screen.dart#L322) · [offline_repository.dart:188](jay_polymers_app/lib/core/db/offline_repository.dart#L188) · [local_database.dart:52](jay_polymers_app/lib/core/db/local_database.dart#L52)

Replacing brand or series images creates timestamped files without removing superseded or failed uploads. Successful offline sync retains customer names and commercial lines indefinitely in the shared local database.

**Acceptance check** — Define retention and cleanup by data type. Verify removal of orphan images and local copies after confirmed sync without deleting business history or pending work.

## What still needs a staging environment

1. Compare the deployed schema, grants, token hook, Storage policies and replication with migrations 001–011. Run the role and ownership matrix with synthetic accounts, including disabled and reassigned staff.
2. Use a separate Tally test company with representative configuration. Compare voucher IDs, bill references, company and ledger identity, taxes, amounts and printed data after creation, timeout, retry, payment, reversal and cancellation.
3. In an authorized reconciliation, compare already issued app records with the matching Tally company. Prioritize synthetic invoice numbers, duplicate references, paid orders with open bills, missing PDFs, empty headers and offline drafts. Preserve evidence before changing data.
4. Exercise Windows and Android on realistic networks and at production-like volumes. Include restart mid-order and mid-post, two concurrent accountants, more than one API page of orders and a shared device changing accounts.
