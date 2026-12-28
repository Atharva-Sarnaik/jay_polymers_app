# GitHub & Release Readiness Report

This document summarizes the development checkpoint readiness for **Phases 0–5** (including `G01`–`G03` response-guard fixes, cross-platform PostgreSQL tooling, hardened Android APK verification, R8/ProGuard release configuration, and hardened GitHub Actions workflows). See [the Phase 6–8 checklist](PHASE_6_8_RELEASE_CHECKLIST.md) for the subsequent merge and migration 040.

---

## 1. Root Causes Resolved Since Commit `bf33ce07ba7865828bce6f0633a5822480b439e5`

| Area | Issue | Resolution |
| :--- | :--- | :--- |
| **G01 / G02** | Missing or `null` `found` field in receipt lookup treated as authoritative absence (`found: false`), permitting blind resend. | `OrderReceiptLookupResult.fromRpc` (`jay_polymers_app/lib/core/supabase/order_submission_service.dart`) requires an explicit boolean `found` field, exposes `foundInvalid` and `isAuthoritativelyAbsent`, and returns `foundInvalid: true` for non-map responses. Both `CheckoutCoordinator.execute` and `SyncService` stay in `AWAITING_CONFIRMATION` with zero submit attempts on malformed/missing/uncertain lookups. |
| **G03** | Direct `TallyClient` reads accepted single-company XML responses without company identity evidence. | Enforced `requireCompanyEvidence: true` and optional `expectedCompanyGuid` across `fetchStockSummaryBatch`, `fetchLedgers`, `fetchStockItems`, `fetchPendingBills`, `findVoucherByReference`, `fetchVoucherByMasterId`, and `ensureSystemLedgers`. Forwarded `config.companyGuid` through `DirectTallyGateway`. Discovery (`testConnection`) and write acknowledgments (`parseImportResponse`) remain appropriately separated. |
| **CI PostgreSQL Failure** | `scripts/phase5/verify_phase5.py` hardcoded Windows `.exe` names (`initdb.exe`, `pg_ctl.exe`, `psql.exe`), failing on Ubuntu (`FileNotFoundError`). | Added shared cross-platform `scripts/phase0/pg_tools.py` (`resolve_pg_tool`, `verify_pg_tools`, `pg_ctl_start_options`) + `scripts/phase0/test_pg_tools.py`. Updated `scripts/phase5/verify_phase5.py` and `scripts/phase3/verify_phase3.py` to resolve platform binaries cleanly and disable Unix sockets on POSIX. |
| **CI Android Check Failure** | `scripts/phase0/check_android.py` had rigid parsing, unvalidated `sort -V \| tail -1` build-tools selection, and a single combined error message. | Hardened `check_android.py` with `select_build_tools` (requires `aapt`/`aapt2` + `lib/apksigner.jar`), `aapt2` fallback, attribute-order/quote/CRLF/colon-digest tolerant strict parsing, multiple-signer verification, and stage-specific sanitized error reporting. Expanded `scripts/phase0/test_android.py`. |
| **Shorebird R8 Failure** | Missing `jay_polymers_app/android/app/proguard-rules.pro` caused `:app:minifyReleaseWithR8` to fail; AGP `9.3.1` then hit missing optional Play Core deferred-components classes and JDK 17 lint-vital bug. | Added narrowly scoped `jay_polymers_app/android/app/proguard-rules.pro` (Flutter entry points + exact 11 optional Play Core `-dontwarn` rules; no blanket wildcards). Removed silent debug signing fallback for `APP_ENV=production` and incomplete `key.properties` in `jay_polymers_app/android/app/build.gradle.kts`. Updated CI/release workflows to Temurin JDK `21` (app bytecode remains Java 17) and removed `--no-pub` from the CI release step so `GeneratedPluginRegistrant.java` regenerates cleanly after debug builds. |
| **Release Workflow Risks** | `android-release.yml` auto-triggered on pushes to `main`, swallowed `shorebird releases list` errors with `\|\| true`, mismatched Flutter `3.38.5` vs pinned `3.50.4`, lacked `--enforce-lockfile`, production dart-defines, APK signature verification, concurrency lock, and `if: always()` secret cleanup. | Converted `.github/workflows/android-release.yml` to manual `workflow_dispatch` restricted to `main` + `environment: production`, minimal `permissions`, `concurrency`, `--enforce-lockfile`, explicit `PROD_SUPABASE_*` HTTPS checks, fail-closed `scripts/phase0/shorebird_plan.py` (rejects CLI errors, malformed JSON, wrong `app_id`, duplicate releases, and SDK/engine mismatches), release APK verification via `check_android.py` (non-debug, exact prod ID, required `ANDROID_CERT_SHA256`), and `if: always()` cleanup of keystore/key.properties/temp files. |

---

## 2. Local Verification Results

- `flutter pub get --enforce-lockfile` + `git diff --exit-code -- pubspec.lock`: **Passed** (`pubspec.lock` unchanged).
- `flutter analyze --no-pub --no-fatal-infos`: **Passed** (0 errors, 0 warnings, 103 infos).
- `flutter test --no-pub test/phase0_config_test.dart`: **6 passed, 0 failed**.
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/review`: **28 passed, 0 failed** (`N01`–`N08`, `R01`–`R07`, `G01`–`G03`).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart`: **3 passed, 0 failed**.
- `flutter test --no-pub --dart-define-from-file=config/test.example.json`: **215 passed, 0 failed** (includes new `phase4_response_guards_matrix_test.dart` and `phase5_direct_identity_matrix_test.dart`).
- `dart ../scripts/phase0/check_targets.dart`: **Passed**.
- Python tooling tests: `test_android.py` (**7/7**), `test_pg_tools.py` (**6/6**), `test_shorebird_plan.py` (**8/8**), `test_image_target.py` (**3/3**).
- PostgreSQL 18 disposable verification (`001`–`036`): `rehearse.py`, `verify_db_rls.py`, `verify_phase2.py`, `verify_phase3.py`, `verify_phase5.py` — **all 5 passed**.
- Workflow YAML validation (`yaml.safe_load`): **Both valid** (`actionlint` not installed locally).
- `flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json` + `check_android.py`: **Passed** (`com.jaypolymers.jay_polymers_app.local`, version 3).
- `flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json`: **Passed**.
- Isolated non-production R8 check (`flutter build apk --release --dart-define-from-file=config/test.example.json`): **`:app:minifyReleaseWithR8` succeeded** (`build/app/outputs/mapping/release/mapping.txt`, 8.37 MB); downstream `:image_picker_android:lintVitalAnalyzeRelease` stopped locally due to Temurin JDK `17.0.21.1` hitting AGP `9.3.1` `List.removeLast()` bug (workflows updated to JDK `21`).
- Hygiene checks: `git diff --check` exit `0`, zero tracked/untracked sensitive files, `jay_polymers_app/android/app/proguard-rules.pro` confirmed not ignored.

---

## 3. Required Repository Secrets & Environment Setup (Before Production Release)

Configure these inside the GitHub **`production`** environment (with required reviewers enabled):

- `ANDROID_KEYSTORE_BASE64` — Base64-encoded production upload keystore.
- `ANDROID_STORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS` — signing credentials matching the production certificate.
- `ANDROID_CERT_SHA256` *(required)* — exact SHA-256 digest of the production APK signer. Verify the dry-run APK before publication and enforce the same check inside the publishing Gradle build.
- `SHOREBIRD_TOKEN` — CI token scoped to app ID `e96d4b55-26c6-49d9-9de3-f0cf928c23a4`.
- `PROD_SUPABASE_URL` — production HTTPS Supabase origin (non-local, non-example).
- `PROD_SUPABASE_ANON_KEY` — production publishable anon key (never `service_role`).
- `PROD_RELEASE_MANIFEST_URL` *(optional)* — production release manifest URL.

---

## 4. Remaining External Verification (Not Verified Locally)

1. **Hosted Ubuntu GitHub Actions CI run** on `develop` (validates Linux PostgreSQL execution, Ubuntu `check_android.py`, JDK `21` `lintVitalAnalyzeRelease`, and full isolated R8 release APK packaging).
2. **Legacy Shorebird release engine check**: Verify via `shorebird releases list` what Flutter version built the currently deployed `1.0.3+3` release. Pass that exact `flutter_version` input only when patching that release, or bump `pubspec.yaml` to create a fresh release on pinned `3.50.4`.
3. **Production Supabase rollout**: Deploy migrations `030`–`040` and Edge Functions against staging first, then production with backup and rollback plan.
4. **Isolated TallyPrime test-company acceptance**: Confirm `GUID`/`MASTERID` stability, `REFERENCE` round-trip, bill-wise allocations, unit conversions, `SVCURRENTCOMPANY` presence on real TallyPrime exports, and Round Off sign conventions.
5. **Physical Android device testing**: Signed-out startup, offline cart/order restart recovery, reconnect sync, and in-place upgrade over an existing client build.
6. **Windows signed-out startup integration test**: Run `integration_test/phase0_startup_test.dart` in hosted Windows CI or a local interactive desktop run.
7. **KGP / Built-in Kotlin migration**: Future Flutter upgrade tracking for `file_picker`, `flutter_image_compress_common`, `image_picker_android`, `shared_preferences_android`, and `url_launcher_android` (do not mix into this checkpoint).

---

## 5. Readiness Assessment

| Gate | Status | Notes |
| :--- | :--- | :--- |
| Push to `develop` for team review & CI | **YES** | All local code, PG `001`–`036`, Python, and 215/215 Flutter tests pass; zero secrets; `pubspec.lock` intact. |
| Merge to `main` | **CONDITIONAL** | Wait until hosted Ubuntu CI (`develop`) is green (including JDK `21` isolated release APK + `check_android.py`). |
| Production Shorebird release / patch | **NO** | Requires configured `production` environment secrets, verified existing release Flutter engine, green CI, and staging/device smoke test. |
| Live Tally worker activation | **NO** | Requires isolated TallyPrime test-company acceptance and accountant sign-off. |
| Phase 6–8 rollout | **HOLD** | Require staging, hosted CI, device tests and accountant approval. Missing or conflicting SDK metadata blocks patching. |
