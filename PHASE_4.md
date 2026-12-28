# Phase 4 — Offline Orders, Scoped Outbox & Cart Durability

**Status:** Phase 4 Complete Locally After Post-`036` Response-Guard Review (`001`–`036`, **28/28** `test/review` incl. `N01`–`N06`, `R01`–`R04`, and `G01`–`G02`, **4/4** `phase4_response_guards_matrix_test.dart`, **215/215** full Flutter suite, **5/5** PG 18 verification suites, Android debug APK verified via `check_android.py`, Windows debug build, and R8 minification passed). Live Supabase deployment, real mobile reconnect field testing, hosted Ubuntu CI confirmation, and existing-client upgrade verification remain pending external rollout.

---

## 1. Drift Schema v2 Migration & WAL-Safe Backup (`local_database.dart`)
- **WAL-Inclusive Snapshot Backup**: `LocalDatabase.createPreUpgradeBackup(file)` uses SQLite's `VACUUM INTO` via a transient raw Drift executor to capture committed WAL frames, validates `PRAGMA integrity_check` and table row counts, and atomically renames `<file>.v1.bak.tmp` → `<file>.v1.bak`. Corrupt existing backups abort rather than overwriting the only copy.
- **Additive v2 Schema (`PRAGMA user_version = 2`)**:
  - `local_variants`: adds `gst_rate_pct`, `tally_unit`, `is_active`, `policy_version`.
  - `local_orders`: adds `environment`, `owner_user_id`, `sync_state`, `notes`, `payload_hash`, `attempt_count`, `next_retry_at`, `lease_owner`, `lease_expires_at`, `last_error`, `client_created_at`, `expected_payable_paise`.
  - `local_order_line_items`: adds `gst_rate_pct_snapshot`, `unit_snapshot`.
  - New tables: `local_customers`, `local_cache_metadata`, `local_scoped_carts`.
  - Indexes: `idx_local_orders_scope_pending`, `idx_local_order_lines_order`.
- **Legacy Ownerless Draft Quarantine**: Pending v1 drafts with missing owner are quarantined as `NEEDS_REVIEW`; `OfflineRepository.backfillLegacyOwnersFromPrefs()` restores verified owners idempotently.
- **Generator Constraint**: Locked `drift_dev 2.23.1` / `analyzer` (`3.9.0`) fails on Dart `3.14.4` (`visitDotShorthandPropertyAccess`). `local_database.g.dart` remains untouched and v2 uses Drift's official `MigrationStrategy` + `customStatement`/`customSelect` API.

---

## 2. Outbox State Machine, Unified Receipt Contract & Live Streams
- **Forward Migration `033_phase4_receipt_and_sync.sql`**: Aligns `submit_order_atomic` (fresh + replay) and `lookup_order_submission_receipt` on one complete receipt contract (`local_draft_id`, `notes`, `items`, `line_count`, `submitted_by_user_id`, `customer_id`, `request_payload_hash`, tax/round-off/payable paise) and adds optional `p_expected_round_off_paise` / `p_expected_tax_regime`.
- **Single Strict Verifier (`OfflineRepository.receiptMatchesBundle`)**: Fails closed on missing `remoteOrderId`, missing/mismatched `local_draft_id`, missing/mismatched `customer_id`, missing/mismatched `submitted_by_user_id`, mismatched normalized `notes`, empty/malformed lines, non-positive/fractional quantities, inconsistent `line_count`, or disputed `payable_paise`.
- **Live Drift Table Notifications**: `_notifyOrdersChanged()` invokes `_db.notifyUpdates({TableUpdate.onTable(_db.localOrders)})` after every `local_orders` write so `watchPendingSyncCount` and `watchPendingOrders` update live without rebuilding streams.
- **Scheduler (`SyncService`)**: Drains on cold startup when auth + online + unpaused are already ready, on login, foreground resume, reconnect, and manual retry; schedules a wake-up `Timer` for the earliest retryable/expired-lease item and cancels on pause/sign-out/dispose.
- **Rep & Customer Scoped Carts (`cart_provider.dart`)**: Scopes rep carts by `activeCustomerProvider?.id` (`rep_unselected` when unset), removes `cart.clear()` on dealer switch in `my_customers_screen.dart`, mirrors scoped writes into `local_scoped_carts`, resets `_pendingDraftId` on scope change, and replaces unawaited draft ID creation with `await ensurePendingDraftId()` before network submission.
- **Offline Screens & Reorder UI**: Wires `OfflineRepository` caches (with freshness banner and provisional labels) into `my_customers_screen.dart`, `brand_catalog_screen.dart`, `series_catalog_screen.dart`, and `variant_catalog_screen.dart`. Wires `ReorderPlan` into `customer_order_detail_screen.dart` via `showReorderPlanDialog` (`Merge`, `Replace Cart`, `Cancel`) and renders stored paise totals instead of hardcoded 9%+9%.

---

## 3. Issue Traceability Matrix (All 7 Phase 4 Findings)
| ID | Implementation | Automated Test Evidence |
| :--- | :--- | :--- |
| **B09** | `033` unified receipt contract + `OfflineRepository.receiptMatchesBundle` + `SyncService` | `phase4_offline_integrity_test.dart` (valid control + 5 negative cases: no-actor, no-dealer, wrong-request, wrong-notes, inconsistent-count) + `phase4_regression_test.dart` |
| **O02** | `VACUUM INTO` backup + `integrity_check`, v1→v2 quarantine, scoped `watchPendingSyncCount` + live `notifyUpdates` | `phase4_offline_integrity_test.dart` (committed WAL row survives backup + live `[0, 1, 0]` stream) + `phase4_regression_test.dart` |
| **O03** | Rep dealer-scoped `CartNotifier` + `local_scoped_carts` + removed `clear()` on dealer switch | `phase4_offline_integrity_test.dart` (`[0, 2]` on A→B→A) + `phase4_regression_test.dart` + `test/phase2` (50) |
| **O04** | Cold-start drain + retry wake-up `Timer` + live `SyncIndicator` `StreamBuilder` + outbox pause | `phase4_offline_integrity_test.dart` (cold startup drains queue) + `phase4_regression_test.dart` |
| **O05** | `local_customers` / `local_brands` / `local_series` / `local_variants` wired into rep screens with freshness/expiry banners | `phase4_regression_test.dart` (owner isolation + expired cache returns `[]`) |
| **O06** | `ensurePendingDraftId` pre-network durability + `TimeoutException` → `AWAITING_CONFIRMATION` → `lookupReceipt` | `phase4_offline_integrity_test.dart` + `phase4_regression_test.dart` + `phase3_regression_test.dart` (`C.2 & C.5`) |
| **O07** | `ReorderPlan` + `showReorderPlanDialog` (`Merge` / `Replace Cart` / `Cancel`) wired in `customer_order_detail_screen.dart` | `phase4_regression_test.dart` (unit + real dialog widget test) |

---

## 4. Rollback & Recovery
- Pause dispatch with `outboxPausedProvider = true` (and `set_order_acceptance_paused(TRUE)` server-side if needed).
- Export affected users' pending orders via `exportOwnerDraftsJson`.
- Never downgrade an upgraded SQLite v2 DB or reinstall over unexported drafts; `<databaseName>.v1.bak` holds the verified WAL-inclusive pre-upgrade snapshot.

---

## 5. Final Verification Results (Part A Gate Passed)
All database checks used disposable local PostgreSQL 18 clusters (`001`–`034`), and Flutter tests used file-backed temp SQLite and mocked transports; no live Supabase or Tally services were contacted.

- **Before Part A fixes** (`phase4_offline_integrity_test.dart`): **1 passed, 9 failed** (`EXIT_REPRO=1`).
- **After Part A fixes** (`phase4_offline_integrity_test.dart`): **10 passed, 0 failed**.
- `python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`001`–`035`, exit 0).
- `python scripts/phase1/verify_db_rls.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (exit 0).
- `python scripts/phase2/verify_phase2.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (exit 0).
- `python scripts/phase3/verify_phase3.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (exit 0).
- `python scripts/phase5/verify_phase5.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (exit 0).
- `flutter analyze --no-pub --no-fatal-infos` — **Passed** (exit 0; 92 infos, 0 errors, 0 warnings).
- `flutter test --no-pub test/phase0_config_test.dart` — **6 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2` — **50 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase3` — **9 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase4` — **25 passed, 0 failed** (10 `phase4_offline_integrity_test` + 4 `checkout_draft_boundary_test` + 3 `offline_submit_receipt_test` + 8 `phase4_regression_test`, exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase5` — **13 passed, 0 failed** (4 `stock_xml_review_test` + 9 `phase5_regression_test`, exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json` — **156 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart` — **3 passed, 0 failed** (exit 0).
- `flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json` — **Passed** (exit 0, 94.1s).
- `flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json` — **Passed** (exit 0, 41.5s).
- `git diff --check` — **Passed** (exit 0).
