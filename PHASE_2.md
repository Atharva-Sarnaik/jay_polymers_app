# Phase 2 — Accounts, Permissions, Dealer Identity and Business Settings

**Status:** Implemented, Self-Reviewed & Locally Verified (PostgreSQL 18 + Flutter test/build suites + CI workflow). Live Supabase cloud deployment, Edge Function execution, and real TallyPrime testing remain pending external deployment.

## 1. Remaining Phase 1 Corrections Closed (`020_remaining_phase1_safeguards.sql`, `026`)
- **P1-C1**: Updated `supabase/functions/generate-invoice/index.ts` so `lineTotals` sent to `finalize_standalone_invoice` reflect the post-`order_discount_pct` `effective_unit_price` and `line_total`.
- **P1-C2**: Added `build_order_issuance_snapshot` (`020`, restricted in `026` via `REVOKE ALL ... FROM PUBLIC, anon, authenticated` and internal caller check) capturing seller details, buyer details, `order_discount_pct`, `invoiced_at`, `financial_period`, and complete `line_items` (variant description, brand, series, HSN, unit, MRP, discounts, GST rate). Updated `GenerateInvoiceScreen._finalizePostedTallyPdf` and `TallyInvoicePdf.build` to reconstruct PDFs from `issuance_snapshot` and `invoicedAt` without reading live catalog tax rates/units.
- **P1-C3**: Required mandatory matching `issuance_attempt_id` in `finalize_tally_invoice` whenever `orders.issuance_attempt_id` is set, and routed legacy `POSTED` orders (`attemptId == null`) in `GenerateInvoiceScreen` to `finalize_legacy_tally_invoice_pdf`.
- **P1-C4**: Tightened `guard_protected_order_fields` to remove the blanket admin/accountant direct-write bypass on protected order/invoice/payment fields, and added `update_order_payment_status_manual` RPC wired to `OrderDetailScreen`.

---

## 2. Phase 2 Findings & End-to-End Traceability (`021`–`026`)

| ID | UI Entry Point & Flutter Caller | Provider / Service | Backend RPC & DB Enforcement | Verification |
| :--- | :--- | :--- | :--- | :--- |
| **A01** | `MyCustomersScreen` (`_showAddCustomerDialog`, `_showCreateAndOrderDialog`) | `myCustomersProvider` (`lifecycle_state = 'ACTIVE'`), persistent `pendingClientOpId` | `create_or_select_dealer_atomic`, `submit_order_atomic`, `customers_select_assigned_employee` RLS (`024`, `026`) | Concurrent idempotency + assignment isolation verified in `verify_phase2.py`. |
| **A02** | `CustomerManagerScreen` (Invitations & Links tab), `SignUpScreen` (optional Invitation Token) | `currentCustomerProvider`, `activeDealerMembershipsProvider`, `dealerInvitationsProvider`, `dealerMembershipsProvider` | `dealer_memberships`, `dealer_invitations`, `handle_new_user` (`skip_auto_customer`), `create_dealer_invitation`, `accept_dealer_invitation`, `revoke_dealer_invitation`, `revoke_dealer_membership` (`021`, `026`) | Concurrent invitation acceptance, single-use check, non-merging duplicate names, cross-customer isolation verified in `verify_phase2.py`. |
| **A03** | `TeamManagerScreen` (Sales Reps, Accountants, Administrators, Pending, Disabled, Invitations tabs + Invite Staff FAB) | `repsProvider`, `accountantsProvider`, `adminsProvider`, `pendingEmployeesProvider`, `disabledStaffProvider`, `staffInvitationsProvider` | `staff_invitations`, `audit_logs`, `bootstrap_first_admin`, `invite_staff_member`, `accept_staff_invitation`, `manage_staff_account`, `list_staff_invitations`, `revoke_staff_invitation`, `guard_last_active_admin` (`022`, `026`) | Genuine concurrent last-admin disable test, invite/accept, and bootstrap rejection verified in `verify_phase2.py`. |
| **A04** | `AppSettingsScreen`, `TallySettingsScreen`, `TallySyncScreen`, `OrderDetailScreen` | `roleProvider`, `TallyCapabilityPolicy` | Admin-only `update_app_settings_cas`, `update_tally_config_cas`, `set_tally_issuer_mode`, `manage_staff_account`; accountant-scoped `map_customer_tally_ledger`, `map_variant_tally_stock_item`, `sync_variant_stock_quantities`, `update_order_payment_status_manual` (`023`, `025`, `026`) | Accountant denied settings/issuer changes & permitted mapping verified in `verify_phase2.py`. |
| **A06** | `CustomerManagerScreen` (Pending vs Disabled tabs), `TeamManagerScreen`, `AccessErrorScreen`, `RequireApprovalWrapper` | `approvalLifecycleProvider` (resolves `profiles` & `dealer_memberships` even when JWT `app_role` claim is omitted) | `lifecycle_state` (`PENDING`, `ACTIVE`, `DISABLED`) on `profiles` and `customers`, `sync_lifecycle_is_active` trigger (`021`) | `phase2_regression_test.dart` (`RequireApprovalWrapper`, `AccessErrorScreen`) + `verify_phase2.py`. |
| **A10** | `CustomerManagerScreen` (`_CustomerDialog` with Unlimited Credit toggle + 2-decimal validation), `AppSettingsScreen`, `ApplyDiscountScreen` | `AppSettings`, `Customer` | DB numeric range constraints (`023`) + strict Flutter regex validation (no `?? 0` or `.toStringAsFixed(0)` rounding) | `CustomerDialog` `500.50` address-edit widget test + `12.50%` CAS test in `phase2_regression_test.dart` & `verify_phase2.py`. |
| **A11** | `AppSettingsScreen` & `TallySettingsScreen` (stale-version conflict SnackBar preserving unsaved input + Reload action) | `appSettingsProvider` & `tallyConfigProvider` (`.limit(2)` singleton check) | `idx_app_settings_singleton`, `idx_tally_config_singleton`, `guard_app_settings_cas`, `update_app_settings_cas`, `update_tally_config_cas` (`023`, `026`) | Genuine 2-connection barrier concurrent CAS test in `verify_phase2.py`. |
| **A12** | `OrderQueueScreen` (`repNameProvider`, `pendingApprovalCountsProvider`), `KpiDashboardScreen` | `kpiSummaryProvider`, `repNameProvider`, `pendingApprovalCountsProvider` | `get_authorized_rep_names`, `get_pending_approval_counts`, `get_dashboard_summary` (counting `lifecycle_state = 'PENDING'` only) (`024`, `026`) | `get_dashboard_summary` vs `get_pending_approval_counts` parity (excluding `DISABLED`) verified in `verify_phase2.py`. |
| **A13** | `SignUpScreen` (trimmed name + long-TLD regex + optional invitation token) | `SignUpScreen._signUp` | `register_customer_account`, `handle_new_user` (`024`, `026`) | `SignUpScreen` widget test + `register_customer_account` whitespace rejection in `verify_phase2.py`. |
| **T06** | `TallySyncScreen._loadAll` (awaits `tallyConfigProvider.future`), `GenerateInvoiceScreen` (ledger & item mapping) | `TallyCapabilityPolicy`, `tallyConfigProvider` | `map_customer_tally_ledger`, `map_variant_tally_stock_item`, `sync_variant_stock_quantities` (enforcing `issuer_mode = 'TALLY'`, `config_version`, `company_name`, non-zero row count) (`025`, `026`) | Cold-start capability unit test + wrong-company / 0-row failure checks in `verify_phase2.py`. |

---

## 3. Migrations & Deployment Order
Apply in strict order:
1. `020_remaining_phase1_safeguards.sql`
2. `021_dealer_memberships_and_lifecycle.sql`
3. `022_staff_invitations_and_admin.sql`
4. `023_settings_versioning_and_permissions.sql`
5. `024_dealer_creation_assignments_and_reporting.sql`
6. `025_tally_mapping_and_stock_operations.sql`
7. `026_phase2_completion_fixes.sql`
8. `027_phase2_final_review_fixes.sql`
9. `028_phase2_targeted_final_corrections.sql`
10. `029_phase2_remaining_regression_fixes.sql`

### Client Compatibility & Upgrade Order
- Deploy migrations `020`–`028` before rolling out clients that use `create_or_select_dealer_atomic(..., p_is_unlimited_credit)` and `sync_variant_stock_quantities(..., p_expected_config_version, p_expected_company_name)`.
- `sync_legacy_customer_credit_mode` (`028`) preserves compatibility for older clients updating `customers.credit_limit > 0` without supplying `is_unlimited_credit`.

### First Administrator Bootstrap Procedure
1. Create the initial admin user in Supabase Auth (or sign up normally, which creates no admin profile).
2. Execute `SELECT bootstrap_first_admin('<auth_user_uuid>', '<Admin Full Name>');` from a trusted `service_role` / SQL Editor session.
3. Once one active `admin` exists, `bootstrap_first_admin` rejects all subsequent calls.

### Role-by-Operation Permission Matrix
- **Admin**: Staff onboarding/invitations/promotion/demotion/disable/reactivate, dealer approval/invitations/membership revocation, `app_settings` & `tally_config` CAS updates, `STANDALONE` authorization, `set_tally_issuer_mode`, audit log read.
- **Accountant**: Order processing, chit generation, discounts within `max_accountant_discount_pct`, invoice generation, manual payment status (`update_order_payment_status_manual`), Tally ledger/item mapping & stock qty sync (`TALLY` mode with matching `config_version` and `company_name`), payment preview (no writes).
- **Employee (Rep)**: Assigned dealers only (`employee_customer_assignments`), `create_or_select_dealer_atomic`, catalog, order submission, own order history, scoped offline drafts.
- **Customer**: Verified active `dealer_memberships` only — catalog (discount-masked when `customer_show_discounts = FALSE`), self-service ordering when enabled, own dealer orders & authorized invoice PDFs.

### Cart Persistence & Reconciliation Protocol (`CartNotifier`)
- **Line Provenance & Checkout Snapshot Ownership**: Each `CartItem` carries a persistent `lineId` (legacy items without `line_id` default to `'legacy_<variantId>'` on restore). Before any `await` (including `CreditLimitHelper.checkLimit`), `CustomerCartScreen` and `CartScreen` capture an immutable `CartCheckoutSnapshot` (`operationId = localDraftId`, `userId`, `scopeId`, `basketId = _activeRevision`, `submittedQtyByVariantId`, `submittedLineIdsByVariantId`).
- **Synchronous Active-Scope Transitions & Serialized I/O**: Active-scope mutations (`addItem`, `setVariantQty`, `setQty`, `removeItem`, `clear`) and active-scope `clearSubmittedBasket` update `state` and `_activeRevision` synchronously before yielding, then enqueue immutable snapshots onto `_enqueue`. Switching to another dealer does not cancel pending saves for the previous dealer, and `_restoreCart` re-checks `_activeUserId` and `_activeScopeId` before publishing to `state`.
- **Replacement vs Continuous-Line Distinction**: Emptying a basket (`removeItem` of the last line or `clear()`) rotates `_activeRevision` immediately; removing and re-adding a single line in a multi-line cart assigns a new `lineId`. `clearSubmittedBasket` skips deduction if `basketId` changed or a line's `lineId` differs, while deducting only `submittedQty` from continuous lines. Duplicate `operationId` completions are idempotent via `_appliedOpIds`.
- **Idempotent Snapshot Reconciliation & Readback Verification**: `clearSubmittedBasket` records `base_fingerprint`, `expected_fingerprint`, `expected_items`, `revision`, and `op_id` in `_submittedReconcileKey` on cleanup failure, `_restoreCart` applies `expected_items` only when `base_fingerprint` and `revision` match, and `_persistCart` / `_migrateLegacyBasket` verify writes via `prefs.reload()`.
- **Simulated vs Live Scope**: Pending-checkout, storage-pause (`_PauseDelete`), and fault-injection tests used `InMemorySharedPreferencesStore` / `SharedPreferences.setMockInitialValues` and injectable online/offline submission callbacks; live Supabase cloud deployment and live TallyPrime remain unexecuted.

---

## 4. Verification Results
- `python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`001`–`029`, exit 0).
- `python scripts/phase1/verify_db_rls.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`ALL PHASE 1 POSTGRESQL RLS/GRANT/STORAGE CHECKS PASSED`, exit 0).
- `python scripts/phase2/verify_phase2.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`ALL PHASE 2 POSTGRESQL CHECKS PASSED`, including `029` legacy `-5.00` stock preservation, `37.25` readback, `NaN`/negative/duplicate-ID/atomic-rollback stock sync checks, missing/null/whitespace `handle_new_user` business-name checks, and Phase 1 -> `029` upgrade; exit 0).
- `flutter pub get --offline --enforce-lockfile` — **Passed** (exit 0).
- `flutter analyze --no-pub --no-fatal-infos` — **Passed** (exit 0; 0 errors, 0 warnings, 81 info).
- `flutter test --no-pub test/phase0_config_test.dart` — **6 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2/cart_pending_checkout_test.dart` — **Before fix:** 2 passed, 3 failed (exit 1: paused cleanup lost `elbow` -> `[0, 0]`; `online=true/false replacement=true` returned `[4, 4]` instead of `[6, 6]`). **After fix:** **5 passed, 0 failed** (exit 0; `[0, 1, 'elbow', 1]`, `[4, 4]` for controls, `[6, 6]` for replacements).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2/cart_restart_regression_test.dart test/phase2/cart_reconciliation_fault_test.dart` — **16 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2/cart_migrated_checkout_test.dart` — **Before fix:** 1 passed (`scoped`), 2 failed (`auto`, `manual` returned `[6, 6, 6]`). **After fix (`_decodeCart` fallback `lineId: (m['line_id'] as String?) ?? 'legacy_${variant.id}'`):** **3 passed, 0 failed** (`[4, 4, 4]` across `scoped`, `auto`, `manual`, Dealer B `7`).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2` — **50 passed, 0 failed** (exit 0; includes all 21 cart restart/fault/pending tests, 25+ remaining Phase 2 checks, 3 migrated checkout tests, and `Fix 5e`).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json` — **109 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart` — **3 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/known_failures_test.dart` — **Expected failure on P12** (exit 1; preserved for Phase 8).
- `flutter build windows --debug --dart-define-from-file=config/test.example.json` — **Passed** (exit 0).
- `flutter build apk --debug --dart-define-from-file=config/test.example.json` — **Passed** (exit 0).
- `git diff --check` — **Passed** (exit 0).
