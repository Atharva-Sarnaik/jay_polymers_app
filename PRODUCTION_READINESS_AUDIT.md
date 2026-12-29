# Production readiness audit · 69cb192

**Baseline before corrections.** The ten engineering items below now have local changes. See the [042 rollout checks](PHASE_10.md#checks-for-migration-042). The counts describe the original review. Hold client distribution pending verification. Of the 85 findings in [the tracker](REMEDIATION_TRACKER.md), 35 have supporting local evidence without an identified residual defect, 18 map to 10 remaining engineering issues, and 32 need acceptance evidence or decisions. These are mutually exclusive primary assessments. The 28 existing tracker checkmarks use an earlier evidence snapshot. This review does not alter them.

Scope covers phases 0–10, Flutter 3.50.4, app 1.0.4+4 and migrations 001–041. This is a source review with targeted verification. The 85 rows are not 85 independent end-to-end tests. A passing local result does not certify the signed release. Priority in the matrix comes from the original tracker.

## Remaining engineering issues

The first five were reproduced with extra probes. The last five are findings from source review, with suggested verification steps. Multiple original findings can share a cause.

### 1. Offline refresh keeps removed dealers and products

**High · A06, O05, C10.** A successful refresh from one assigned dealer to zero still returned one dealer offline. Refreshing the active product set to empty also left one product. [Cache writes and reads](jay_polymers_app/lib/core/db/offline_repository.dart#L411) upsert without reconciling missing IDs. [Series](jay_polymers_app/lib/features/rep/screens/series_catalog_screen.dart#L28) and [variants](jay_polymers_app/lib/features/rep/screens/variant_catalog_screen.dart#L27) use brand refresh time. Old details can remain available after access changes. No unauthorized server order was demonstrated.

Replace only the fully fetched scope in one transaction. Expire each scope independently, including empty snapshots. Preserve pending order lines and carts. Verify offline after revocation, retirement, interrupted refresh and another login.

### 2. The customer credit check can reject a valid order

**High · F01, F06.** The [customer view](supabase/migrations/039_catalog_publication.sql#L322) omits GST. [Variant parsing](jay_polymers_app/lib/shared/models/models.dart#L157) assumes 18%. For a ₹100 item taxed at 12%, the [checkout calculation](jay_polymers_app/lib/core/db/checkout_coordinator.dart#L95) returned ₹118 instead of ₹112. With ₹115 available, that blocks a valid online order before server submission. Hidden standard rates can also inflate this estimate. No incorrect posted invoice was observed.

Use the authoritative buyer-safe payable amount for the credit check. Cover all GST slabs, hidden discounts and remaining credit between the wrong and correct totals.

### 3. Hidden discounts are returned in buyer quotes

**High · A05, A08.** With discount display off, a synthetic approved buyer saw 0% in the catalog and 10% in the same item's [quote](supabase/migrations/032_phase3_gate_fixes.sql#L152). The [shared calculation](supabase/migrations/031_phase3_review_fixes.sql#L374) returned the internal rate with ₹90 taxable. This is disclosure of the rate, not proof of access to full discount history.

Keep full pricing detail for authorized staff. Return the correct totals without suppressed fields to buyers. Check quote, order-line reads, restored carts and document visibility with the setting on and off.

### 4. An unchanged settings save can strand a sent Tally invoice

**High · B10.** In disposable PostgreSQL, reserve → SEND → save identical company settings → valid READBACK failed with `Issuer changed or unavailable`. [Migration 040](supabase/migrations/040_invoice_claim_recovery.sql#L38) only refreshes an unsent claim. [Invoice events](supabase/migrations/037_invoice_issuance.sql#L180) and the [client](jay_polymers_app/lib/core/supabase/billing_commands.dart#L76) require the original version.

Support audited readback on a proven equivalent route or prevent the conflicting save. Reject changed company, ledger and route. A sent request must never create another voucher. Test lost response followed by a settings save, restart and PDF completion.

### 5. A connection failure can move an issued invoice back to review

**High · B10, R11.** [BillingCommands](jay_polymers_app/lib/core/supabase/billing_commands.dart#L117) passes a read exception into [READBACK](supabase/migrations/037_invoice_issuance.sql#L188). A simulated timeout changed READY to REVIEW on both the job and the order stage. The order remained INVOICED. Valid evidence restored READY. [Receipt allocation requires READY](supabase/migrations/038_receipts_and_fulfilment.sql#L74), so a connectivity failure can interrupt collection.

Record unavailable verification separately from contradictory voucher evidence. Preserve verified evidence and completed state on transport failure. Test offline verification, conflicting evidence, receipt application and reprinting without reposting.

### 6. Checkout does not check for a changed accepted quote

**High · B04, F01.** The [foreground checkout](jay_polymers_app/lib/core/db/checkout_coordinator.dart#L139) persists a null expected payable. [Customer submit](jay_polymers_app/lib/features/customer/screens/customer_cart_screen.dart#L28) omits the [optional server checks](jay_polymers_app/lib/core/supabase/order_submission_service.dart#L452). Customers see an explicitly provisional estimate. Server pricing remains authoritative, but a changed price can be accepted without reconfirmation.

Bind online acceptance to a reviewed quote and define when a provisional offline order requires review. Change price or GST between preview and commit, including a same-total change, and verify one request and no duplicate order.

### 7. Several screens silently lose rows at API limits

**High · R01, R04, T06, C09.** [Master Sync](jay_polymers_app/lib/features/admin/screens/tally_sync_screen.dart#L52) assumes a short page means the end, sorts by name alone and reads customers once. With a cap of 100, the first 100 variants can end a 1,431-item sync. [Customer administration](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L15), [team lists](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L26), [customer variants](jay_polymers_app/lib/features/customer/screens/customer_variant_catalog_screen.dart#L23), rep and admin series lists, [activity](jay_polymers_app/lib/features/admin/screens/operation_cases.dart#L45) and [settlement history](jay_polymers_app/lib/features/accountant/screens/settlement_actions.dart#L254) also read capped collections once. The [timeline](supabase/migrations/041_operations.sql#L67) returns oldest first. A cap can hide the latest reversal or recovery. Queue tests do not exercise these endpoints.

Use stable cursors with an ID tie-breaker and explicit exhaustion. Test capped responses, equal names and timestamps, refresh and complete stock coverage against database counts. Prevent incomplete master sets from being treated as complete.

### 8. Scheduled discounts can appear current

**Medium · F13, F14.** [Admin product list](jay_polymers_app/lib/features/admin/screens/variant_list_screen.dart#L27) selects the newest rate regardless of effective time. [History](jay_polymers_app/lib/features/admin/screens/discount_rate_screen.dart#L206) labels row zero current. [Rep catalog](jay_polymers_app/lib/features/rep/screens/variant_catalog_screen.dart#L47) uses device time and string comparisons. The server checks effective time and tie-breakers correctly.

Use the server rate and label scheduled records. Compare today, future, tied and offset timestamps with a deliberately skewed device clock.

### 9. Failed customer queries can look like real results

**Medium · A12, R11.** [Customer manager](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L15) retries a failed self-registered query as all active customers and returns an empty list for a failed rep-onboarded query. Show an explicit failure with retry. Test each failure independently and verify no invented empty or misclassified list.

### 10. Several business writes remain in widgets

**Maintainability · R05.** [Settlement actions](jay_polymers_app/lib/features/accountant/screens/settlement_actions.dart#L109), [customer management](jay_polymers_app/lib/features/admin/screens/customer_manager_screen.dart#L286) and [staff management](jay_polymers_app/lib/features/admin/screens/team_manager_screen.dart#L125) still call mutation RPCs directly. The [boundary test](jay_polymers_app/test/phase9_boundary_test.dart#L6) covers table writes and selected calls. Move these commands behind typed services and test validation, ambiguous responses and retries. This is an architectural gap, not evidence of a permission bypass.

## Verification evidence

- Local Flutter run with isolated test configuration passed 249 tests, including cart recovery, dealer isolation, outbox replay, worker and XML cases. Six missing-config checks and three isolated Tally checks also passed. These counts are separate runs with overlapping coverage. Analyzer exited 0 with 123 informational diagnostics. No unresolved Git entries or source conflict markers were found.
- Local PostgreSQL 18 passed [restore](scripts/phase0/rehearse.py), [roles and invoice storage](scripts/phase1/verify_db_rls.py), [dealer and staff](scripts/phase2/verify_phase2.py), [pricing](scripts/phase3/verify_phase3.py), [master data](scripts/phase5/verify_phase5.py) and [invoice through operations](scripts/phase6/verify_phase6.py) suites. Some earlier suites test intermediate migrations. The extra database probes used the full chain through 041.
- Three additional in-memory Flutter assertions failed as described in issues 1 and 2. Disposable database probes confirmed the missing GST column, buyer rate discrepancy, version rejection and timeout transition. These audit probes are outside the committed regression suite.
- Read-only local Tally export via the app gateway verified the open test company, bill-wise buyer, 3 ledgers and 8 stock entries. The earlier test original matched by full reference, invoice 5 dated 28 December 2026, quantity 1, ₹100 taxable, ₹9 CGST, ₹9 SGST, ₹118 voucher and ₹118 original allocation. That allocation is not an outstanding balance. Stock was −11 Nos with no source time. No new voucher, receipt, dispatch or stock write was sent. [Earlier duplicate-tap, lost reply, receipt, refund, credit and PDF evidence](PHASE_6_8_RELEASE_CHECKLIST.md) is historical.
- [Exact-commit CI](https://github.com/Atharva-Sarnaik/jay_polymers_app/actions/runs/52476254320) supplies Android debug and isolated R8 release verification, Windows debug startup and Deno publication retry evidence. These builds were not rerun locally for this audit. Automatic approval review rejected a combined local command because its publication test requested Supabase environment access and there was no approved staging target. The [test source](scripts/phase6/publish_test.ts) uses synthetic values. No local publication was attempted afterward. Local Python Android, PostgreSQL tooling, image target, retention and Shorebird checks passed separately.
- The [catalog dry run](jay_polymers_app/tool/catalog_review.dart) returned Hold on 21 of 21 source files. The consolidated 1,315 rows contained 22 brand values, 978 generic entries, five zero prices and 14 conflicting keys. All 1,315 lacked SKU and unit. The master had 5,280 zero prices. The final Kisan file still has ₹207.50 versus ₹281.50 for the 90×75 mm threaded reducer tee. These are input-file findings. They do not establish that the live catalog has those defects.

## Remaining release decisions and rehearsals

1. **Engineering and QA** — Add regression coverage for issues 1–9, extend the boundary test for 10 and repeat the suites on the release commit. Compare all capped reads with control totals and measure latency. Include two real devices, loss of network, app termination, missed realtime events, re-login, cart recovery and pending order replay.
2. **Backend and operations** — Rehearse a clean install, representative upgrade, private file restore and rollback with a second operator. Verify role changes on existing tokens, invitations, file isolation and expiry, worker revocation, retention and sample account deactivation. [Phase 10](PHASE_10.md) records a pre-launch deployment. No hosted environment was independently accessed in this audit.
3. **Accounting and Tally** — Isolate legacy senders. Verify the actual approved route, mappings, conversions, both rounding directions and a signed-client duplicate attempt and recovery. Check the printed invoice, original PDF, legacy exceptions and allocation evidence. Keep automatic settlement disabled. Require a trustworthy stock source time and dispatch match before promising availability. The worker is read-only.
4. **Catalog owner** — Resolve conflicting prices, generic brands, missing series, units and SKUs. Approve intentionally free items individually. Keep unresolved files on hold.
5. **Release owner** — Verify the intended production package, signer and version. Rehearse in-place Android upgrade and recovery from an incompatible debug installation, plus Windows installation and rollback. Reconcile pending work, documents and balances before a controlled pilot. Obtain accountant and business approval.

## All 85 findings

**Local** means supporting engineering evidence with no additional issue identified in this review. **Fix** points to numbered issues above. **Gate** identifies a remaining environment check, release rehearsal or business decision. Gates can also affect rows classified Local or Fix.

| Phase | ID | Original priority | Assessment | Evidence or remaining work |
| --- | --- | --- | --- | --- |
| [0](PHASE_0.md) | C01 | P1 | Local | Read-only maintenance and synthetic restore retained order IDs, lines and attachments. |
| [0](PHASE_0.md) | R08 | P2 | Gate | Invalid targets fail closed locally. Verify actual staging isolation and production host allowlist. |
| [0](PHASE_0.md) | R09 | P2 | Local | Locked SDK pair and both targets have exact-commit CI evidence. See R07 for installation. |
| [1](PHASE_1.md) | B02 | P0 | Gate | Local role, grant and lifecycle checks passed. Revoke and demote real signed-in sessions in staging. |
| [1](PHASE_1.md) | B03 | P0 | Gate | Database ownership checks passed. Exercise old and new private files, link expiry and disabled access via Storage. |
| [1](PHASE_1.md) | B06 | P0 | Gate | Explicit issuer and no fallback passed locally. Verify both modes on separate signed clients and prevent legacy sends. |
| [1](PHASE_1.md) | F03 | P1 | Gate | Server settings guards passed. Test stale portal, credit and chit policy across an active session. |
| [1](PHASE_1.md) | A05 | P1 | Fix | See 3. Buyer quote still returns a suppressed standard rate. |
| [1](PHASE_1.md) | A07 | P2 | Local | Unknown role and valid role routing have Flutter coverage. |
| [1](PHASE_1.md) | T13 | P2 | Local | Malformed XML controls passed. Native export and readback matched the existing test voucher. |
| [1](PHASE_1.md) | T14 | P2 | Local | Capability checks and preview-only payment behavior passed. Keep automatic writes disabled. |
| [2](PHASE_2.md) | A01 | P1 | Local | Assigned dealer creation, rollback and retry have local database coverage. |
| [2](PHASE_2.md) | A02 | P1 | Gate | Dealer linking and scoped carts passed locally. Repeat invitation, account switch and historical access with hosted Auth. |
| [2](PHASE_2.md) | A03 | P1 | Gate | Staff lifecycle and last-admin guards passed locally. Rehearse first admin and invitation delivery. |
| [2](PHASE_2.md) | A04 | P1 | Local | Database checks restrict settings and issuer changes while allowing scoped accounting operations. |
| [2](PHASE_2.md) | A06 | P2 | Fix | See 1. Online lifecycle controls pass, but a successful refresh leaves absent dealers in the offline list. |
| [2](PHASE_2.md) | A10 | P2 | Local | Precision and invalid-limit checks covered by settings tests. |
| [2](PHASE_2.md) | A11 | P2 | Local | Singleton and stale configuration checks passed locally. See issue 4 for post-send version changes. |
| [2](PHASE_2.md) | A12 | P2 | Fix | See 9. Failed onboarding queries can display incorrect customer groups. |
| [2](PHASE_2.md) | A13 | P2 | Gate | Registration validation covered locally. Verify actual confirmation, signup and pending membership. |
| [2](PHASE_2.md) | T06 | P1 | Fix | See 7. Mapping writes are checked, but the input list can silently omit customers or variants. |
| [3](PHASE_3.md) | B04 | P0 | Fix | See 6. Server seals orders, but checkout does not bind the accepted order to an expected quote. |
| [3](PHASE_3.md) | F01 | P1 | Fix | See 2, 6. Credit estimate and accepted amount can diverge. Cart shows an estimate only. |
| [3](PHASE_3.md) | F04 | P1 | Local | Stored pricing and historical exposure have database regression coverage. |
| [3](PHASE_3.md) | F05 | P1 | Local | Integer paise, tax splitting and round-off have local regression coverage. |
| [3](PHASE_3.md) | F06 | P1 | Fix | See 2. Server aggregate passes. The foreground check can reject a valid purchase. |
| [3](PHASE_3.md) | F07 | P1 | Local | Concurrent credit enforcement and portal revalidation run on the server during replay. |
| [3](PHASE_3.md) | F08 | P1 | Local | Stacking, clearing and accountant preview parity have local database coverage. |
| [3](PHASE_3.md) | F09 | P1 | Local | Atomic discount edits and stale revisions are checked. |
| [3](PHASE_3.md) | F10 | P1 | Local | Ambiguous tax identity is held. Local and interstate cases covered. |
| [3](PHASE_3.md) | F13 | P2 | Fix | See 8. The rep catalog still uses local clock and textual timestamp ordering. |
| [3](PHASE_3.md) | F14 | P2 | Fix | See 8. Admin screens show the latest scheduled rate as current. |
| [3](PHASE_3.md) | A09 | P2 | Local | Package validation and duplicate line aggregation covered. |
| [3](PHASE_3.md) | O01 | P1 | Local | Header, lines, revision and receipt are transactional in database tests. |
| [4](PHASE_4.md) | B09 | P0 | Local | SQLite outbox, response validation and uncertain lookup tests passed. |
| [4](PHASE_4.md) | O02 | P1 | Local | Pending work is owner scoped. Legacy drafts still require device reconciliation at rollout. |
| [4](PHASE_4.md) | O03 | P1 | Local | Cart restart, delayed checkout, cleanup failure and dealer isolation tests passed. |
| [4](PHASE_4.md) | O04 | P1 | Local | Retry, pause and lease tests passed. Verify actual device resume under R02. |
| [4](PHASE_4.md) | O05 | P1 | Fix | See 1. Refresh does not retire absent records. Catalog freshness is inherited from brands. |
| [4](PHASE_4.md) | O06 | P2 | Local | Timeouts and invalid responses preserve work for verification. |
| [4](PHASE_4.md) | O07 | P2 | Local | Edits and replacement baskets survive in-flight checkout tests. |
| [5](PHASE_5.md) | T05 | P1 | Gate | XML balancing checks passed. Verify both round-off signs against the installed ledgers. |
| [5](PHASE_5.md) | T07 | P1 | Gate | Ambiguous mappings are guarded locally. Check identity after rename and backup restore. |
| [5](PHASE_5.md) | T08 | P1 | Gate | Signed quantities and quarantine covered. Native source time and approved unit conversions remain open. |
| [5](PHASE_5.md) | T09 | P1 | Local | Wrong-company controls passed. Single open test company identity verified by the native gateway. |
| [5](PHASE_5.md) | T10 | P1 | Gate | Failure reporting covered locally. Rehearse actual authorized master creation and failure recovery before enabling. |
| [5](PHASE_5.md) | T11 | P1 | Gate | Restricted routes tested. Prove legacy clients cannot reach the endpoint. Worker is read-only and posting uses direct mode. |
| [5](PHASE_5.md) | T12 | P2 | Local | Stale mapping selection and identity checks covered locally. |
| [6](PHASE_6.md) | B05 | P0 | Gate | Database claim race passed. Prior duplicate-tap evidence exists. Repeat two independent operator sessions on the candidate. |
| [6](PHASE_6.md) | B07 | P0 | Local | Full-reference and conflicting evidence checks passed. Existing voucher matched by reference. |
| [6](PHASE_6.md) | B08 | P0 | Local | Missing or synthetic numbers rejected. Native readback returned the original number. |
| [6](PHASE_6.md) | B10 | P0 | Fix | See 4, 5. Recovery after a configuration save and verification after a transport error need correction. |
| [6](PHASE_6.md) | B11 | P0 | Local | Direct reopen and line change guards passed. Review state can still block operations under issue 5. |
| [6](PHASE_6.md) | T02 | P1 | Gate | Original bill reference and total matched. Obtain sign-off on receipt and bill linkage. |
| [6](PHASE_6.md) | F02 | P1 | Gate | Standalone issuance tested in isolation. Compare both signed layouts with approved seller and tax examples. |
| [6](PHASE_6.md) | F11 | P1 | Gate | Prior test PDF matched the sample. Confirm the signed candidate, historical originals and physical output. |
| [6](PHASE_6.md) | F12 | P2 | Local | Sequence boundaries 99999 through 100001 and concurrent reservation passed. |
| [6](PHASE_6.md) | F15 | P2 | Gate | Layout fixtures exist. Review long lines, multiple pages, local scripts, precision and printed samples. |
| [6](PHASE_6.md) | A08 | P2 | Fix | See 3. Discount visibility is inconsistent. Other settings require a signed workflow walkthrough. |
| [7](PHASE_7.md) | B01 | P0 | Gate | Missing bills do not settle invoices. Keep automatic settlement off pending reliable source evidence and approval. |
| [7](PHASE_7.md) | T01 | P1 | Local | Matching and ambiguous identity checks passed in synthetic receipt review. |
| [7](PHASE_7.md) | T03 | P1 | Gate | Receipt, reversal and credit tests passed. Reconcile real report coverage and corrected allocations with accounting. |
| [7](PHASE_7.md) | T04 | P1 | Local | Standalone manual entries and provisional Tally matching are guarded by database tests. |
| [7](PHASE_7.md) | O08 | P2 | Gate | Warning and commitment logic passed. Native test export lacks source time, so availability remains unknown. |
| [7](PHASE_7.md) | O09 | P2 | Gate | Dispatch and corrections passed with synthetic data. Verify an actual timestamped refresh after dispatch. |
| [8](PHASE_8.md) | C02 | P1 | Gate | Dry run preserved 22 brand values. Resolve generic brands, missing units and missing SKUs. |
| [8](PHASE_8.md) | C03 | P1 | Gate | Conflict detection passed. Owner must resolve both Kisan prices and older ambiguous rows. |
| [8](PHASE_8.md) | C04 | P1 | Gate | Zero-price safeguards passed. Resolve flagged items before activating saleable inventory. |
| [8](PHASE_8.md) | C05 | P2 | Local | All 21 files produced reports. Synthetic reimport and identity preservation passed. |
| [8](PHASE_8.md) | C06 | P1 | Local | Atomic catalog publication, stale preview and spec rollback have local coverage. |
| [8](PHASE_8.md) | C07 | P1 | Local | Large scoped price change and stale confirmation tested on 1,431 items. |
| [8](PHASE_8.md) | C08 | P2 | Local | Shared server pricing commands and authorship covered. Current-rate display remains under issue 8. |
| [8](PHASE_8.md) | C09 | P2 | Fix | See 7. Global search is paged, but per-series selection and maintenance lists can truncate. |
| [8](PHASE_8.md) | C10 | P2 | Fix | See 1. Server retirement preserves history. Stale offline variants can remain selectable. |
| [8](PHASE_8.md) | C11 | P2 | Gate | Local dry run passed. Verify legacy sample accounts are inactive through authorized administration. |
| [9](PHASE_9.md) | R01 | P1 | Fix | See 7. Queue paging passed. Several other screens still assume a complete response. |
| [9](PHASE_9.md) | R02 | P2 | Gate | Publication and refresh paths exist. Verify reconnect, app resume and missed events on two devices. |
| [9](PHASE_9.md) | R03 | P2 | Gate | Queue joins and synthetic scale passed. Measure latency and requests for real catalog and receipt volumes. |
| [9](PHASE_9.md) | R04 | P1 | Fix | See 7. The timeline can hide newer events. Document authorization is recorded separately from print success. |
| [9](PHASE_9.md) | R05 | P2 | Fix | See 10. Settlement and lifecycle mutations still reside in widgets outside the current boundary test. |
| [9](PHASE_9.md) | R11 | P2 | Fix | See 5, 9. Errors can affect invoice review state or appear as empty customer groups. |
| [9](PHASE_9.md) | R12 | P2 | Gate | Retention dry run protects drafts. Approve periods and restore representative device and private file backups. |
| [10](PHASE_10.md) | R06 | P1 | Gate | Synthetic clean installation and restore passed. Verify the documented hosted upgrade and rollback with a second operator. |
| [10](PHASE_10.md) | R07 | P1 | Gate | Isolated Android builds passed CI. Production signer, installation, upgrade, draft retention and Windows rollback are unverified. |
| [10](PHASE_10.md) | R10 | P2 | Gate | CI passed this commit. Add the new regressions and demonstrate a blocked release plus signed-candidate evidence. |
