# Jay Polymers Business Management App — Team Handoff Guide

This document prepares the repository for collaborative GitHub development after local verification of **Phases 0 through 5** (including `N01`–`N08`, `R01`–`R07`, `G01`–`G03`, cross-platform PostgreSQL tooling, hardened Android metadata verification, R8/ProGuard rules, and CI/Shorebird workflow hardening). [Phase 6](PHASE_6.md), [Phase 7](PHASE_7.md), and [Phase 8](PHASE_8.md) have local implementation and test results; the local Tally results and remaining release gates are in the release checklist. See `GITHUB_RELEASE_READINESS.md` for CI/release gates.

**Phase 6–8 staging owner**: Start with the [release checklist](PHASE_6_8_RELEASE_CHECKLIST.md). Apply migrations `037`–`040` and deploy the matching invoice and chit Edge Functions in staging before running the isolated Tally checks. Complete sign-off before publishing an Android OTA release.

---

## 1. Architecture Overview
- **Client App (`jay_polymers_app/`)**: Flutter + Dart application supporting Windows and Android with Riverpod state management, Drift/SQLite local offline database (schema v2), and SharedPreferences legacy cart compatibility.
- **Backend (`supabase/`)**: PostgreSQL schema with strict RLS, SECURITY DEFINER RPCs, atomic order/pricing/credit checks, Tally worker job queue, and Edge Functions (`generate-invoice`, etc.).
- **TallyPrime Integration**: Typed `TallyGateway` boundary wrapping strict XML validation, `TallyMasterMatcher`, signed decimal `StockObservation`, and a loopback-guarded read-only company-side Windows worker (`jay_polymers_app/tool/tally_worker/worker_main.dart`).

## 2. Repository Structure
```text
.
├── .github/workflows/ci.yml           # CI pipeline (analyze, tests, PG 0-5 checks, debug builds)
├── supabase/
│   ├── migrations/                    # Forward-only SQL migrations (001..039)
│   └── functions/
│       ├── generate-invoice/          # Shared invoice publication Edge Function
│       └── tally-worker-relay/        # Authenticated outbound worker relay Edge Function
├── scripts/
│   ├── phase0/                        # Rehearsal, target checks, Android metadata checks
│   ├── phase1/                        # PostgreSQL RLS/grant/storage verifier
│   ├── phase2/                        # Phase 2 PostgreSQL verifier
│   ├── phase3/                        # Phase 3 pricing/credit/race verifier
│   └── phase5/                        # Phase 5 worker/claim/unlink/stock verifier
└── jay_polymers_app/
    ├── config/test.example.json       # Safe synthetic test dart-define configuration
    ├── lib/
    │   ├── core/auth/                 # Authoritative role & session state
    │   ├── core/config/               # Environment isolation, app settings, credit helper
    │   ├── core/db/                   # Drift v2 schema, WAL-safe backup, outbox & SyncService
    │   ├── core/pricing/              # MoneyEngine (BigInt paise) & ReorderPlan
    │   ├── core/supabase/             # OrderSubmissionService & strict receipt parsing
    │   ├── core/tally/                # TallyClient, TallyGateway, Matcher, StockObservation, PDF
    │   ├── features/                  # Admin, Accountant, Rep, Customer & Auth screens
    │   └── shared/                    # Models, widgets (SyncIndicator, etc.), theme
    ├── tool/tally_worker/             # Read-only company-side Windows worker
    └── test/                          # Phase 0-5 unit, widget, SQLite, and regression suites
```

## 3. SDK Requirements
- **Flutter**: `3.50.4` stable (pinned in `jay_polymers_app/.flutter-version`).
- **Dart**: `3.14.4` (locked `pubspec.lock`; do not run broad upgrades without coordinated testing).
- **Codegen Note**: Locked `drift_dev 2.23.1` / `analyzer` (`3.9.0`) is incompatible with Dart `3.14.4` (`visitDotShorthandPropertyAccess`). Preserve `local_database.g.dart` untouched and use Drift's official `MigrationStrategy` + `customStatement`/`customSelect` API.

## 4. Local Setup & Safe Example Configuration
1. Install pinned Flutter `3.50.4` and PostgreSQL 18 (local binaries for isolated verification).
2. From `jay_polymers_app/`, run `flutter pub get --enforce-lockfile`.
3. Use `jay_polymers_app/config/test.example.json` via `--dart-define-from-file=config/test.example.json`. Never commit `.env` files, production Supabase URLs, keys, or signing material.

## 5. Database Migration Ordering
Migrations `001` through `039` are **forward-only**. Never modify previously applied migrations:
- `001`–`015`: Baseline schema, RLS, credit, Tally, settings, catalog, hardening.
- `016`–`020`: Phase 1 safeguards (explicit issuer, reservation attempts, line validation).
- `021`–`029`: Phase 2 dealer memberships, staff invitations, settings CAS, stock sync fixes.
- `030`–`032`: Phase 3 fixed-precision pricing engine, tax regime resolution, credit locking, `lookup_order_submission_receipt`.
- `033_phase4_receipt_and_sync.sql`: Unified receipt contract (`local_draft_id`, `notes`, `line_count`, tax/round-off paise) + optional `expected_round_off_paise` / `expected_tax_regime`.
- `034_phase5_tally_worker_and_masters.sql`: Worker registry/job queue, cutover flags, versioned mappings, audited unlink RPCs, stock observations, setup runs.
- `035_phase4_5_hardening.sql`: Worker `claim_generation` fencing, lease renewal/complete/fail RPCs, column-level hiding of `tally_workers.token_sha256`, `record_tally_master_setup_result`.
- `036_phase4_5_completion.sql`: `tally_worker_jobs.company_guid` scoping, `can_read_masters` enforcement in `claim_tally_worker_job`, backend-only `heartbeat_tally_worker`, staff-only read-only `enqueue_tally_worker_job`, and `record_tally_stock_observations` (`raw_source_balance`, `reason`).

## 6. Offline Submission State Transitions
`QUEUED` → `SENDING` (atomic lease claim) → `CONFIRMED` | `RETRYABLE` (bounded exponential backoff `30s..15m`) | `AWAITING_CONFIRMATION` (timeout/uncertain → `lookup_order_submission_receipt` first) | `NEEDS_REVIEW` (permanent error or incomplete/mismatched receipt).
- Every lease-bound state transition verifies `local_id`, `environment`, `pending_sync = 1`, `sync_state = 'SENDING'`, `lease_owner`, and monotonic `claim_generation`.
- **Unified Durable Checkout (`lib/core/db/checkout_coordinator.dart`)**: Both `CustomerCartScreen` and `CartScreen` capture an immutable `CheckoutOperation` synchronously before any `await`, persist the full order + lines in Drift via `OfflineRepository.persistOrderIdempotent` BEFORE any network mutation, claim an atomic lease via `claimOrderForSyncContext` capturing exact pre-claim state + `claim_generation`, perform **lookup-first recovery** on `AWAITING_CONFIRMATION` and expired `SENDING` orders (`R03`, `R04`) using the same rules as `SyncService`, validate the typed `OrderSubmissionResult` receipt strictly (`N02`–`N04`), and transition safely on failure/timeout.

## 7. Cart Persistence & Recovery Contract
- Scoped by `environment`, `user_id`, and `dealer_id` (`rep_unselected` for unselected rep scope; `unselected` for unselected customer scope).
- Drift `local_scoped_carts` is the **authoritative** scoped cart storage (`is_deleted`, `pending_draft_id`, `pending_draft_fp`, `last_op_id`, `reconciled_at`, `migrated_from_prefs`) paired with `local_cart_reconciliations` idempotency tombstones; SharedPreferences remains a compatibility mirror for legacy migration and upgrade recovery.
- Committed SQLite rows ALWAYS take precedence over stale, missing, or corrupt SharedPreferences mirrors (`R01`, `N05`); completed/cleared carts write deletion tombstones so stale SharedPreferences mirrors cannot resurrect them (`N06`); SQLite read errors never silently fall back to overwriting from a mirror.
- Pending checkout draft identities (`pending_draft_id` + `pending_draft_fp`) stay permanently bound to their immutable basket fingerprint (`R02`): editing an active basket detaches the obsolete ID without touching the original `local_orders` row, and delayed `ensurePendingDraftId` writes never overwrite a newer edited basket.
- Pre-upgrade backup (`LocalDatabase.createPreUpgradeBackup`) uses SQLite `VACUUM INTO`, verifies `PRAGMA integrity_check` and row counts, and atomically publishes `<db>.v1.bak`.

## 8. Tally Gateway & Worker Contract
- All production screens and services route through `TallyGateway.forConfig(cfg)` (`lib/core/tally/tally_gateway.dart`). Direct `TallyClient.*` calls outside `DirectTallyGateway` are forbidden.
- **4-Way Gateway Routing Matrix**:
  - `(workerModeEnabled=false, directClientTallyDisabled=false)` → `DirectTallyGateway` (authorized legacy path).
  - `(workerModeEnabled=true, directClientTallyDisabled=true)` → `WorkerTallyGateway` (read-only worker jobs; writes blocked; zero direct HTTP).
  - `(workerModeEnabled=true, directClientTallyDisabled=false)` → `WorkerTallyGateway` (read-only worker jobs; NEVER silently falls back to direct HTTP on failure).
  - `(workerModeEnabled=false, directClientTallyDisabled=true)` → `BlockedTallyGateway` (zero direct HTTP).
- `tool/tally_worker/worker_main.dart` is a real async executable starting `TallyWorkerRunner.runLoop()` via `HttpTallyWorkerBackend` against `JP_WORKER_RELAY_URL` (`supabase/functions/tally-worker-relay/index.ts`). Supports `--dry-run`, `--once`, `SIGINT`/`SIGTERM` graceful shutdown, read-only job allowlist (`TEST_CONNECTION`, `FETCH_LEDGERS`, `FETCH_STOCK_ITEMS`, `FETCH_STOCK_SUMMARY`, `FIND_VOUCHER`, `PREVIEW_PAYMENTS`), loopback-only Tally HTTP with redirects disabled, token redaction, strict single-company identity & GUID verification (`R05`, `R06`), exact full-reference voucher verification (`R07`, re-verified inside `WorkerTallyGateway` and `TallyClient`), and `claim_generation` fencing.

## 9. Master Mapping, Setup Separation & Stock Synchronization Contracts
- `TallyMasterMatcher`: matches by stable `tallyGuid` first, else unique exact agreed fields (blocks duplicate names, conflicting GSTINs, unit/HSN mismatches, cross-brand duplicates).
- **Explicit Master Setup (`T10`)**: `GenerateInvoiceScreen` and `TallyClient.postSalesVoucher` no longer silently create missing customer ledgers, stock items, or system ledgers during invoice issuance. Missing masters block issuance cleanly with actionable guidance to complete Tally Master Sync first.
- `TallySyncScreen._pushMissingCustomers` / `_pushMissingVariants` verify created masters via readback (capturing real `GUID`) and record per-record outcomes via `record_tally_master_setup_result`.
- `TallyClient.parseStockClosingBalance`: centralized strict validator rejecting unitless balances (`N07`), multiple decimals (`12.3.4`), bad comma grouping (`1,2,3`), compound quantities (`3 Box 2 Nos`), and `BASEUNITS` mismatches (`3 Box` vs `Nos`).
- `TallyClient.fetchStockSummaryBatch`: rejects the entire batch on envelope/company errors while quarantining individual invalid/unitless items so valid records still proceed (`N08`).
- `StockObservation`: reuses `TallyClient.parseStockClosingBalance`, preserves 4-decimal precision (`NUMERIC(16,4)`), stores `raw_source_balance` and `reason` via `record_tally_stock_observations`, and updates `variants.stock_qty` only for verified `VALID`/`ZERO` GUID-or-explicitly-mapped items (no bare `v.name` fallback).

## 10. Key RPC Signatures
- `submit_order_atomic(p_customer_id, p_items, p_local_draft_id, p_notes, p_client_created_at, p_expected_payable_paise, p_expected_taxable_paise, p_expected_total_tax_paise, p_expected_round_off_paise, p_expected_tax_regime)`
- `lookup_order_submission_receipt(p_customer_id, p_local_draft_id)`
- `register_tally_worker`, `revoke_tally_worker`, `heartbeat_tally_worker` (backend-only), `enqueue_tally_worker_job` (staff read-only), `claim_tally_worker_job(p_worker_token_sha256, p_lease_seconds, p_expected_company_guid)` (backend-only, enforces `can_read_masters` & `company_guid`), `renew_tally_worker_lease`, `complete_tally_worker_job`, `fail_tally_worker_job`
- `unlink_customer_tally_ledger`, `unlink_variant_tally_stock_item`, `record_tally_master_setup_result`, `record_tally_stock_observations`

## 11. Feature Switches & Safe Defaults
| Switch | Default | Purpose |
| :--- | :--- | :--- |
| `tally_config.worker_mode_enabled` | `FALSE` | Enables worker-routed execution after test-company approval |
| `tally_config.direct_client_tally_disabled` | `FALSE` | Blocks all direct client-to-Tally HTTP access |
| `outboxPausedProvider` | `false` | Pauses offline order dispatching without deleting drafts |
| `app_settings.acceptance_paused` | `FALSE` | Pauses new server order acceptance (replays still resolve) |

## 12. Mandatory Regression Commands
From repository root (set `--pg-bin` to your local PostgreSQL 18 `bin` directory):
```powershell
python scripts/phase0/rehearse.py --pg-bin <pg-bin>
python scripts/phase1/verify_db_rls.py --pg-bin <pg-bin>
python scripts/phase2/verify_phase2.py --pg-bin <pg-bin>
python scripts/phase3/verify_phase3.py --pg-bin <pg-bin>
python scripts/phase5/verify_phase5.py --pg-bin <pg-bin>
```
From `jay_polymers_app/`:
```powershell
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub test/phase0_config_test.dart
flutter test --no-pub --dart-define-from-file=config/test.example.json test/review
flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2
flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase3
flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase4
flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase5
flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase6 test/phase7
flutter test --no-pub --dart-define-from-file=config/test.example.json
flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart
flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json
flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json
```

## 13. Status Distinctions & Known Limitations
- **Implemented & Locally Verified**: Phases 0–5 (migrations `001`–`036`, `N01`–`N08`, `R01`–`R07`, `G01`–`G03`, cross-platform PG tooling, hardened Android verification, R8 `:app:minifyReleaseWithR8`), plus local implementations for [Phase 6](PHASE_6.md), [Phase 7](PHASE_7.md), and [Phase 8](PHASE_8.md) (migrations `037`–`040`).
- **Awaiting External Acceptance**: Hosted Ubuntu GitHub Actions CI run confirmation (Linux PG + `check_android.py` + JDK 21 `lintVitalAnalyzeRelease` + isolated R8 APK), staging/production Supabase deployment of `030`–`039`, Edge Function rollout, live TallyPrime test-company validation (GUID stability, `REFERENCE` round-trip, bill allocations, receipts, unit conversions, Round Off sign checks), physical Android offline/reconnect field testing, production keystore/Shorebird release verification, and production offline browsing policy duration.
- **Phase Status**: Phases 6 and 7 are pending staging/release verification. Phase 8 has passed local catalog validation. Phases 9–10 remain planned.
- **Android toolchain** — Run Gradle and lint with JDK 21. Target JVM 17 for application and file_picker bytecode. Use the isolated test configuration for local builds.

## 14. Branch, PR & Migration Coordination
- **Branch Safety & CI**: `.github/workflows/ci.yml` runs on both `main` and `develop` (pushes and PRs). `.github/workflows/android-release.yml` is manual `workflow_dispatch` restricted to `main` and `environment: production`. Push development work to `develop` and feature branches. Operations uses `041`. Next migration number is `042`.
- Shared-ownership critical files: `cart_provider.dart`, `checkout_coordinator.dart`, `offline_repository.dart`, `sync_service.dart`, `order_submission_service.dart`, `tally_client.dart`, `tally_gateway.dart`, `local_database.dart`.
- **Recovery**: Pause outbox (`outboxPausedProvider = true`) or revoke workers (`revoke_tally_worker`), preserve `<db>.v1.bak`, export owner drafts via `exportOwnerDraftsJson`, and never downgrade SQLite v2 DBs or delete Tally masters during rollback.
