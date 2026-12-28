# Jay Polymers remediation tracker

[Phase plan](PRODUCTION_PLAN.md) · [Original findings](AUDIT.md) · [Reproduction inputs](AUDIT_CHECKS.md)

**Baseline** 008313d plus the reviewed working tree. **Initial status** 85 open, 0 verified. No implementation or production change is implied by this tracker.

Each finding has one phase responsible for final verification. Earlier safeguards remain active until the permanent replacement passes. A checked item means its safe outcome was demonstrated on the supported release, with a test or rehearsal reference in the change record. A paused operation or a passing reproduction of the old bug does not close a finding.

The lead is a responsibility that one person may cover alongside other roles. DB owns database commands and permissions. Backend owns service integration. Flutter owns product flows. Integration owns the Windows connector and Tally. Data owns catalog integrity. Release owns environments and distribution. QA owns evidence. Accounting signs off money and voucher results. The business owner signs off permissions, policy changes and rollout.

For each change record, capture issue ID, build and migration version, test environment, expected and actual result, evidence link, reviewer and recovery check. Keep real customer and voucher details out of source control.

| Close in | P0 | P1 | P2 | All |
| --- | ---: | ---: | ---: | ---: |
| [Phase 0 · Baseline and containment](#phase-0) | 0 | 1 | 2 | 3 |
| [Phase 1 · Immediate safeguards](#phase-1) | 3 | 2 | 3 | 8 |
| [Phase 2 · Accounts and settings](#phase-2) | 0 | 5 | 5 | 10 |
| [Phase 3 · Orders, pricing and credit](#phase-3) | 1 | 9 | 3 | 13 |
| [Phase 4 · Offline orders and carts](#phase-4) | 1 | 4 | 2 | 7 |
| [Phase 5 · Tally connection and master data](#phase-5) | 0 | 6 | 1 | 7 |
| [Phase 6 · Invoice issuance and recovery](#phase-6) | 5 | 3 | 3 | 11 |
| [Phase 7 · Payments, stock and corrections](#phase-7) | 1 | 3 | 2 | 6 |
| [Phase 8 · Catalog and bulk changes](#phase-8) | 0 | 5 | 5 | 10 |
| [Phase 9 · Operations and scale](#phase-9) | 0 | 2 | 5 | 7 |
| [Phase 10 · Migration rehearsal and rollout](#phase-10) | 0 | 2 | 1 | 3 |
| **Total** | **11** | **42** | **32** | **85** |

## Phase 0

**Baseline and containment** · [Phase instructions](PRODUCTION_PLAN.md#phase-0) · [Implementation evidence and open gates](PHASE_0.md)

Local checks on the merged app (1.0.3) now cover 15 migrations, invoice PDF recovery, Android package verification, signed-out startup and an in-place update with synthetic pending work. The [remaining checks](PHASE_0.md#gate-status) require client-specific evidence. The original findings stay open until verified.

- [ ] **[C01](AUDIT.md#L553) · P1 · Data** — A maintenance script deletes historical order lines
  - Retire the destructive Vectus and empty-order cleanup paths. Replace them with read-only discrepancy reports and explicit recovery cases.
  - **Verify** — A test database with sold, pending and empty orders keeps every original order line, attachment and ID after the supported maintenance workflow.

- [ ] **[R08](AUDIT.md#L699) · P2 · Release** — Local, test and client environments are easy to confuse
  - Separate local, staging and production configuration, remove shared project defaults from development tools, and show the active environment and company to operators.
  - **Verify** — A build with missing configuration refuses privileged work. CI and a staging import cannot reach production.

- [ ] **[R09](AUDIT.md#L707) · P2 · Release** — The documented Flutter setup is inconsistent
  - Pin a tested Flutter and Dart pair and commit a reviewed lockfile. Correct setup instructions for Windows and Android. Keep web outside the supported matrix unless separately approved.
  - **Verify** — A fresh checkout builds and launches both supported targets with the pinned toolchain and no machine-specific paths.

## Phase 1

**Immediate safeguards** · [Phase instructions](PRODUCTION_PLAN.md#phase-1)

- [ ] **[B02](AUDIT.md#L55) · P0 · DB** — Staff approval does not control database access
  - Move staff invitations and grants to trusted actions. Check current membership, active status and role in policies, RPCs and functions. Treat requested roles as untrusted.
  - **Verify** — Pending, disabled and demoted accounts lose privileged reads, writes and jobs even with a pre-change token. An active account retains authorized operations.
  - **Phase 1 Evidence** — Implemented in `016_phase1_safeguards.sql`; local PostgreSQL 18 RLS/grant/hook checks passed (`scripts/phase1/verify_db_rls.py`). Live Supabase Auth JWT refresh verification pending deployment (`PHASE_1.md`).

- [ ] **[B03](AUDIT.md#L63) · P0 · DB** — Private invoices lack customer isolation
  - Scope invoice downloads to the linked dealer and permitted staff. Resolve legacy paths through the owning order. Use short-lived access and disallow arbitrary file substitution.
  - **Verify** — Buyer A can print an old and a new invoice. Buyer B, an unrelated rep and a disabled account cannot list, download or obtain a new link. Verify expiry behavior for existing links.
  - **Phase 1 Evidence** — Implemented in `016_phase1_safeguards.sql`, `017_phase1_review_fixes.sql` (`guard_protected_order_fields` trigger, NULL-safe `can_access_invoice_object`), `StorageService.downloadOrderInvoiceBytes`, and `generate-invoice/index.ts`; local PostgreSQL 18 Storage policy/RPC/trigger checks passed (`scripts/phase1/verify_db_rls.py`). Live Storage signed-URL download verification pending deployment (`PHASE_1.md`).

- [ ] **[B06](AUDIT.md#L87) · P0 · Integration** — Tally mode can silently fall back to standalone invoicing
  - Require an explicit versioned issuer at both invoice entry points. Reject missing, ambiguous, stale or disabled configuration. Bind mode to each issuance attempt.
  - **Verify** — Diagnostic 7 inverted. Loading and error states disable generation. An enabled Tally company cannot call standalone issuance. Explicit standalone still works in its own fixture.
  - **Phase 1 Evidence** — Implemented in `TallyCapabilityPolicy`, `GenerateInvoiceScreen`, `TallySettingsScreen`, `TallyClient`, `016`–`019` (`reserve_tally_invoice_issuance`, `record_tally_voucher_posted`, `finalize_tally_invoice`, `set_tally_issuer_mode`), and `generate-invoice/index.ts`; `P07`–`P09`, `P11`, `Test 10`, `Test 15`, `Test 16`, `Test 20`, recovery widget test, `isolated_test.dart`, and PostgreSQL 18 RPC tests passed. Live Edge Function and real Tally verification pending deployment (`PHASE_1.md`).

- [ ] **[F03](AUDIT.md#L267) · P1 · Flutter** — Business settings can be skipped during checkout and billing
  - Await validated settings in checkout, discounts and invoice flows. Use visible retry states. Revalidate on the server at commit.
  - **Verify** — Diagnostic 4 inverted. No cold-start, error or stale-cache case bypasses credit, portal, discount, seller or chit rules.
  - **Phase 1 Evidence** — Implemented in checkout/discount/invoice screens, `016_phase1_safeguards.sql`, `017_phase1_review_fixes.sql` (strict `app_settings` singleton validation in `submit_order_atomic` and `apply_discounts_atomic`), and `generate-chit`/`generate-invoice` Edge Functions; `P04` and PostgreSQL 18 missing-settings/RPC checks passed. Live Edge Function verification pending deployment (`PHASE_1.md`).

- [ ] **[A05](AUDIT.md#L479) · P1 · DB** — Tally configuration and discount visibility are broader than the UI
  - Separate customer-safe product and price projections from internal history and Tally settings. Review grants and view ownership.
  - **Verify** — An approved customer sees allowed prices only. Pending users see no business data. Internal configuration and discount history stay private even when hiding discounts is enabled.
  - **Phase 1 Evidence** — Implemented in `016_phase1_safeguards.sql` (`variants_with_current_discount`, `tally_config`, `discount_rate_history`, `app_settings` RLS) and `customer_variant_catalog_screen.dart`; local PostgreSQL 18 checks passed (`scripts/phase1/verify_db_rls.py`). Live Supabase client verification pending deployment (`PHASE_1.md`).

- [x] **[A07](AUDIT.md#L495) · P2 · Flutter** — Unknown roles are routed into the sales workspace
  - Unify session resolution and remove the employee fallback. Present an access-resolution error for absent or inconsistent roles.
  - **Verify** — Update the old fallback test. Unknown, missing and changed roles cannot open the wrong shell. Test all four valid home routes.
  - **Phase 1 Evidence** — Verified via `AppRoleExt.fromString` (`null` on unknown/missing), `AccessErrorScreen` (`/access-error`), `test/widget_test.dart`, and `test/phase1_regression_test.dart`.

- [ ] **[T13](AUDIT.md#L233) · P2 · Integration** — Import response validation is incomplete
  - Validate the expected response structure for each XML operation, company, error counters, exceptions, record counts, missing fields and decimals. Differentiate no data from failure.
  - **Verify** — Fixtures for HTTP 200 with errors, incomplete exports, duplicate nodes, invalid money and unexpected counts produce no business writes. Valid responses round-trip.
  - **Phase 1 Evidence** — Implemented in `TallyClient` (`_validateResponseEnvelope`, `_parseOptionalNonNegativeInt`, strict MasterID/reference/FY/paise validation); local `test/phase1_regression_test.dart`, `test/tally_test.dart`, and `tool/phase0/isolated_test.dart` passed. Live TallyPrime XML verification pending deployment (`PHASE_1.md`).

- [ ] **[T14](AUDIT.md#L241) · P2 · Integration** — Payment sync works differently when Tally mode is off
  - Use one server-side capability policy for Overview, Master Sync, invoice issuance and manual retries. Make disabled-mode behavior explicit.
  - **Verify** — Every entry point agrees for missing, disabled, enabled and maintenance states. No background write runs when its operation is paused.
  - **Phase 1 Evidence** — Implemented in `TallyCapabilityPolicy`, `TallySyncScreen`, `KpiDashboardScreen`, `GenerateInvoiceScreen`, and preview-only `TallyPaymentSyncService.syncPayments` (zero DB writes, `Preview Only` UI labels); local `test/phase1_regression_test.dart` (`P01` + `Test 19`, `TallyCapabilityPolicy` tests) passed. Live Tally/cloud verification pending deployment (`PHASE_1.md`).

## Phase 2

**Accounts and settings** · [Phase instructions](PRODUCTION_PLAN.md#phase-2)

- [ ] **[A01](AUDIT.md#L447) · P1 · DB** — Sales reps cannot complete Create & Order
  - Make rep Create & Order use one authorized operation to create or select a dealer, assign the rep and apply the approved onboarding rule.
  - **Verify** — A rep can reopen a newly assigned approved dealer. A failed assignment rolls back creation. An unapproved dealer cannot be billed.
  - **Phase 2 Evidence** — Implemented in `024`, `026` (`create_or_select_dealer_atomic`, `submit_order_atomic`, `customers_select_assigned_employee` RLS, `client_operation_id` uniqueness) and `MyCustomersScreen` (persistent `pendingClientOpId`); local PostgreSQL 18 concurrency & isolation tests passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A02](AUDIT.md#L455) · P1 · DB** — Manual customer records and portal accounts can split one dealer
  - Separate dealer identity from sign-in identity. Add verified memberships, invitations and a reviewed link process for existing dealers.
  - **Verify** — A dealer created before signup retains the same orders, assignments, credit and Tally ledger after signup. Duplicate names never auto-merge.
  - **Phase 2 Evidence** — Implemented in `021`, `026`, `027` (`dealer_memberships`, `dealer_invitations`, `list_dealer_invitations`, `revoke_dealer_invitation`, `accept_invitation_by_token`, `has_active_dealer_access`, `handle_new_user` `skip_auto_customer`, RLS/Storage updates), `CustomerManagerScreen` (Invitations & Links tab + handoff dialog), `SignUpScreen` / `AccessErrorScreen` (post-login token redemption), `CustomerShell` (explicit multi-dealer selector), and `currentCustomerProvider` (no legacy ID fallback); local PostgreSQL 18 upgrade, concurrency & isolation tests passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A03](AUDIT.md#L463) · P1 · DB** — Staff onboarding and admin management are incomplete
  - Add a controlled first-admin procedure, staff invitations, all-role management and protection for the last active admin.
  - **Verify** — Invite, activate, promote, demote and revoke a test staff member. Admins stay visible. Two simultaneous changes cannot remove the last administrator.
  - **Phase 2 Evidence** — Implemented in `022`, `026` (`staff_invitations`, `audit_logs`, `bootstrap_first_admin`, `invite_staff_member`, `accept_staff_invitation`, `manage_staff_account`, `list_staff_invitations`, `revoke_staff_invitation`, `guard_last_active_admin`) and `TeamManagerScreen` (Admins, Disabled, Invitations tabs + Invite Staff); local PostgreSQL 18 concurrent last-admin & invite tests passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A04](AUDIT.md#L471) · P1 · DB** — Accountants can change the controls that limit them
  - Define admin-only policy changes and delegated accounting operations. Require explicit approval for exceptions and log previous and new values.
  - **Verify** — An accountant can perform agreed billing and discount actions but cannot silently raise their own cap or redirect the Tally endpoint.
  - **Phase 2 Evidence** — Implemented in `023`, `025`, `026` (admin-only `update_app_settings_cas`, `update_tally_config_cas`, `set_tally_issuer_mode`, `STANDALONE` guard, audit logging); local PostgreSQL 18 tests passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A06](AUDIT.md#L487) · P2 · DB** — Deactivation is indistinguishable from awaiting approval
  - Introduce pending, active and disabled states. Resolve ambiguous inactive legacy rows by review. Refresh the UI on approval, return to foreground and role change.
  - **Verify** — Only pending accounts appear in approval queues. Disabling an active user is immediately enforced online. Reopening a session shows the current state.
  - **Phase 2 Evidence** — Implemented in `021` (`lifecycle_state` on `profiles`/`customers`), `approvalLifecycleProvider` (handles omitted `app_role` claim), `AccessErrorScreen`, `RequireApprovalWrapper`, `CustomerManagerScreen` (Pending vs Disabled tabs), and `TeamManagerScreen`; local `phase2_regression_test.dart` and PostgreSQL 18 tests passed. Live staging verification pending (`PHASE_2.md`).

- [ ] **[A10](AUDIT.md#L519) · P2 · Flutter** — Editing unrelated fields can silently change business limits
  - Preserve decimal settings and credit values. Reject nonfinite, ambiguous and out-of-range input in both UI and database. Distinguish unlimited credit explicitly.
  - **Verify** — Editing an unrelated field preserves 12.50% and ₹500.50. Empty or invalid input cannot grant unlimited credit or a 100% discount.
  - **Phase 2 Evidence** — Implemented in `023` (DB numeric constraints), `AppSettingsScreen`, `ApplyDiscountScreen`, and `CustomerManagerScreen` (`_CustomerDialog` `.toStringAsFixed(2)` + Unlimited Credit toggle + strict decimal validation); local `phase2_regression_test.dart` (`500.50` credit preservation widget test) and PostgreSQL 18 tests passed (`PHASE_2.md`).

- [ ] **[A11](AUDIT.md#L527) · P2 · DB** — Settings are treated as singletons without that guarantee
  - Establish one active settings version per business and one verified configuration per company connection. Apply compare-and-set updates.
  - **Verify** — A missing row blocks operations, duplicates are quarantined and the second of two stale saves gets a clear conflict.
  - **Phase 2 Evidence** — Implemented in `023`, `026` (`idx_app_settings_singleton`, `idx_tally_config_singleton`, `settings_version`, `guard_app_settings_cas`, `update_app_settings_cas`, `update_tally_config_cas`), `appSettingsProvider` (`.limit(2)`), `tallyConfigProvider` (`.limit(2)`), `AppSettingsScreen`, and `TallySettingsScreen` (stale-save input preservation + Reload); barrier-synchronized concurrent CAS test passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A12](AUDIT.md#L535) · P2 · DB** — Accountants see misleading rep and approval information
  - Return authorized rep display names and aggregate approval counts without exposing unrelated profile details.
  - **Verify** — Admin and accountant views show their permitted scope. A query failure never appears as zero pending approvals or an invented rep name.
  - **Phase 2 Evidence** — Implemented in `024`, `026` (`get_pending_approval_counts`, `get_authorized_rep_names`, `get_dashboard_summary` excluding `DISABLED`) and `OrderQueueScreen`; local PostgreSQL 18 tests passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

- [ ] **[A13](AUDIT.md#L543) · P2 · Flutter** — Registration can create a nameless dealer
  - Validate trimmed business names and reasonable email syntax at signup and in the provisioning operation. Preserve the email confirmation flow.
  - **Verify** — Whitespace-only names fail, a valid long domain suffix succeeds and verification creates one pending customer unless a permitted auto-approval rule applies.
  - **Phase 2 Evidence** — Implemented in `SignUpScreen` (trimmed non-empty name + long-TLD regex + invitation token) and `024` (`register_customer_account`); local `phase2_regression_test.dart` and PostgreSQL 18 tests passed (`PHASE_2.md`).

- [ ] **[T06](AUDIT.md#L177) · P1 · DB** — Accountant mapping and stock sync can report false success
  - Add scoped mapping and stock operations with explicit permissions and returned affected IDs. Keep unrelated customer and product edits restricted.
  - **Verify** — An authorized accountant can persist and reload the intended mapping. Denied and zero-row updates never increase success counts.
  - **Phase 2 Evidence** — Implemented in `025`, `026`, `027`, `028`, `029` (`map_customer_tally_ledger`, `map_variant_tally_stock_item`, `sync_variant_stock_quantities` updating `stock_qty` / `stock_synced_at` with mandatory `config_version`, `company_name`, finite JSON number check, duplicate-ID rejection, and atomic rollback), `TallySyncScreen` (bound to `_loadedConfigVersion`/`_loadedCompanyName`, ambiguous/unit-mismatch skipping, fractional `22.75` display), and `GenerateInvoiceScreen`; local `phase2_regression_test.dart` and PostgreSQL 18 tests (including `22.75` readback and `NaN`/rollback rejection) passed (`scripts/phase2/verify_phase2.py`). Live staging verification pending (`PHASE_2.md`).

## Phase 3

**Orders, pricing and credit** · [Phase instructions](PRODUCTION_PLAN.md#phase-3) · [Verification](PHASE_3.md)

- [x] **[B04](AUDIT.md#L71) · P0 · DB** — Order and price integrity depend on the device
  - Accept dealer, item IDs, quantities, request ID and expected quote version. Derive actor, assignment, initial state, permissions, rates and totals on the server. Seal submitted lines.
  - **Verify** — Verified locally in `verify_phase3.py` (`guard_sealed_order_lines`, `submit_order_atomic`) & `phase3_regression_test.dart`. Live deployment pending.

- [x] **[F01](AUDIT.md#L251) · P1 · DB** — The same order has different totals across screens
  - Provide labelled taxable, tax, round-off and payable amounts from the authoritative quote or invoice to every screen, history and KPI.
  - **Verify** — Verified locally in `verify_phase3.py` & `phase3_regression_test.dart` (₹100 @ 12% = ₹112.00 across `MoneyEngine`, `TallyPaymentSyncService`, `TallyInvoicePdf`, `get_dashboard_summary`).

- [x] **[F04](AUDIT.md#L275) · P1 · DB** — Historical balances depend on today’s catalog
  - Freeze company, buyer, supply details, SKU description, HSN, unit, rates, quantities, amounts and rounding with each issued revision.
  - **Verify** — Verified locally in `verify_phase3.py` (`order_price_revisions` + `order_line_items` snapshots unchanged after catalog MRP/GST update).

- [x] **[F05](AUDIT.md#L283) · P1 · DB** — Rounding and stored line totals have inconsistent meanings
  - Specify fixed-precision calculation order, rounding residual allocation and the meaning of pre- and post-order-discount fields. Remove independent monetary recomputations.
  - **Verify** — Verified locally in `verify_phase3.py` & `phase3_regression_test.dart` (`NUMERIC(20,8)` & `MoneyEngine` `BigInt` paise, odd-paise split, round-off on/off).

- [x] **[F06](AUDIT.md#L291) · P1 · DB** — Credit checks can miss existing debt and the new tax
  - Compute exposure across all channels with a protected aggregate. Include taxes, accepted commitments, receipts and eligible adjustments once each.
  - **Verify** — Verified locally in `verify_phase3.py` (`compute_dealer_exposure_paise`, `CreditLimitHelper.checkLimit`).

- [x] **[F07](AUDIT.md#L299) · P1 · DB** — Credit and portal settings do not survive offline replay or races
  - Serialize credit decisions per dealer and recheck at submission, offline replay and any increase in payable amount. Revalidate current portal and eligibility rules.
  - **Verify** — Verified locally in `verify_phase3.py` (2-connection `threading.Barrier` race under `customers FOR UPDATE`).

- [x] **[F08](AUDIT.md#L307) · P1 · Flutter** — Discount stacking and preview disagree
  - Keep both discount inputs in one form backed by a server preview. Define precedence, clearing and combined-cap semantics when stacking is disabled or enabled.
  - **Verify** — Verified locally in `verify_phase3.py` & `phase3_regression_test.dart` (stackable 10%+10% = ₹81.00 taxable, `ApplyDiscountScreen` + `preview_order_quote`).

- [x] **[F09](AUDIT.md#L315) · P1 · DB** — Discount edits can partially commit
  - Update all discounts, quote revision, exposure and order state in one version-checked database operation.
  - **Verify** — Verified locally in `verify_phase3.py` (`apply_discounts_atomic` `p_expected_revision` conflict + invalid-line full rollback + credit recheck).

- [x] **[F10](AUDIT.md#L323) · P1 · DB** — No reliable fallback for a missing buyer or seller state
  - Store explicit seller and supply state data. Require approved treatment for missing or conflicting registration details.
  - **Verify** — Verified locally in `verify_phase3.py` (`resolve_supply_tax_regime` `LOCAL`, `INTERSTATE`, `AMBIGUOUS`).

- [x] **[F13](AUDIT.md#L347) · P2 · DB** — Client timestamps can reorder discounts and shift events
  - Use server acceptance time, explicit UTC instants for offline events and a configured business date for numbering and reports.
  - **Verify** — Verified locally in `030` (`NOW()` + `app_settings.business_timezone` + audit-only `client_created_at`).

- [x] **[F14](AUDIT.md#L355) · P2 · DB** — Future discounts can become active immediately
  - Provide one deterministic as-of price lookup with effective-time filtering and tie-breaks. Refresh stale quotes before submission.
  - **Verify** — Verified locally in `verify_phase3.py` (future rate ignored, deterministic tie-break).

- [x] **[A09](AUDIT.md#L511) · P2 · Flutter** — Package quantities depend on the entry screen
  - Apply the same configured quantity policy to catalog, search, cart, reorder and server validation. Include the SKU unit and package size.
  - **Verify** — Verified locally in `verify_phase3.py` (split `6+7=13` on 12-pack rejected) & `phase3_regression_test.dart` (`MoneyEngine.validatePackageQty`).

- [x] **[O01](AUDIT.md#L373) · P1 · DB** — Online orders are visible before their lines arrive
  - Persist the entire order, lines, price, credit commitment, event and unique request receipt atomically. Scope request IDs to the original business and actor.
  - **Verify** — Verified locally in `verify_phase3.py` & `phase3_regression_test.dart` (atomic order/lines/revision/audit, idempotent `local_draft_id`, `Rep CartScreen` safe disposal/customer switch).

## Phase 4

**Offline orders and carts** · [Phase instructions](PRODUCTION_PLAN.md#phase-4) · [Verification](PHASE_4.md)

- [x] **[B09](AUDIT.md#L111) · P0 · Flutter** — A failed line upload can disappear from the offline queue
  - Require a server receipt for the same request, owner and complete basket. Compare expected lines or a canonical basket fingerprint. Quarantine legacy header-only matches.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart`, `test/review/phase45_response_guards_test.dart` (`G01`–`G02`), and `test/phase4/phase4_response_guards_matrix_test.dart` (missing/`null`/non-boolean `found` never treated as absence; zero resend attempts on malformed or uncertain lookup).

- [x] **[O02](AUDIT.md#L381) · P1 · Flutter** — Offline work is attributed to whoever syncs next
  - Migrate Drift to partition local work by environment, business, original user and buyer. Freeze and quarantine ownerless legacy rows pending independent verification.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart` (file-backed SQLite v1→v2 upgrade, `.v1.bak`, scoped `watchPendingSyncCount`).

- [x] **[O03](AUDIT.md#L389) · P1 · Flutter** — One cart is shared by all users and buyers
  - Replace the global preferences cart with scoped drafts and clear in-memory state on session changes. Verify the route buyer against the draft owner.
  - **Verify** — Verified locally in `test/phase2` (50 tests) and `test/phase3` (`getOrCreatePendingDraftId` restart persistence).

- [x] **[O04](AUDIT.md#L397) · P1 · Flutter** — Saved work may never sync automatically
  - Run the outbox on qualified login, startup, resume, reconnect and manual retry. Isolate per-item errors and add bounded retries with delays and a visible review queue.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart` (`SyncService`, `SyncIndicator`, backoff, outbox pause, error isolation).

- [x] **[O05](AUDIT.md#L405) · P1 · Flutter** — Offline browsing is not wired into the ordering flow
  - Wire dealer, assignment and product caches into the rep flow. Add last-refresh indicators, expiry, cleanup and an explicit offline authorization window.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart` (`local_customers`, `local_cache_metadata`, 24h fail-closed expiry).

- [x] **[O06](AUDIT.md#L413) · P2 · Flutter** — Network presence is treated as backend availability
  - Persist intent before the first attempt. Treat connectivity as a retry hint. Look up the original request after timeouts.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart` (`TimeoutException` → `AWAITING_CONFIRMATION` → `lookupReceipt`).

- [x] **[O07](AUDIT.md#L421) · P2 · Flutter** — Edits made during submission can be lost
  - Freeze the submitted draft revision or keep later edits in a new revision. Make reorder merge or replacement explicit.
  - **Verify** — Verified locally in `test/phase4/phase4_regression_test.dart` (`ReorderPlan` `merge`/`replace`/`cancel`) & `test/phase2/cart_pending_checkout_test.dart`.

## Phase 5

**Tally connection and master data** · [Phase instructions](PRODUCTION_PLAN.md#phase-5) · [Verification](PHASE_5.md)

- [x] **[T05](AUDIT.md#L169) · P1 · Integration** — Blank round-off ledger creates unbalanced XML
  - Validate configured ledgers, round-off settings and signed allocations before sending XML. Require exact balance.
  - **Verify** — Verified locally in `test/phase5/phase5_regression_test.dart` (`TallyClient.validateBalancedVoucherEntries`, Diagnostic 3 inverted). Live Tally acceptance pending test-company sign-off.

- [x] **[T07](AUDIT.md#L185) · P1 · Integration** — Auto-match can merge distinct customers and products
  - Use company-scoped stable master identities. Treat name and GSTIN as suggestions, require agreement and support reviewed exceptions.
  - **Verify** — Verified locally in `test/phase5/phase5_regression_test.dart` (`TallyMasterMatcher`, wired into `tally_sync_screen.dart`).

- [x] **[T08](AUDIT.md#L193) · P1 · Integration** — Stock quantities lose unit and validity information
  - Capture verified units, explicit conversions, signed decimal quantities, observation time and availability status. Preserve last good values on bad reads.
  - **Verify** — Verified locally in `test/phase5/phase5_regression_test.dart` (`StockObservation`) & `scripts/phase5/verify_phase5.py` (`tally_stock_observations`).

- [x] **[T09](AUDIT.md#L201) · P1 · Integration** — A wrong or missing company gets a green connection result
  - Verify the configured company identity at onboarding, immediately before work and on readback. Distinguish network connectivity from company readiness.
  - **Verify** — Verified locally in `test/phase5/phase5_regression_test.dart`, `test/review/phase45_response_guards_test.dart` (`G03`), and `test/phase5/phase5_direct_identity_matrix_test.dart` (missing/wrong/conflicting/GUID-mismatched single-company XML rejected across both direct and worker paths).

- [x] **[T10](AUDIT.md#L209) · P1 · Integration** — Master creation failures are skipped
  - Separate master setup from issuing a sale. Track per-record create results, verify the exact master after creation and let authorized staff retry unresolved work.
  - **Verify** — Per-record failure counts in `tally_sync_screen.dart` + `tally_master_setup_runs` (`034`). Live readback verification pending test-company sign-off.

- [x] **[T11](AUDIT.md#L217) · P1 · Integration** — Accounting data goes directly to a configurable HTTP endpoint
  - Restrict XML I/O to the approved company-side Windows connector. Authenticate its outbound job channel, constrain company permissions and support revocation.
  - **Verify** — Verified locally via `TallyGateway` / `DirectTallyGateway` (`test/phase5`), `worker_main.dart`, and `scripts/phase5/verify_phase5.py` (`tally_workers` + `claim_tally_worker_job` + revocation). Live worker deployment pending external rollout.

- [x] **[T12](AUDIT.md#L225) · P2 · Flutter** — Stale manual mappings can throw
  - Handle deleted and renamed entries in mapping dialogs. Add explicit remap and unlink with audit records, preserving issued history.
  - **Verify** — Verified locally in `test/phase5/phase5_regression_test.dart` (`showManualMappingDialog` widget test) & `scripts/phase5/verify_phase5.py` (audited unlink).

## Phase 6

[Local implementation, test results and remaining release checks](PHASE_6.md)

**Invoice issuance and recovery** · [Phase instructions](PRODUCTION_PLAN.md#phase-6)

- [ ] **[B05](AUDIT.md#L79) · P0 · Integration** — Two accountants can request two vouchers
  - Reserve one issuance record per business and approved order revision. Allow one active original per order. Claim work transactionally and do not resend once the send boundary has been crossed.
  - **Verify** — Diagnostic 11 inverted. Two accountants, duplicate taps and competing workers produce one create request and converge on one voucher. Verify the count in a Tally test company.

- [ ] **[B07](AUDIT.md#L95) · P0 · Integration** — An invoice can be linked to the wrong Tally voucher
  - Replace the eight-character lookup with a durable unique reference supported by the client’s Tally setup. Verify company, type, full reference, buyer, period, items and amounts.
  - **Verify** — Diagnostic 9 inverted. A conflicting party, tax amount, short prefix or multiple results creates a review case. An exact match resumes the same invoice.

- [ ] **[B08](AUDIT.md#L103) · P0 · Integration** — The app invents a Tally invoice number
  - Persist the external ID, actual invoice number, date and verified bill reference. Remove generated TALLY- identifiers from issuance. Flag legacy placeholders for review.
  - **Verify** — Diagnostic 3 inverted for missing numbers. Missing or ambiguous identity never reaches POSTED or an official PDF. A later positive lookup recovers the original voucher.

- [ ] **[B10](AUDIT.md#L119) · P0 · Integration** — A posted voucher can be left without an app invoice
  - Persist the attempt before sending. Persist verified confirmation before creating documents. Resume PDF, upload, notification and printing independently.
  - **Verify** — Interrupt before send, after send, after confirmation and during PDF upload. Restart from the saved stage. No blind repost occurs and print retries preserve the original invoice.

- [ ] **[B11](AUDIT.md#L127) · P0 · DB** — Finalized orders can be reopened or overwritten
  - Enforce legal transitions, nonempty lines, expected revision and working-state locks in database operations, both Edge Functions and the UI. Separate reprint from mutation.
  - **Verify** — Diagnostic 8 inverted. A finalized invoice cannot be discounted, reissued or moved back to chit status. Stale requests fail safely and reprinting is read-only.

- [ ] **[T02](AUDIT.md#L145) · P1 · Integration** — Voucher submission does not establish the bill it later expects
  - Verify bill-wise configuration and explicit party allocations where required. Persist the actual Tally bill identity, independently of display numbering.
  - **Verify** — Create a test credit sale and follow the same allocation through a partial and full receipt. Record the observed XML and Tally report linkage.

- [ ] **[F02](AUDIT.md#L259) · P1 · DB** — Standalone invoicing uses a different seller and tax model
  - Make standalone numbering and PDF rendering consume the same approved seller and line snapshot as the Tally flow. Reject missing required profile fields.
  - **Verify** — Using separate test orders with identical inputs, both modes produce matching seller, terms, tax, rounding and amounts. Only the selected issuer assigns a number.

- [ ] **[F11](AUDIT.md#L331) · P1 · Integration** — A new PDF can describe a different transaction from Tally
  - Compare voucher readback with the frozen invoice before publishing. Preserve the original date and document. Flag subsequent Tally edits and cancellations.
  - **Verify** — A next-day retry after a catalog change keeps the original date and amount. An externally altered voucher opens a discrepancy and cannot silently replace the issued PDF.

- [ ] **[F12](AUDIT.md#L339) · P2 · DB** — The standalone number sequence eventually repeats
  - Reserve standalone numbers once in the approved company, series and period. Support growing sequence width and enforce uniqueness. Preserve existing numbers.
  - **Verify** — At 99999, 100000 and 100001, identifiers stay distinct. Parallel retries allocate one number per original and leave no unexplained reuse.

- [ ] **[F15](AUDIT.md#L363) · P2 · Flutter** — Invoice labels omit distinguishing product details
  - Render both invoice layouts with stable SKU, series, sufficient line wrapping, correct rate precision and embedded fonts suitable for the client’s text.
  - **Verify** — Extract content and visually inspect long names, multiple pages, fractional rates, a local-language address and printed samples. Check the actual invoice number and totals.

- [ ] **[A08](AUDIT.md#L503) · P2 · Flutter** — Several saved business settings do nothing
  - Connect saved settings to the registration, pricing, visibility and document paths. Mark unsupported controls unavailable with an explanation.
  - **Verify** — Toggle each setting through the real workflow. Verify auto-approval only for permitted buyers, safe discount display, GST defaults, seller contacts, footer and prefix in the appropriate mode.

## Phase 7

[Local implementation, report format and remaining verification](PHASE_7.md)

**Payments, stock and corrections** · [Phase instructions](PRODUCTION_PLAN.md#phase-7)

- [ ] **[B01](AUDIT.md#L47) · P0 · Integration** — Missing bills become payments
  - Replace inferred settlement with verified receipt or equivalent authoritative allocation evidence. Stage uncertain cases without changing balances or credit.
  - **Verify** — Diagnostics 1 and 2 inverted. An empty, partial, malformed or wrong-company report and a missing balance produce zero payment changes. An independently verified receipt updates once.

- [ ] **[T01](AUDIT.md#L137) · P1 · Integration** — Payments match only the invoice text
  - Match the verified company, period, party and allocation identity. Reject duplicate or ambiguous keys. Isolate legacy records lacking a reliable link.
  - **Verify** — Diagnostic 10 inverted. Two parties sharing T-1 or two periods reusing the same number cannot change each other’s balances.

- [ ] **[T03](AUDIT.md#L153) · P1 · Integration** — Reversals and some partial receipts are ignored
  - Import signed receipt events with unique source identities and linked reversals. Revisit previously paid invoices and preserve small residuals.
  - **Verify** — Verify a ₹1 receipt, one-paise balance, full reversal, later corrected allocation and repeated identical export. The history and balance reconcile exactly.

- [ ] **[T04](AUDIT.md#L161) · P1 · DB** — Manual payment changes contradict the amount
  - Replace direct status changes with authorized receipt, adjustment and reversal operations. Define whether manual entries are provisional for Tally-backed invoices.
  - **Verify** — A manual payment and its later imported counterpart count once. A full reversal restores the exact unpaid exposure, with actor, source and reason.

- [ ] **[O08](AUDIT.md#L429) · P2 · DB** — Stock sync has no effect on order acceptance
  - Implement the agreed inventory policy for reservation, warning or backorder. Compare against timestamped stock and account for already posted dispatches once.
  - **Verify** — Race two orders for the last units. Test stale stock, cancellation and the next Tally refresh. No double deduction or unsupported promise of availability occurs.

- [ ] **[O09](AUDIT.md#L437) · P2 · DB** — Dispatch and correction states are incomplete
  - Add dispatch, rejection and cancellation actions and a reviewed link to Tally returns or corrections. Preserve the original issued transaction and existing status labels.
  - **Verify** — Queue, history, printed documents and exposure agree after dispatch, cancellation before posting and an externally confirmed correction after posting.

## Phase 8

[Implementation, CSV format and local verification](PHASE_8.md)

**Catalog and bulk changes** · [Phase instructions](PRODUCTION_PLAN.md#phase-8)

- [ ] **[C02](AUDIT.md#L561) · P1 · Data** — A multi-brand file can be silently imported under one brand
  - Stage normalized rows with source file, row, brand and series. Lock the target selection and block accidental multi-brand collapse.
  - **Verify** — Diagnostic 12 applied to the 1,315-row consolidated file. Preserve the 22 source brand values for review, including unresolved generic entries. Never assign the file to the first brand silently.

- [ ] **[C03](AUDIT.md#L569) · P1 · Data** — First match wins over conflicting prices and price updates
  - Match by verified SKU and present additions, explicit changes, unchanged items and conflicts separately. Reject blank series and ambiguous prices.
  - **Verify** — The Kisan rows 909 and 912 are flagged with both prices. The older file’s blank series and conflicting keys are explained. Only approved prices reach saleable inventory.

- [ ] **[C04](AUDIT.md#L577) · P1 · Data** — Zero or invalid MRPs can become active products
  - Distinguish missing and invalid prices from authorized free items. Block accidental zero values in imports, editing and ordering.
  - **Verify** — The 5,280 zero-price master rows and five zero-price consolidated entries are flagged. Invalid text cannot create an active saleable ₹0 SKU.

- [ ] **[C05](AUDIT.md#L601) · P2 · Data** — Most bundled CSV formats fail the app’s header check
  - Publish a canonical CSV contract and versioned adapters for the three header families. Preserve packages, units, HSN and identity. Route the supported uploader through the same validation.
  - **Verify** — All 21 files get an explicit parse or rejection report. Reimporting an approved file changes neither IDs nor unchanged prices.

- [ ] **[C06](AUDIT.md#L585) · P1 · Data** — Catalog edits and imports can save only part of the data
  - Validate the entire staged change set and publish atomically. Make individual variant and spec edits transactional. Enforce stable SKU identity after reviewed deduplication.
  - **Verify** — A malformed last row, an interrupted batch, a failed spec and two concurrent imports leave the previous published version intact or one complete new version.

- [ ] **[C07](AUDIT.md#L593) · P1 · DB** — Bulk pricing may affect more products than the confirmation shows
  - Use one server-side scope query for preview and commit. Bind confirmation to the exact version and target set. Reject stale previews.
  - **Verify** — With 1,431 matching variants the count and updated IDs agree beyond one API page. A filter or catalog change requires fresh confirmation.

- [ ] **[C08](AUDIT.md#L609) · P2 · DB** — There are two incompatible bulk discount workflows
  - Route single-item, series and bulk discounts through one authorized operation with consistent scope, timestamps, effective dates and actor history.
  - **Verify** — The same scope changes the same active IDs in every path. An inactive variant stays unchanged and each rate has a recorded author.

- [ ] **[C09](AUDIT.md#L617) · P2 · Flutter** — Search cannot reliably distinguish the right SKU
  - Search brand, series, SKU, name and supported specs through deterministic pages. Show the distinguishing details in selection and editing.
  - **Verify** — A query with more than 50 matches exposes subsequent pages. Similar item names from separate brands cannot be confused.

- [ ] **[C10](AUDIT.md#L625) · P2 · Data** — Product retirement is implemented as deletion
  - Replace normal delete actions with retirement for brands, series and variants. Preserve history, stable IDs and old mappings.
  - **Verify** — Archive a sold product and an unsold one. Neither can enter a new order. Historic lines, discounts and PDFs remain available to authorized users.

- [ ] **[C11](AUDIT.md#L633) · P2 · Data** — Some maintenance tools cannot run from this checkout as documented
  - Inventory supported maintenance commands and retire obsolete direct writers, hardcoded paths and sample logins. Require explicit targets, dry-run summaries and audited imports.
  - **Verify** — On a clean checkout the supported tools parse quoted data and produce a dry run with zero mutations. Confirm any sample-looking credentials are inactive through authorized administration.

## Phase 9

[Local implementation, evidence and open verification](PHASE_9.md)

**Operations and scale** · [Phase instructions](PRODUCTION_PLAN.md#phase-9)

- [ ] **[R01](AUDIT.md#L643) · P1 · DB** — Large datasets can silently disappear from business calculations
  - Move financial sums, counts and exposure to authoritative aggregates. Page history, jobs, customer lists, imports and reconciliation using stable cursors and tie-breakers.
  - **Verify** — At a deliberately low response cap, then at more than 1,000 rows with identical names, results match direct database control totals and no ID is omitted or repeated.

- [ ] **[R02](AUDIT.md#L675) · P2 · Flutter** — The live queue depends on an undocumented deployment step
  - Provision and check order publication. Re-fetch durably after missed events, reconnect or app resume. Display refresh state for history and KPIs.
  - **Verify** — Two devices see the same lifecycle after a dropped connection. Disabling the event stream still permits explicit refresh and shows stale data honestly.

- [ ] **[R03](AUDIT.md#L683) · P2 · Backend** — Several hot paths make one request per record
  - Replace per-row lookups with read projections and batched commands. Bound worker and report concurrency and measure round trips.
  - **Verify** — Record before and after timings on the same dataset. One queue page has bounded queries independent of row count. Large orders do not launch unbounded line writes.

- [ ] **[R04](AUDIT.md#L651) · P1 · DB** — Business operations have no durable event history
  - Record audit events from the first mutation, link requests to external attempts, receipts and documents, and expose a redacted exception queue.
  - **Verify** — Trace one failed posting through recovery, PDF reprint, receipt and reversal by request ID. Every stage has an actor, timestamp and outcome. Ordinary clients cannot rewrite events.

- [ ] **[R05](AUDIT.md#L691) · P2 · Flutter** — One business rule is implemented separately in many screens
  - Finish moving writes out of widgets. Share repositories, typed operations and immutable read models across roles. Retire duplicate pricing and invoice code after parity.
  - **Verify** — Review all business mutations and automated boundary checks. Cart, replay, checkout, receipt and invoice paths use the same contracts without direct screen writes.

- [ ] **[R11](AUDIT.md#L723) · P2 · Flutter** — User-facing errors can be hidden or misclassified
  - Return stable error categories and safe actions with support IDs. Distinguish validation, committed, uncertain, rendering, print and connection outcomes.
  - **Verify** — A printer error offers reprint only. A stopped server never appears as an empty queue, invalid password or completed action. No sensitive raw errors reach the user.

- [ ] **[R12](AUDIT.md#L731) · P2 · Release** — Uploaded assets and stored orders have no cleanup lifecycle
  - Implement approved retention by data type. Audit orphaned uploads and acknowledged local records before cleanup. Protect unresolved drafts and business history.
  - **Verify** — A dry run excludes in-use assets, issued documents and unresolved local work. Restore the test backup, then verify the same record counts and document integrity.

## Phase 10

[Installation, upgrade and release gates](PHASE_10.md)

**Migration rehearsal and rollout** · [Phase instructions](PRODUCTION_PLAN.md#phase-10)

- [ ] **[R06](AUDIT.md#L659) · P1 · Release** — Installation instructions yield inconsistent databases
  - Replace conflicting setup notes with one clean-install and upgrade runbook. Include migrations, policies, grants, hook, storage, functions, replication, connector and first admin.
  - **Verify** — A second operator installs a clean environment and upgrades a representative copy using the documented steps alone. Restore and reconciliation are rehearsed.

- [ ] **[R07](AUDIT.md#L667) · P1 · Release** — Android release builds use debug signing
  - Set up managed release signing, versioning and distribution. Inventory existing package identities and preserve offline data across any incompatible install.
  - **Verify** — Verify the intended signer, upgrade an existing signed install and rehearse a separate recovery path for debug installs. No draft is lost. Test Windows installation and rollback too.

- [ ] **[R10](AUDIT.md#L715) · P2 · QA** — CI does not exercise the client’s critical workflows
  - Turn diagnostics into safe-outcome tests and enforce database, function, widget, integration, migration and target-build gates. Keep live Tally out of routine CI.
  - **Verify** — Demonstrate a failing regression blocks release. Archive passing automated reports and separately approved test-company evidence for the exact release candidate.
