# Phase 1 — Immediate Safeguards

**Status:** Implemented & Locally Verified (Cloud deployment, live Edge Function execution, and real TallyPrime company verification remain out of scope for Phase 1).

## 1. Issue-by-Issue Implementation Summary

| ID | Priority | Scope | Summary of Changes | Verification Status |
| :--- | :--- | :--- | :--- | :--- |
| **B02** | P0 | DB / Auth | Enforced live active membership (`is_active_user()`) and live role (`get_my_role()`) across RLS policies, `custom_access_token_hook()` (revoked public/anon/authenticated execute, emits `app_role` only when `is_active = TRUE`), and `handle_new_user()` (ignores client-supplied staff/admin roles). | Verified locally via PostgreSQL 18 RLS/grant/hook tests (`scripts/phase1/verify_db_rls.py`). Live Supabase Auth JWT refresh pending cloud deployment. |
| **A05** | P1 | DB / Flutter | Restricted `tally_config` SELECT to active admin/accountant, `discount_rate_history` SELECT to active staff, `app_settings` SELECT to `is_active_user()`, and recreated `variants_with_current_discount` view masking `current_discount_rate` to `0` for customers when `customer_show_discounts = FALSE`. Updated `variantsForSeriesCustomerProvider` to query the safe view. | Verified locally via PostgreSQL 18 RLS/view tests (`scripts/phase1/verify_db_rls.py`). |
| **B03** | P0 | DB / Storage / Edge / Flutter | Added `normalize_invoice_object_name`, NULL-safe `can_access_invoice_object`, `get_authorized_invoice_path` RPC, and `guard_protected_order_fields` trigger (`017`) preventing direct manipulation of `invoice_pdf_url` / financial fields by ordinary users; tightened Storage policies and client downloads (300s signed URLs). | Verified locally via PostgreSQL 18 Storage policy/RPC/trigger tests (`scripts/phase1/verify_db_rls.py`). Live Storage signed-URL download pending cloud deployment. |
| **A07** | P2 | Flutter | Removed default-to-`AppRole.employee` fallback in `AppRoleExt.fromString` (now returns `AppRole?`). Unified `_resolveRole` in `auth_provider.dart`, added `refreshSession()`, created `AccessErrorScreen` (`/access-error`) with retry and sign-out actions, and routed missing/unknown/revoked roles safely. | Verified via `test/widget_test.dart` and `test/phase1_regression_test.dart`. |
| **F03** | P1 | Flutter / DB / Edge | Blocked cart/order/discount/invoice actions while `appSettingsProvider` is loading, errored, or missing (`id.isEmpty`), with retry UI. Hardened `submit_order_atomic` and `apply_discounts_atomic` (`017`) to explicitly fail when `app_settings` is missing, duplicated, or incomplete. Updated `generate-chit` and `generate-invoice` Edge Functions. | Flutter UI/state guards verified via `test/phase1_regression_test.dart` (`P04`); PostgreSQL 18 missing-settings & RPC checks passed (`scripts/phase1/verify_db_rls.py`). Live Edge Function invocation pending cloud deployment. |
| **B06** | P0 | Flutter / DB / Edge | Enforced explicit `issuer_mode === 'standalone'`, singleton `tally_config`/`app_settings`, and `config_version` checks in `generate-invoice/index.ts`. Added durable server-side reservation (`reserve_tally_invoice_issuance`), immediate voucher identity persistence (`record_tally_voucher_posted`), and PDF recovery mode (`finalize_tally_invoice` + `Complete PDF & Finalize Invoice`) in `017` and `GenerateInvoiceScreen`. | Verified via `test/phase1_regression_test.dart` (`P07`–`P09`, `P11`, `Test 10`, `Test 15`, `Test 16`, `Test 20`, recovery test), `tool/phase0/isolated_test.dart`, and PostgreSQL 18 RPC tests (`scripts/phase1/verify_db_rls.py`). Live Edge Function & real Tally verification pending deployment. |
| **T13** | P2 | Flutter | Added `TallyValidationException`, strict `_validateResponseEnvelope`, `_parseOptionalNonNegativeInt` (never coerces malformed counters to 0), `_parseStrictMoney`, `parseStockClosingQty`, paise-safe voucher matching (non-null amount, GUID/MasterID, FY match), wrong-company, and ambiguous-company rejection in `TallyClient`. | Verified via `test/phase1_regression_test.dart` (`P01`–`P03`, `P09`, `P10`, `Test 12`, strict XML/paise tests) and `test/tally_test.dart`. |
| **T14** | P2 | Flutter | Enforced operation-specific `TallyCapabilityPolicy` switches across Overview, `TallySyncScreen` (ledgers, stock items, stock qty, matching, payment preview), and `GenerateInvoiceScreen`. Restricted `TallyPaymentSyncService.syncPayments` to **preview-only** (`canApplyPaymentWrites => false`, zero DB writes, `Preview Only` UI labels). | Verified locally via `test/phase1_regression_test.dart` (`P01` + `Test 19`, `TallyCapabilityPolicy` tests). Live Tally/cloud verification pending deployment. |
| **Step 4** | P0/P1 | Flutter / DB | Scoped `CartNotifier` storage key by `userId`. Tracked offline draft ownership (`offline_draft_owners_v1`), rechecked session before & after sync, preserved failed/conflicting drafts locally, and hardened `submit_order_atomic` (`017`) to deduplicate only when owner, customer, and complete line items match. | Verified via `test/phase1_regression_test.dart` (`P05`, `P06` + `Test 17`) and PostgreSQL 18 deduplication conflict tests (`scripts/phase1/verify_db_rls.py`). |

---

## 2. Files Changed & Created

### SQL Migrations
- `supabase/migrations/016_phase1_safeguards.sql` (new additive migration)
- `supabase/migrations/017_phase1_review_fixes.sql` (new additive migration for independent review corrections)
- `supabase/migrations/018_phase1_second_review_fixes.sql` (new additive migration for second independent review corrections)
- `supabase/migrations/019_phase1_final_corrections.sql` (new additive migration for targeted final corrections)
- `supabase/migrations/020_remaining_phase1_safeguards.sql` (new additive migration closing `P1-C1`–`P1-C4`: standalone order-discount line totals, full line-item `issuance_snapshot`, mandatory `attempt_id` + `finalize_legacy_tally_invoice_pdf`, and `update_order_payment_status_manual` + strict `guard_protected_order_fields`)

### CI & Configuration
- `.github/workflows/ci.yml`

### Supabase Edge Functions (Not Deployed)
- `supabase/functions/generate-chit/index.ts`
- `supabase/functions/generate-invoice/index.ts`

### Flutter Application (`jay_polymers_app/`)
- `lib/core/auth/auth_provider.dart`
- `lib/core/db/offline_repository.dart`
- `lib/core/db/sync_service.dart`
- `lib/core/router/app_router.dart`
- `lib/core/supabase/storage_service.dart`
- `lib/core/tally/tally_capability.dart` (new)
- `lib/core/tally/tally_client.dart`
- `lib/core/tally/tally_payment_sync.dart`
- `lib/features/accountant/screens/apply_discount_screen.dart`
- `lib/features/accountant/screens/generate_invoice_screen.dart`
- `lib/features/accountant/screens/order_detail_screen.dart`
- `lib/features/admin/screens/kpi_dashboard_screen.dart`
- `lib/features/admin/screens/tally_sync_screen.dart`
- `lib/features/auth/access_error_screen.dart` (new)
- `lib/features/auth/login_screen.dart`
- `lib/features/customer/screens/customer_cart_screen.dart`
- `lib/features/customer/screens/customer_order_detail_screen.dart`
- `lib/features/customer/screens/customer_variant_catalog_screen.dart`
- `lib/features/rep/providers/cart_provider.dart`
- `lib/features/rep/screens/cart_screen.dart`
- `lib/shared/screens/splash_screen.dart`

### Tests & Verification Scripts
- `jay_polymers_app/test/phase1_regression_test.dart` (new)
- `jay_polymers_app/test/tally_test.dart`
- `jay_polymers_app/test/widget_test.dart`
- `jay_polymers_app/tool/phase0/isolated_test.dart`
- `jay_polymers_app/tool/phase0/known_failures_test.dart`
- `scripts/phase1/verify_db_rls.py` (new)

---

## 3. SQL Migration & Authorization Changes (`016_phase1_safeguards.sql`)

1. **Live Membership & Role Functions (`B02`)**:
   - `get_my_role()` and `is_active_user()` (`SECURITY DEFINER`, `SET search_path = public`) query `public.profiles` for `auth.uid()`, returning `NULL` / `FALSE` for inactive, pending, or missing profiles.
   - `handle_new_user()` sanitizes signup metadata and forces new signups to `'customer'` (with `is_active = TRUE`) or pending `'employee'` (`is_active = FALSE`), ignoring client-supplied `'admin'` or `'accountant'` roles.
   - `custom_access_token_hook(event jsonb)` emits `app_role` only when `is_active = TRUE` and revokes `EXECUTE` from `PUBLIC`, `anon`, and `authenticated`.
   - Hardened `apply_bulk_discount_rate` and `apply_bulk_gst_hsn` with explicit active-role checks and `SET search_path = public`.
2. **Catalog & Discount Visibility (`A05`)**:
   - `tally_config` SELECT restricted to active `admin` / `accountant`.
   - `discount_rate_history` SELECT restricted to active `admin` / `accountant` / `employee`.
   - `app_settings` SELECT restricted to `is_active_user()`.
   - `variants_with_current_discount` view masks `current_discount_rate` to `0` for non-staff when `customer_show_discounts = FALSE` and filters out rows for inactive users.
3. **Private Invoice Storage Isolation (`B03`)**:
   - Added `normalize_invoice_object_name(text)`, `can_access_invoice_object(text)`, and `get_authorized_invoice_path(uuid)` RPC.
   - Updated `invoices_auth_read`, `chits_edge_insert`, and `invoices_edge_insert` Storage policies to enforce owning order/customer or authorized active staff checks.
4. **Order/Discount/Tally Constraints (`F03`, `B06`)**:
   - Extended `orders_tally_sync_status_check` to allow `'UNCERTAIN'`.
   - Added `apply_discounts_atomic(p_order_id uuid, p_lines jsonb)` RPC enforcing `app_settings` discount caps, stacking rules, and order status guards.

---

## 4. Tally Compatibility, Intentional Restrictions & Payment Preview

- **Preserved**: Existing Tally XML voucher structure, ledger mappings, `ORD-` reference format, per-variant GST rates, invoice numbering, and PDF layouts.
- **Explicit Issuer Mode**: `TallyCapabilityPolicy` resolves `TallyIssuerMode.unconfigured`, `TallyIssuerMode.tally`, or `TallyIssuerMode.standalone`. When `tally_config` is loading, errored, or missing, invoice issuance is blocked. Standalone mode cannot be invoked when `tally_config.is_enabled == true`.
- **Uncertain Outcomes**: If `postSalesVoucher` encounters a timeout or ambiguous response, the order is marked `tally_sync_status = 'UNCERTAIN'` and the UI displays `"Check Tally before retrying"`, blocking automatic reposting.
- **Strict XML Parsing**: `TallyClient` validates company name, error tags/counters, voucher uniqueness, and numeric balances (`parseStockClosingQty` and `_parseStrictMoney` throw `TallyValidationException` on missing/empty balances).
- **Payment Sync Preview-Only (`T14`)**: `TallyPaymentSyncService.syncPayments` returns `TallyPaymentPreview` (`wouldMarkPaid`, `wouldMarkPartial`, `proposals`) with `markedPaid: 0`, `markedPartial: 0`, and zero database writes until Phase 7. Both Admin Overview and Tally Sync UI label payment sync as `Preview Only`.

---

## 5. Offline Data Protection (Step 4)

- `CartNotifier` stores cart state per `userId` (`rep_cart_v1_<userId>`) and clears in-memory state on logout or user change.
- `OfflineRepository` records `ownerUserId` in `SharedPreferences` (`offline_draft_owners_v1`) and rejects empty orders.
- `SyncService.syncPendingOrders()` refuses to submit drafts whose `ownerUserId` is missing (legacy unowned drafts) or belongs to a different user, preserving them locally for review, and never clears pending status if order or line submission fails.

---

## 6. Verification Results (Before vs. After)

| Check | Phase 0 Baseline | Phase 1 Result |
| :--- | :--- | :--- |
| `flutter pub get --offline --enforce-lockfile` | Passed | **Passed** (exit 0) |
| `flutter analyze --no-pub --no-fatal-infos` | Not listed as error | **Passed** (**exit 0**; 0 errors, 0 warnings, 76 `info` diagnostics) |
| `flutter test --no-pub test/phase0_config_test.dart` (missing-config check) | Passed | **6 passing, 0 failing** (exit 0) |
| `flutter test --no-pub --dart-define-from-file=config/test.example.json` | 41 passing | **59 passing, 0 failing** (exit 0) |
| `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart` | 3 passing | **3 passing, 0 failing** (exit 0) |
| `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/known_failures_test.dart` | 12 failing (`P01`–`P12`) | **1 remaining failure (`P12` CSV price conflicts)** (exit 1); `P01`–`P11` moved to `test/phase1_regression_test.dart` |
| `python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` | 15 migrations | **Passed** (001–019 applied, restore matched, exit 0) |
| `python scripts/phase1/verify_db_rls.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` | N/A | **Passed** (PostgreSQL 18 RLS/grant/storage/RPC/trigger/attempt-id/dedup/settings checks, exit 0) |
| `flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json` | Passed | **Passed** (`build\windows\x64\runner\Debug\jay_polymers_app.exe`, exit 0) |
| `flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json` | Passed | **Passed** (`build\app\outputs\flutter-apk\app-debug.apk`, exit 0) |
| `flutter test --no-pub -d windows --dart-define-from-file=config/test.example.json integration_test/phase0_startup_test.dart` | Passed | **1 passing, 0 failing** (exit 0) |

### Remaining Known Failures
- **P12** (`tool/phase0/known_failures_test.dart`): Duplicate normalized keys with conflicting prices in catalog CSV inputs (`../data\kisan_catalog_final.csv`: 1, `../data\procuct_catalog_kisan.csv`: 189, `..\jay-polymers-consolidated-inventory-2026-v2.csv`: 54). Scheduled for **Phase 8**.

---

## 7. Deployment Prerequisites, Order & Rollback

### Deployment Order (Do Not Run During Phase 1)
1. **Database**: Apply `supabase/migrations/016_phase1_safeguards.sql`, `supabase/migrations/017_phase1_review_fixes.sql`, `supabase/migrations/018_phase1_second_review_fixes.sql`, and `supabase/migrations/019_phase1_final_corrections.sql` to target Supabase project. Verify `custom_access_token_hook` is configured in Supabase Auth Hooks.
2. **Edge Functions**: Deploy `generate-chit` and `generate-invoice` Edge Functions.
3. **Client Apps**: Release updated Windows and Android builds containing Phase 1 changes.

### Rollback & Recovery
- `016_phase1_safeguards.sql` is additive and preserves existing tables and historical rows. Rolling back requires restoring prior function/policy definitions via a forward `017` migration if needed; do not delete or truncate `orders`, `profiles`, or Storage objects.
- Edge Functions can be redeployed from the previous commit independently if an unexpected client compatibility issue occurs.

### Compatibility Concerns for Older Installed Builds
- **Standalone invoicing blocked when Tally enabled**: Older builds calling `generate-invoice` without `issuer_mode` or attempting standalone issuance while `tally_config.is_enabled = true` will receive HTTP `409`.
- **Customer discount query**: Older customer builds querying `discount_rate_history` directly will receive zero rows once `016` is applied; clients must update to query `variants_with_current_discount`.
- **Invoice downloads**: Older builds reading `invoices/<file>` directly remain authorized under `invoices_auth_read` only if the normalized object path matches an order owned by that customer (or active staff).

### Outstanding Client-Specific Verification
- End-to-end test against live staging Supabase Auth (token refresh after demotion/deactivation) and deployed Edge Functions.
- End-to-end test against client's live TallyPrime company over localhost/LAN (`postSalesVoucher`, wrong-company rejection, and `Preview Only` payment sync).
- Android physical device / emulator signed-out startup check (not attached in local environment; APK debug build verified).
