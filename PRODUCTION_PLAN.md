# Jay Polymers production readiness plan

**Proposed implementation sequence** · Windows and Android · Baseline `008313d` and the audited local changes

[85-item implementation tracker](REMEDIATION_TRACKER.md) · [Audit and source locations](AUDIT.md) · [Reproduction evidence](AUDIT_CHECKS.md) · [Cutover](#production-cutover) · [Release decision](#release-decision)

## Recommended approach

Keep Flutter, Riverpod, Drift, Supabase and the existing TallyPrime XML integration. Replace the risky operations one workflow at a time. Start with safeguards for payments, invoice identity, access and offline data. Move financial decisions into transactional database commands. Put one controlled Windows component in charge of sending vouchers to the correct company.

The business objective is **one approved order, one original invoice, one verified Tally voucher in Tally mode, and one recoverable record of every payment and correction**. The app must know which steps succeeded even if the accountant closes the screen, a printer fails or the connection drops.

Implementation has started in [Phase 0](PHASE_0.md). Local safeguards and rehearsal results are recorded separately from release verification. All 85 tracker items remain open. The actual deployed schema, client device fleet, Tally configuration and existing balances still need verification. The plan preserves the existing workflows while deliberately changing unsafe behavior such as silently switching issuer or calling a missing bill paid.

## Delivery map

The phase number is the recommended order for one developer. The tracker assigns each issue once to its **final verification phase**. Work on blocking risks starts in phases 0 and 1, even when proving the full fix requires later phases.

| Phase | Focus | Depends on | Primary lead | Findings | Effort in days |
| --- | --- | --- | --- | ---: | ---: |
| [0](#phase-0) | Baseline and containment | Start | Release | [3](REMEDIATION_TRACKER.md#phase-0) | 3–5 |
| [1](#phase-1) | Immediate safeguards | 0 | Backend | [8](REMEDIATION_TRACKER.md#phase-1) | 5–8 |
| [2](#phase-2) | Accounts and settings | 1 | Backend | [10](REMEDIATION_TRACKER.md#phase-2) | 6–10 |
| [3](#phase-3) | Orders, pricing and credit | 2 | Backend | [13](REMEDIATION_TRACKER.md#phase-3) | 10–16 |
| [4](#phase-4) | Offline orders and carts | 3 | Flutter | [7](REMEDIATION_TRACKER.md#phase-4) | 6–10 |
| [5](#phase-5) | Tally connection and master data | 2, 3 for totals | Integration | [7](REMEDIATION_TRACKER.md#phase-5) | 7–12 |
| [6](#phase-6) | Invoice issuance and recovery | 3, 5 | Integration | [11](REMEDIATION_TRACKER.md#phase-6) | 10–16 |
| [7](#phase-7) | Payments, stock and corrections | 3, 5, 6 | Integration | [6](REMEDIATION_TRACKER.md#phase-7) | 8–14 |
| [8](#phase-8) | Catalog and bulk changes | 2, 3 | Data | [10](REMEDIATION_TRACKER.md#phase-8) | 6–10 |
| [9](#phase-9) | Operations and scale | 4, 6, 7, 8 | Backend | [7](REMEDIATION_TRACKER.md#phase-9) | 5–9 |
| [10](#phase-10) | Migration rehearsal and rollout | 0–9 | Release | [3](REMEDIATION_TRACKER.md#phase-10) | 6–10 |
| **Total** | | | | **85** | **72–120** |

**Sizing assumption.** Allow roughly **72–120 focused engineering days**, about 15–24 five-day weeks for one experienced full-time developer. Treat this as a preliminary sizing estimate. It assumes one business, one primary Tally company and Windows host, the current four roles, a usable representative test company, and timely accounting review. It excludes waiting for access, extensive historical repair, new Tally customization, additional platforms and the production observation window. Re-estimate after phases 0 and 5 using real volumes, topology and XML samples.

Phases 3 and 5 can start after phase 2 once the data contracts are agreed. Phase 5 needs the phase 3 calculation for final balance tests. Phases 4 and 8 can proceed alongside 5 and 6. Begin CI, signing, audit events, monitoring and rollback work in phase 0. Their later phases verify the complete result. Phase 7 depends on confirmed invoice identities from phase 6. Production rollout waits for the full set of gates.

### Immediate protection for the 11 blockers

| Audit IDs | First safe behavior in phases 0–1 | Permanent proof |
| --- | --- | --- |
| B01 | Allow payment comparisons only. Disable automatic and legacy balance updates based on missing rows. | Phase 7 proves positive receipt evidence and reversals. |
| B02, B03 | Check active membership and order ownership for database and file access. | Phase 1 passes the role and private-file matrix. Repeat after the phase 2 identity migration. |
| B04 | Reject unauthorized assignments, invalid starting fields and inconsistent line inputs. Hold new orders for review if legacy clients cannot provide safe submissions. | Phase 3 proves authoritative pricing and atomic acceptance. |
| B05, B07, B08, B10 | Limit issuance to the supervised sender, require verified identity and hold unconfirmed attempts. If this cannot be enforced, suspend app posting for the affected company. | Phase 6 proves concurrency, uncertain-delivery recovery and one verified voucher. |
| B06 | Require explicit issuer selection. Reject standalone requests for Tally-mode orders. | Phase 1 passes configuration failure tests. Repeat after phase 6 replaces issuance. |
| B09 | Preserve local lines and stop automatic acknowledgment on a header match. | Phase 4 proves upgrade and interrupted replay using the phase 3 receipt. |
| B11 | Protect finalized orders from stale discount, chit and invoice actions. Require nonempty lines. | Phase 6 proves the full state transition and reprint matrix. |

## What users must still be able to do

| Existing workflow | Compatibility test |
| --- | --- |
| Admin and accountant | Use the existing navigation, settings, catalog, standard discounts, permitted master setup, reporting and team functions. Verify agreed role boundaries and clear explanations for restricted actions. |
| Sales representative | Select an assigned dealer, use Create & Order when permitted, browse, search, edit quantities, submit with or without connectivity and see the correct customer history. |
| Customer | Register, receive approval, browse eligible prices, place and repeat orders, track progress and obtain only authorized PDFs. |
| Warehouse and accounts | Open the queue, generate and reprint a price-free chit, skip the chit only when allowed, apply discounts, issue the invoice and print again without changing it. |
| Tally mode | Keep the existing company, voucher type, numbering behavior, unit and ledger mappings. Issue through Tally and show its confirmed number, date and totals. Preserve master, stock and payment sync with visible exceptions. |
| Standalone mode | Retain intentionally configured standalone issuance, including its own number series and seller profile. A connection failure or loading state cannot enable it. |
| Existing records | Old references, issued PDFs, order history and authorized downloads remain usable. Migration never reissues an invoice or posts historical orders automatically. |

Capture these as upgrade and regression scenarios before moving each workflow. Test all applicable screens on Android and Windows. Cover both sides of the existing 800-pixel layout breakpoint, actual printing and reconnect behavior. Record the intended changes in the handover guide so staff can distinguish “waiting for Tally” from “safe to retry”.

## Target architecture

```mermaid
flowchart TD
    UI["Flutter role screens and Riverpod"] --> REP["Shared repositories and typed operations"]
    REP --> LOCAL["Drift scoped drafts, catalog cache and outbox"]
    LOCAL -->|Replay same request| REP
    REP -->|Authenticated commands and scoped reads| DB["Supabase Postgres"]
    DB --> ORD["Orders, frozen prices and credit commitments"]
    DB --> JOB["Invoice jobs, receipts and event history"]
    WIN["Company-side Windows connector"] -->|Claim work and return verified results| JOB
    WIN <-->|Existing local XML interface| TALLY["TallyPrime"]
    DOC["Document worker and Edge Functions"] -->|Read confirmed snapshot and record artifact| DB
    DOC --> PDF["Private Storage"]
    REP -->|Authorized reprint by invoice ID| DOC
```

The database box includes orders, jobs, events and receipts. External components use authenticated commands to reach those records. Network calls to Tally, PDF rendering and printer interaction never run inside an open order transaction.

| Concern | Proposed owner and contract |
| --- | --- |
| Authentication and data access | Supabase Auth establishes identity. Current active membership and dealer assignment govern each read and command. Row-level security, grants, functions and Storage follow the same scope. |
| Pricing and credit | PostgreSQL owns a versioned quote calculation, immutable monetary snapshots and serialized dealer exposure. Clients display the result. An offline estimate is marked provisional. |
| Order submission | One operation for rep, portal and replay. A request ID identifies one frozen payload and principal. Returns the committed order ID, version, accepted basket identity, line count and totals. |
| Invoice issue | One durable issuance request selects the configured issuer. A Tally-backed record requires verified voucher evidence. Standalone numbering is internal. Document creation is separately retryable. |
| Tally communication | Reuse and test the XML builder and parser from [tally_client.dart](jay_polymers_app/lib/core/tally/tally_client.dart). Prefer a small Windows worker on the Tally host that claims authorized work over an outbound secure channel. Only this component sends XML. |
| Receipts and stock | Tally supplies verified external facts for the connected company. The app records source IDs, allocations and reversals. Local unposted commitments remain distinguishable from stock movement already reflected in Tally. |
| Audit and support | Append events with request, company, order, actor, device or worker, revision, stage, timestamps and outcome. Keep sensitive payloads out of ordinary logs. Make unresolved work visible to authorized operators. |

**Host assumption.** Verify whether the client can operate the Windows worker and whether Tally is available in its intended user session. If a separate installation is impractical, embed the same worker in one designated Windows app with a clear online indicator. The queue and recovery protocol stay identical. A closed workstation delays issuance. Ordinary Android devices can request and monitor it without opening the Tally port. No direct phone-to-Tally or cloud-to-localhost dependency is required.

### Proposed code and data boundaries

Use these as starting names for implementation. Keep the current screens and introduce each operation alongside its replacement tests.

| Change area | Existing entry points | Proposed durable contract |
| --- | --- | --- |
| Roles and policy | [Auth](jay_polymers_app/lib/core/auth), [settings](jay_polymers_app/lib/core/config), [database policies](supabase/migrations/002_rls_policies.sql) | Active dealer memberships, staff grants, company connections and versioned settings. Resolve permissions from the authenticated principal on each protected command. |
| Orders and quote | [Rep cart](jay_polymers_app/lib/features/rep/screens/cart_screen.dart), [customer cart](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart), [discount editor](jay_polymers_app/lib/features/accountant/screens/apply_discount_screen.dart) | `quote_order`, `submit_order` and `apply_discounts` share a money calculation. Persist scoped request receipts, line snapshots, order revisions and dealer commitments. |
| Offline recovery | [Local repository](jay_polymers_app/lib/core/db/offline_repository.dart), [cart state](jay_polymers_app/lib/features/rep/providers/cart_provider.dart) | A scoped local outbox calls `submit_order` and `get_submission_receipt`. No separate offline insert implementation. |
| Issuance | [Invoice screen](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart), [invoice function](supabase/functions/generate-invoice/index.ts), [chit function](supabase/functions/generate-chit/index.ts) | `request_invoice` freezes one approved revision and creates a durable job. A designated worker can claim, record the start of a send and submit confirmation. Document jobs reference the confirmed snapshot. |
| Reconciliation | [Tally sync](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart), [payments](jay_polymers_app/lib/core/tally/tally_payment_sync.dart), [order detail](jay_polymers_app/lib/features/accountant/screens/order_detail_screen.dart) | Stage source runs, verified master mappings, receipt allocations, reversal links, stock observations and discrepancies. Apply validated runs atomically by source identity. |
| Catalog | [Import](jay_polymers_app/lib/features/admin/screens/catalog_import_screen.dart), [bulk editor](jay_polymers_app/lib/features/admin/screens/bulk_pricing_screen.dart) | Stage, preview, approve and publish a version. Use the same scope and audit contract for one SKU, a series and a bulk operation. |

Every mutation gets an actor from authenticated context, a business scope, a request ID and an expected revision where applicable. Return a stable result or typed conflict with a support ID. Make the business change and its audit event in one transaction. Use constraints to enforce unique request identities and original issuances. Maintain consistent lock ordering for dealer, order and stock rows. Grant each caller only the operations it needs. Store transition history separately from the current status projection.

## Compatibility and migration rules

1. **Expand first.** Check the deployed migration history against [001–011](supabase/migrations). Add new migrations after the verified head. Keep existing order IDs, role routes, line snapshots, invoice numbers, URLs, enums and response fields readable. Add new states in separate records until old clients are retired.
2. **Backfill with evidence.** Run a read-only inventory, take recoverable backups, rehearse against a copy, then use small restartable batches with before-and-after counts and totals. Leave unknown facts unresolved. Never reconstruct a historical invoice from today’s GST or prices.
3. **Shadow reads only.** Compare old and new totals, XML payloads, queries and PDFs on the same approved samples. Disable external mutations in shadow mode. Never send the comparison voucher or issue a second number. Investigate differences against the approved business outcome rather than blindly matching a known bug.
4. **Replace one writer at a time.** Introduce versioned operations, migrate the supported UI, then revoke the replaced direct writes at the coordinated switch. Server-side capability flags control order acceptance, invoice creation, payment application, master updates and import separately. A flag change never changes the issuer of an in-flight job.
5. **Control older clients.** Inventory every installed version and its pending data. Require the compatible build for protected writes. Older clients can retain approved reads or show an upgrade message. Because the current Flutter app can send XML directly, database flags alone cannot stop legacy voucher creation. Remove legacy access to the Tally endpoint, including same-host instances, and verify it before enabling the new sender.
6. **Contract last.** Retire old columns, functions and preferences only after verified upgrade coverage, signed-off reconciliation and the rollback window. Avoid automatic downgrades of migrated Drift files. Keep a compatible rescue build and documented export path.

### Data that must survive

| Existing data | Migration and verification |
| --- | --- |
| Customers and profiles | Map the existing auth UUID where verified. Introduce a membership link for existing manually created dealers. Queue duplicate dealers, inactive profiles with unclear status and conflicting ledger mappings for review. Keep historical foreign keys. |
| Orders and line items | Catalogue empty headers, duplicate local IDs, orphaned or inconsistent lines and discount semantics by issuer. Backfill only unambiguous request identities. Apply scoped uniqueness after conflicts have been isolated. |
| Issued invoices | Match business, company, period, voucher type, verified external ID, buyer, number and totals against Tally and the original PDF. Preserve both legacy reference and verified mapping. Mark placeholders, short-reference collisions or missing originals for accounting review. |
| Payments and credit | Compare all invoices including PAID with receipts, reversals and outstanding allocations. Establish signed-off opening balances. Flag discrepancies without overwriting historical records or releasing disputed credit. |
| Drift schema v1 and preferences | Back up the database and old cart before migration. Preserve all local lines, including locally acknowledged orders with incomplete remote data. Do not assign an ownerless draft to the next login. Resolve it with verified ownership and a remote match. |
| Catalog and stock | Retain variant IDs, linked order lines, rate history, unit relationships and old master references. Resolve conflicting SKUs before adding uniqueness constraints. Stock without a verified source time stays unknown. |
| Private documents | Inventory paths and available file digests. Bind objects to owning order or invoice IDs. Preserve original bytes, expire old access links as applicable and test downloads across roles. |

## Phase 0

**Baseline and containment.** Establish a reproducible starting point and protect the client’s current records.

[Open the 3 acceptance checks](REMEDIATION_TRACKER.md#phase-0) · `C01` `R08` `R09`

1. Record the actual app builds, environments, deployed migrations, grants, auth hook, Storage policies, replication, Tally release and company, voucher numbering, ledger configuration, bill-wise settings, financial periods, printer targets and device owners. Compare them with the repository. Preserve the existing local workspace changes separately.
2. Separate local, staging and production endpoints and credentials. Pin the tested SDK and dependency resolution. Verify the Android signer and existing installation upgrade path now. Establish a standalone Tally **test company** with representative configuration, synthetic dealers and no path to live books.
3. Rehearse restoration of database, private files, Tally backup and a device carrying pending work. Compare record counts, invoice identifiers, balances, PDF availability and local line counts before and after. Establish recovery time and acceptable data-loss targets with the owner.
4. Preserve [the existing test baseline](AUDIT_CHECKS.md). Convert the 12 probes into safe expected outcomes, initially tracked as known failures against the old implementation. Keep separate tests for known-good behavior. Remove destructive scripts from supported workflows and start a read-only discrepancy register.
5. If the app is live, recommend an immediate operating precaution. Pause automatic payment writes and destructive catalog jobs, identify a single authorized billing operator, and check Tally before retrying uncertain posts. Preserve unfinished offline work. If there is no safe path to verify a transaction, hold that action and continue drafts and verified reprints.

**Exit** — Both existing targets run against isolated data, a restore has been demonstrated, the role and workflow matrix exists, and the client’s actual Tally contract and outstanding exceptions are documented.

**Recovery** — No production schema switch. Keep the baseline builds and backup manifests. Keep unsafe automation paused while the safer path is being proved.

## Phase 1

**Immediate safeguards.** Deliver the smallest protective patch before restructuring the app.

[Open the 8 acceptance checks](REMEDIATION_TRACKER.md#phase-1) · `B02` `B03` `B06` `F03` `A05` `A07` `T13` `T14`

1. Fix the authenticated access boundary in [migration 005’s successors](supabase/migrations/005_schema_sync_and_security.sql), the token hook, views, both functions and private Storage. Enforce current active membership on protected operations. Test existing authorized invoice access before tightening the policy. Replace default-to-employee handling with explicit resolution.
2. In [invoice generation](jay_polymers_app/lib/features/accountant/screens/generate_invoice_screen.dart) and [the standalone function](supabase/functions/generate-invoice/index.ts), block issuance until the authorized issuer, business settings, eligible status and lines are verified. Guard the chit and discount actions against invalid transitions. Remove placeholder numbers and never accept a short reference alone.
3. Make payment sync preview-only until phase 7. Reject invalid or incomplete responses, wrong companies and missing balances. Apply the same operation switches to Overview and Master Sync. For uncertain sends, show “Check Tally before retrying” and prevent another automatic submission.
4. In [offline replay](jay_polymers_app/lib/core/db/sync_service.dart), stop clearing incomplete orders or submitting unowned work. Preserve drafts in review. Add an early server-side order and line integrity check. Restrict legacy posting to a supervised path until the permanent controls are ready.
5. Add the relevant regression tests to CI with the patch. Validate against active admin, rep, accountant, assigned and unrelated customer, pending, disabled, and demoted users. Include a session issued before a role change.

**Exit** — No simulated XML error writes a payment, no unknown config produces an invoice, no cross-customer PDF access succeeds and no incomplete order is acknowledged. The protected actions work for intended users. This gate permits only the verified safeguards to ship. It does not approve unattended billing.

**Recovery** — Disable the affected action and retain the permission fixes and evidence. Use a compatible patch for valid workflows. Never restore broad access or infer payments to make an error disappear.

## Phase 2

**Accounts and settings.** Give each workflow a reliable business identity and policy version.

[Open the 10 acceptance checks](REMEDIATION_TRACKER.md#phase-2) · `A01` `A02` `A03` `A04` `A06` `A10` `A11` `A12` `A13` `T06`

1. Add a dealer-to-login membership table, lifecycle states, trusted staff invitations, first-admin setup and last-admin protection. Keep existing IDs as compatibility keys. Resolve inactive records and duplicate signups through an admin review queue.
2. Implement Create & Order for permitted reps through an atomic customer and assignment operation. Expose a scoped rep display name and approved aggregates for the accountant. Move mapping and stock updates behind narrow, checked operations.
3. Establish business and company configuration records with one active version, compare-and-set saves and change history. Separate administrative policy changes from delegated daily operations. Save decimal settings without precision loss.
4. Update signup, approval refresh, role routing, team and customer screens. Preserve the accountant’s approved settings access. Test new and existing dealer invitations without splitting credit or order history.

**Exit** — A role-by-operation matrix passes at the UI, API and document layers. Old and newly linked customers see the expected orders. Concurrent settings edits cannot silently overwrite each other.

**Recovery** — Pause invitations and settings edits. Keep the approved membership mapping and last validated policy. Reverse a verified mistaken link through an audited correction without reassigning historic order IDs.

## Phase 3

**Orders, pricing and credit.** Make all ordering channels use one transaction and one calculation.

[Open the 13 acceptance checks](REMEDIATION_TRACKER.md#phase-3) · `B04` `F01` `F04` `F05` `F06` `F07` `F08` `F09` `F10` `F13` `F14` `A09` `O01`

1. Agree on money rules with the accountant. Define exact decimal precision, line rounding, tax splitting, order discount allocation, final rounding and presentation. Include mixed rates, exemption, missing supply data, order and line discounts, package sizes, effective dates and buyer-specific terms. Store output in fixed decimals or integer minor units. Keep fractional precision until the agreed rounding point.
2. Add a versioned quote and immutable line snapshots. Separate estimate, accepted price and issued amounts. Store business date, supply details, HSN, units, MRP, discount components, taxable amount, tax by component, round-off and final payable. Preserve the original accepted amounts when an invoice revision is approved.
3. Use one submission command for both carts and replay. Persist a scoped request ID with a fingerprint of the frozen basket. Lock the dealer exposure, validate identity and active items, resolve prices, verify credit and portal rules, insert header and lines, reserve exposure and append the event in one transaction. Repeat requests return the original receipt. Changed contents under an existing ID produce a conflict.
4. Save discounts and the resulting exposure in a second atomic, revision-checked operation. Test the configured chit requirement and permit the existing skip path only when allowed. On changed terms return a clear review screen and preserve the draft.
5. Replace calculations in the two carts, order details, preview and KPI views with the shared output. Protect old issued records from recalculation. Start with a comparison report on staging and retire direct header and line writes when every supported writer is ready.

**Exit** — ₹100 at a configured 12% is ₹112 payable across views. Two stackable 10% discounts on ₹100 yield ₹81 before tax. ₹118 fails a ₹110 limit. Two concurrent orders cannot consume the same available credit. A dropped response followed by retry yields exactly one complete order.

**Recovery** — Pause new acceptance if any parity, ownership or credit check fails. Preserve queued requests and committed receipts. Restore the previous compatible read projection and correct any recorded exposure through linked events.

## Phase 4

**Offline orders and carts.** Preserve the original customer and basket across login changes, lost connections and app upgrades.

[Open the 7 acceptance checks](REMEDIATION_TRACKER.md#phase-4) · `B09` `O02` `O03` `O04` `O05` `O06` `O07`

1. Upgrade [Drift schema v1](jay_polymers_app/lib/core/db/local_database.dart) with explicit migrations for scoped carts, immutable submissions, retry metadata and catalog freshness. Partition by backend, business, user and dealer. Separate the current draft from an in-flight revision.
2. Persist the submission locally before networking. Use the same request through queued, sending, confirmed, needs-review and retryable states. Acknowledge only a matching complete server receipt. Recover after an uncertain response by querying the request ID.
3. Trigger work after qualified login, startup, app resume, reconnect and manual retry. Back off transient errors, isolate invalid records and show pending work and safe next actions. Never submit a previous account’s queue.
4. Wire cached authorized dealers, catalog and prices to field browsing. Define a maximum offline access window with the business. Show stale data and provisional pricing. Offline changes cannot guarantee current approval, stock or credit until server acceptance.

**Exit** — Upgrade a populated v1 device, disconnect, restart, switch accounts and replay. Confirm line-by-line preservation, no cross-user disclosure, continued progress past a rejected draft and no duplicate submission.

**Recovery** — Suspend the outbox and expose protected export and review for its owner. Keep the pre-migration copy. Use a forward-compatible rescue build. Do not reinstall over unexported drafts.

## Phase 5

**Tally connection and master data.** Establish a verified connection before moving the posting workflow.

[Open the 7 acceptance checks](REMEDIATION_TRACKER.md#phase-5) · `T05` `T07` `T08` `T09` `T10` `T11` `T12`

1. Extract [the current XML client](jay_polymers_app/lib/core/tally/tally_client.dart) behind a small Dart interface for connection checks, company identity, masters, voucher lookup and creation, stock, bills, allocations and receipts. Build representative fixtures from sanitized test-company exports, including large and malformed responses. Document fields actually available on the client’s installation.
2. Introduce the company-side worker in read-only mode. Pair it to one approved environment and company. Use a narrow, revocable worker identity, authenticated outbound requests, heartbeat monitoring and a controlled endpoint. Do not distribute privileged database credentials with the app. Bind access to the local Tally interface to approved hosts and processes.
3. Verify identity and period at onboarding, before each write and during readback. A successful network response alone does not establish company readiness. Compare customer ledgers, stock masters, stable identifiers, GSTIN, ledger group, HSN, unit, conversion and last source timestamp. Record conflicts. Do not auto-merge on name.
4. Keep authorized Verify/Create Ledgers, Auto-Match, manual mapping, unlink, Push Unmapped and Stock Sync. Add per-record preview, explicit approval where ambiguous, checked affected counts and readback. Separate master creation from issuing invoices. Verify balanced XML, including a mandatory adjustment whenever the selected rounding policy requires one.
5. Prove, in the test company, how to store and recover a unique external reference and how a sale links to bill allocations and receipts. If a field is unavailable or truncated, choose a supported, collision-checked alternative and test it. Unreliable lookup blocks unattended retry.

**Exit** — The accountant approves sample ledger, item, unit and company matches. Wrong-company, revoked-worker and stale-mapping tests fail safely. Neither read-only comparison nor a second worker creates a voucher. Record the confirmed XML contract.

**Recovery** — Revoke or stop the worker, keep mappings read-only and retain prior versions. Review external master changes individually. Never delete a master just because a later step failed.

## Phase 6

**Invoice issuance and recovery.** Replace the current screen-driven sequence with a durable operation.

[Open the 11 acceptance checks](REMEDIATION_TRACKER.md#phase-6) · `B05` `B07` `B08` `B10` `B11` `T02` `F02` `F11` `F12` `F15` `A08`

1. Introduce an issuance request, attempt journal and immutable invoice snapshot. Enforce at most one original per order and unique confirmed identities in their verified company, period and type scope. A legitimate correction has its own linked record. Persist the approved quote, target issuer, connection version and durable reference before contacting Tally.
2. Validate the order revision, nonempty accepted lines, permissions, credit, required chit, seller and mappings. Create the issuance request and freeze the order in one short database transaction. A double tap or competing accountant receives the same job. Protect the legacy functions against reopening or renumbering the order.
3. Implement the state transitions below. A worker claim is time limited and versioned. Authorize the send boundary exactly once per attempt. A failed or lost acknowledgment after possible delivery goes to reconciliation. A replacement worker may look up evidence but cannot immediately repeat the send.
4. Persist the confirmed voucher, business date, allocations and totals before generating the PDF. Use a deterministic object key for that invoice and revision. Record the file identity and integrity check. A failed print or upload retries that stage without issuing another invoice. Preserve original documents for reprints.
5. Route explicit standalone issuance through the same validation and immutable snapshot. Allocate one non-truncating, unique number under the approved series and period. Standalone issues never enter Tally posting by accident. Both renderers must honor approved seller, rates, rounding and supported settings.
6. Add customer-safe progress, authorized accounting exceptions and retry actions. Preserve the existing queue and invoice labels using the compatibility projection. Display “Voucher confirmed, PDF pending” separately from a completed printable invoice.

| State or event | Allowed next action | Forbidden shortcut |
| --- | --- | --- |
| Ready to issue | Reserve or return the existing request. Confirm the selected issuer. | A second original for the same order |
| Queued, no send started | One valid worker claims it. After verified pre-send failure the work can return to the queue. | Concurrent sends or company switching |
| Send started | Record intent durably before the external call, then verify the response and read back the voucher. | Holding a database transaction open over HTTP |
| Outcome unknown | Look up the exact identity, compare all business fields and retain evidence. A timeout or expired claim alone never drives another Create. | Synthetic numbering, blind retry or switching to standalone |
| Mismatch or ambiguous result | Hold for accounting review. Resolve existing external records before authorizing any new attempt. | Matching by the first short reference or party name |
| Confirmed | Save verified ID, actual number, voucher date, type, party, full reference, line amounts, tax, total and bill link. Enqueue the document. | Marking a guessed number as posted |
| Document ready | Publish the original file and permit authorized download, printing and dispatch. | Regenerating from mutable catalog or current date |
| External edit or cancellation | Open a discrepancy and link an authorized correction or reversal. | Rewriting history or deleting the original |

A database transaction cannot guarantee a single external effect across a lost network response. **If the connector cannot prove whether Tally applied a request, the safe outcome is a visible hold.** Before a new send, stop the old sender, establish what occurred in the target company and record the accountant’s resolution. A missing search result on its own is insufficient.

**Exit** — On a real isolated test company, inspect voucher and allocation counts for concurrent posting, duplicate taps, worker replacement, timeout after acceptance, next-day recovery, PDF failure, printer failure and replay after restart. Confirm exactly one matching original where issuance succeeded, with zero unexplained differences in identity, date or money. An unresolved outcome blocks the pilot.

**Recovery** — Stop new claims and external sends. Reconcile in-flight attempts without reposting. Keep verified vouchers, invoice numbers, jobs and pending documents. Resume rendering independently. Never remove a valid Tally entry as a deployment rollback.

## Phase 7

**Payments, stock and corrections.** Restore automated updates only after they agree with the test company.

[Open the 6 acceptance checks](REMEDIATION_TRACKER.md#phase-7) · `B01` `T01` `T03` `T04` `O08` `O09`

1. Replace [the current payment sync](jay_polymers_app/lib/core/tally/tally_payment_sync.dart) with a staged import. Record company, period, source revision, coverage and completion. Validate each row and correlate the ledger, voucher, bill reference and source transaction. Reject incomplete or ambiguous reports before applying balances.
2. Store idempotent receipt allocations and linked reversals. Include previously paid invoices. Keep partial payments down to a paise. Derive the paid amount, outstanding amount and displayed status in the same transaction. Manual changes need an amount, actor, reason and a defined match to later Tally data.
3. A missing pending bill means “unknown” until supported by positive evidence. If the available Tally interface cannot provide dependable receipt evidence, retain preview and explicit review. Do not enable automated clearing. Test amended receipts, duplicates, adjustments and cross-period references.
4. Compare imported balances with the app in read-only mode across representative closes. Protect disputed exposure. Count a confirmed order commitment once, replace it with the receivable on invoicing, and release only verified payments or authorized corrections.
5. Implement the approved reservation, warning or backorder rule. Use stock observations with units and time, track locally committed quantities and clear them when the corresponding external movement is accounted for. Preserve usable history for rejection, dispatch, cancellation, returns and credit notes.

**Exit** — The accountant verifies a full sale, partial payment, reversal, full settlement and correction in the isolated company. Reimport changes no previously applied amounts. Reconcile stock and credit under concurrency. No unresolved difference can affect automatic updates.

**Recovery** — Return the importer to preview-only. Freeze disputed balances, preserve the source run and correct errors through linked adjustments. Do not set a batch of statuses by hand.

## Phase 8

**Catalog and bulk changes.** Preserve stable identities while correcting supplier data.

[Open the 10 acceptance checks](REMEDIATION_TRACKER.md#phase-8) · `C02` `C03` `C04` `C05` `C06` `C07` `C08` `C09` `C10` `C11`

1. Inventory the supported CSV formats and uploader paths. Normalize brand, series, SKU, variant, size, package, HSN, price, GST and source row into staging records. Keep raw row provenance, detect missing fields and report invalid prices, generic brands and conflicting keys.
2. Preview changes by stable identity. Resolve the two competing Kisan prices and the mixed-brand consolidated file with the business owner. Do not assume generated zero MRPs are approved discounts. Retain existing Tally mappings and order history through renames and archival.
3. Publish a validated catalog revision atomically. Write variant specs and the parent change together. Combine individual, series and bulk price actions behind a common rule with server timestamps, actor and effective dates. Confirm an exact target set before bulk updates.
4. Add paged brand, series, SKU, name and spec search with deterministic ordering. Update the published CSV contract and remove duplicate or unsupported maintenance commands from day-to-day use.

**Exit** — All 21 files receive a validation report. The 1,315-row inventory cannot collapse into one brand. Reimport is idempotent. More than 1,000 items are counted and updated consistently. Historic lines and master links remain unchanged.

**Recovery** — Abandon an unpublished batch or publish a reviewed compensating version. Preserve committed orders, issued invoice snapshots, original SKU IDs and audit history.

## Phase 9

**Operations and scale.** Finish the architecture migration and make failures observable.

[Open the 7 acceptance checks](REMEDIATION_TRACKER.md#phase-9) · `R01` `R02` `R03` `R04` `R05` `R11` `R12`

1. Move remaining screen writes behind shared repositories and versioned commands. Keep Riverpod for UI state. Share the submitted-order, money, inventory and invoice contracts across roles. Remove duplicate rules only after comparison tests pass.
2. Replace financial client-side sums with scoped database aggregates. Use stable pagination, batch reads, indexes justified by query plans and bounded write concurrency. Reconnect from a known server revision and provide an explicit refresh if live events are missed.
3. Add a support view for failed or aging jobs, unknown sends, duplicate references, missing PDFs, partial uploads, rejected offline work, stale stock, unreconciled receipts and authorization failures. Give each case an owner, next safe action and support ID. Log redacted structured events. Keep customer data and connection details out of generic exceptions.
4. Baseline query counts and response times with representative data. Test a deliberately small API page limit, more than 1,000 historical orders, thousands of variants, heavy order lines and shared-device switches. Agree performance budgets from the measured baseline before the pilot.
5. Dry-run retention and cleanup separately for local replicas, archived PDFs and unused uploads. Demonstrate recovery, then schedule only approved cleanup. Exclude unresolved jobs, unverified legacy drafts and business records required for history.

**Exit** — Aggregate results agree with independent database control totals. No unbounded per-line fanout remains on the critical paths. A second device observes missed transitions after reconnect. Support can trace every issued invoice and explain any pending stage.

**Recovery** — Disable the affected background operation or new read view. Return to the last compatible read path. Preserve durable jobs, event history and authoritative financial writes.

## Phase 10

**Migration rehearsal and rollout.** Prove the exact build, connector and schema work together.

[Open the 3 acceptance checks](REMEDIATION_TRACKER.md#phase-10) · `R06` `R07` `R10`

1. Make CI verify analysis, active regression tests, migrated database policies, both Edge Functions, XML fixtures, Drift upgrades, representative PDF content and supported builds. Keep production credentials out of CI. Archive isolated Tally tests, operator approvals and release checks separately.
2. Produce a signed Android candidate and Windows installer with known versions. Confirm upgrade paths for debug-signed installations before changing package identity or uninstalling anything. Back up, verify and restore pending work on a representative device. Test connector installation, restart and rollback.
3. Rehearse both a fresh installation and upgrade from a realistic copy. Run the same verification after a restore. Replace conflicting setup notes in [README](README.md), [architecture documentation](ARCHITECTURE.md) and [admin guide](ADMIN_HANDOVER_GUIDE.md). Document ordinary use, queue recovery, reconciliation and emergency stops.
4. Follow the cutover sequence below. Run one controlled pilot with a named billing operator. Expand by cohort only after the agreed observation window, sign-off and reconciliation. Record the exact release, migration and connector versions and keep the previous compatible build available.

**Exit** — All 85 tracker entries have evidence. The client owner and accountant accept the workflows and restored balances, and a second operator can run the recovery procedure without developer intervention.

**Recovery** — Follow the stop and reconcile procedure below. Maintain the additive schema and accurate records. A post-issue recovery must preserve external financial history.

## Verification and release evidence

| Run | Required evidence |
| --- | --- |
| Every change | Analysis, unit and relevant widget tests, issue-specific safe-outcome regression, and a review of permissions and backward compatibility. Replace old tests that encode unsafe behavior such as unknown roles becoming employees. |
| Every backend or contract change | Clean migration and upgrade fixture, role and ownership matrix, transactional rollback, repeated request IDs, competing writers, stale versions and both Edge Functions with authorized and denied callers. |
| Every connector change | Sanitized XML fixtures for success, malformed data, missing identity, wrong company and mismatched allocations. Simulate a crash at each durable boundary. Compare request counts as well as response values. |
| Before a release candidate | Windows and Android upgrade from the installed baseline, physical phone offline/reconnect, printing and real test-company creation, readback, partial and full payment, reversal, correction and stock refresh. Retain redacted proof. |
| Before each rollout expansion | Compare business totals by company, period and status. Check invoice identities, accepted line counts, receipts, dealer exposure, stock timestamps, PDF access, outstanding jobs and all newly raised exceptions. |

### Decisions to record before dependent work

| By phase | Decision owner | Proposed default pending confirmation |
| --- | --- | --- |
| 0 | Client owner and operations | Confirm live versus pre-launch use, business and company count, supported device versions, signer ownership, downtime window, backup coverage and recovery objectives. Use non-production data until verified. |
| 2 | Owner and accounts lead | Keep day-to-day accounting and master workflows available through explicit permissions. Require admin approval for changes to policy limits, issuer and destination. Record which reps may onboard customers. |
| 3 | Accountant | Approve example calculations for price basis, tax and supply state, discount stacking and cap, rounding, numbering period, credit commitments and treatment of zero limits and overdue balances. Do not infer rules from inconsistent screenshots or formulas. |
| 4 | Owner and field sales | Decide allowed offline duration, permitted cached fields, what happens when prices change and how shared-device ownership is verified. Hold ambiguous submissions for review. |
| 5–7 | Accountant and Tally operator | Confirm host availability, company identities, ledger groups, supported reference lengths, numbering, bill-wise configuration, receipt evidence, manual adjustments and corrections. Require real test-company evidence. |
| 7–8 | Warehouse and catalog owner | Choose reservation versus backorder behavior, units and conversions, the authoritative price list, approved free items and duplicate-resolution rules. Hold ambiguous rows. |
| 9–10 | Owner, support and release lead | Set retention, performance budgets and observation window. Proposed pilot minimum is two consecutive reconciled business closes, extended until all material scenarios have been exercised. |

## Production cutover

**Before the switch**

1. Record baseline counts and amounts by customer, company and period. List all unresolved external references, header-only orders, unlinked receipts and missing files. Isolate disputed records for accountant review. Record the last known source position for each sync.
2. Inventory every posting workstation and device with local orders. Confirm the tested build and connector versions. Take fresh backups and verify restore evidence and recovery contacts. Explain the temporary posting window to staff.
3. Apply compatible additive migrations and versioned functions. Run the backfill and shadow comparisons with writes to Tally disabled. Keep the established working path until the cutoff, subject to phase 1 safeguards.

**At the switch**

1. Pause new external sends, payment application, imports and any legacy writers being replaced. Drain known completed work. Keep drafts available. Reconcile uncertain attempts individually. Capture any changes since the baseline and repeat totals.
2. Upgrade or isolate legacy clients. Revoke superseded mutation paths. Confirm the old XML posting route is unavailable to ordinary clients. Prove a single authorized worker can claim jobs for the verified company. Do not run two posting implementations simultaneously.
3. Start with authorized reads and reprints, then one controlled order and the first genuine approved invoice. Use synthetic transactions only in the test company. Confirm external identity, amount, tax, bill reference, PDF, customer access and history before allowing more.
4. Enable receipt updates separately after a read-only comparison. Expand to remaining operators and devices after successful closes. Check the queue, stock and reconciliation report at each close. Keep the old data representation until every supported device has upgraded.

**Stop and reconcile**

Immediately stop the affected feature on duplicate or wrong-company posting, unexplained price or payment differences, unauthorized access, lost lines, unverified issuance or an unrecoverable migration discrepancy. Preserve the request IDs and evidence. Keep unaffected reads and draft capture working where safe.

- Before any external write, return to the last tested compatible build or disable the affected feature. Keep permission protections.
- After a possible external write, stop both senders and inspect Tally first. Link a confirmed voucher to its original job and resume only missing local stages. Resolve conflicting records with the accountant. Verify the prior sender is inactive before permitting any replacement.
- After a data restore, reconcile all post-backup Tally and local activity before reopening queues. Never restore just the database and replay pending jobs blindly. Document each correction as a linked event.
- Reopen only after the original failure has a passing regression, the impact is reconciled, and the responsible operator approves.

## Release decision

- [ ] Every one of the 85 findings has a passing check and named reviewer. All 11 blockers have independent verification.
- [ ] Every supported role passes the existing workflow matrix on the release candidate. No unresolved unauthorized access, lost order, duplicate invoice or unexplained accounting difference remains in the rollout scope.
- [ ] One active Tally sender is verified. Existing invoice numbers and files are preserved. Where posting succeeded, there is one original per order and exact agreement on identity, date, amounts and allocation. Ambiguous results are never auto-retried.
- [ ] All migrated drafts, orders, invoice files and receipt balances are accounted for. Each legacy exception is isolated, documented and owned. No affected disputed balance drives automatic credit decisions.
- [ ] Backups, restoration, rollback rehearsal, signing, monitoring, alert ownership, handover and the agreed pilot closes are complete.

## First implementation batch

1. **PR 1 — Baseline and inventory.** Separate environments, pin the tested build, quarantine destructive scripts, capture current workflow tests, and create read-only inventory reports for migration and reconciliation.
2. **PR 2 — Financial safeguards.** Convert the payment, config, voucher identity and duplicate submission diagnostics. Disable inference-based payment updates, enforce explicit mode and protect uncertain sends. Include both Overview and Master Sync.
3. **PR 3 — Access safeguards.** Add the active membership and private invoice policies, preserve verified authorized downloads, align guards and Edge Functions, and exercise the four-role matrix.
4. **PR 4 — Draft preservation.** Prevent header-only acknowledgment and cross-account replay. Preserve every existing draft while the transactional order command and full Drift migration are developed.

These are proposed review units. They do not authorize production deployment or replace the remaining phase gates.
