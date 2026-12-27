# Phase 0 implementation and evidence

[Plan](PRODUCTION_PLAN.md#phase-0) · [Tracker](REMEDIATION_TRACKER.md#phase-0) · [Run the app](README.md#running-the-app) · [Original audit](AUDIT.md)

**In progress. Release on hold.** Only Phase 0 is in scope. The original baseline was `008313d`, app `1.0.0+1`. The current checks include the merge at `4bb0e60`, app `1.0.3+3`. Only the paired Android upgrade tests override version codes. The clean build used the project version. No client account, production database, cloud project, printer or Tally company was used. No live setting or scheduled job has been changed.

## Gate status

| Item | Evidence in this checkout | Remaining evidence |
| --- | --- | --- |
| C01 | Five destructive Dart launchers and the direct Node uploader refuse execution. The replacement report returned only the empty order in the baseline fixture. A second transaction verified all six discrepancy reasons against exact order IDs. All original rows and attachment bytes survived. | Data owner reviews the report on a complete authorized copy and records the disposition of historical exceptions. |
| R08 | Invalid config stops startup before sign-in, local work and sync. Scripts reject remote targets. The app labels its environment and shows the configured Tally company on billing, overview and sync screens. | Confirm the protected host, separate staging project, network isolation and actual client settings. Exercise one staging import using synthetic data and verify the destination. |
| R09 | Windows debug compiled with Flutter 3.50.4 stable and Dart 3.14.4. Offline locked resolution passed. Flutter Doctor reported no issues with Android SDK 36 and JDK 17. A source-only copy built the 1.0.3+3 local debug APK and passed Android signature verification. Native login tests passed on Windows and Android. | Check the actual client signing identity and upgrade path when release artifacts exist. The lockfile is tracked. Hosted CI and release automation have not been verified here. |
| Recovery | Temporary PostgreSQL and closed Drift restores passed. File bytes matched for two synthetic attachments. | Restore actual private PDFs, Tally company and a representative device into isolated copies. Agree on recovery time and acceptable data loss. |

**If live now**, designate one authorized billing operator. Pause payment writes including manual Sync Payments and any scheduled imports or destructive catalog jobs. Verify company, party, reference, amount and voucher in Tally before retrying an uncertain send. If verification is impossible, hold that action. Continue drafts and verified reprints. Keep existing devices and pending work intact. These are operating precautions. The production payment and invoice algorithms remain unchanged and unsafe cases below are still open.

## Reproducible checks

From the repository root in PowerShell, use the pinned Flutter installation on PATH. Use installed PostgreSQL binaries for the disposable database exercise. The SQL runner accepts a binary directory only and creates a new password-protected cluster on a temporary loopback port. It discards inherited PostgreSQL connection variables and checks the data directory before applying fixtures. Never feed it a client backup.

```powershell
python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"
python scripts/phase0/test_android.py
python scripts/phase0/test_image_target.py
Set-Location jay_polymers_app
flutter pub get --offline --enforce-lockfile
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub
dart ../scripts/phase0/check_targets.dart
flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart
flutter test --no-pub -d windows --dart-define-from-file=config/test.example.json integration_test/phase0_startup_test.dart
```

Omit `--offline` for a fresh package cache. Substitute the local PostgreSQL binary directory. The app's [setup](README.md#running-the-app) covers Windows and Android launches.

| Check | Observed result |
| --- | --- |
| Existing suite and new controls | 41 passed on the merged code including the original 19, startup with missing config, blocked XML, environment separation and a Drift restore. The existing PDF font warnings for U+2014 remain. |
| [Isolated Tally controls](jay_polymers_app/tool/phase0/isolated_test.dart) | 3 passed. A mock received one Create, then returned the voucher number and GUID by master ID. The company and reference matched. Loaded billing rendered at 1280×800 and 390×844. These are Flutter widget tests. |
| Static analysis | Exit 0 with no errors or warnings. 74 informational diagnostics on the merged code. |
| [Database rehearsal](scripts/phase0/rehearse.py) | PostgreSQL 18, all migrations 001–015 with minimal Auth and Storage stand-ins. Migration 014 rejected a duplicate draft. A temporary copy simulated legacy conflicts without changing the index. Compared full rows for three orders, two lines, one variant, one dealer and two object references before review, after review and after dump/restore. Paid amount, IDs, invoice, voucher and file references matched. Both attachment payloads matched byte for byte. The invoice PDF rendered by the app was readable after recovery and contained SAFE-1, Sandbox dealer and 118.00. The chit was a placeholder. Real Supabase permissions and real Tally books remain untested. |
| [Offline rehearsal](jay_polymers_app/test/phase0_restore_test.dart) | Restored a closed schema-v1 Drift database under a new path. One pending header, zero remote IDs and two identical lines including quantities, IDs and price snapshots survived. No sync ran. |
| Windows | The merged 1.0.3 Windows app compiled from a fresh source-only copy using the pinned SDK and existing dependency caches. The [native startup test](jay_polymers_app/integration_test/phase0_startup_test.dart) reached the login screen, checked the local label and confirmed no authenticated session. No credentials were entered. |
| Android | Android 16 (API 36) x86_64 AVD booted with WHPX acceleration. The initial build exposed an incompatible Gradle 8.14 wrapper. The project now pins Gradle 9.5.0 with a distribution checksum, Android Gradle Plugin 9.3.1 and Kotlin 2.4.20. Three synthetic APK metadata tests passed. The locked file picker expects built-in Kotlin under AGP 9. A scoped Gradle rule compiles it while Flutter compatibility mode is active. Flutter warns that the app and five plugins will need a future Kotlin migration. |
| Production compatibility | An offline check against the public client settings in `008313d` accepted only explicit production mode and confirmed the old database, cart and seeded Tally host remain available. This checks routing, not the deployed project or validity of credentials. |
| Maintenance | All 13 legacy entry points tested refused execution with synthetic staging settings. The five destructive tools and direct uploader are retired. Other scripts require an explicit local target. Catalog writers reject credentials in command arguments and use synthetic local operator variables only. |

To repeat the PDF recovery check, run the isolated Flutter suite above first. It writes a synthetic invoice under `jay_polymers_app/build/phase0/`. From the repository root, with Python's `pypdf` available, run the following.

```powershell
python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin" --verify-invoice
```

### Android upgrade rehearsal with synthetic data

**Passed on Android 16, API 36, x86_64.** Android's build tools verified both debug signatures. The installed package was `com.jaypolymers.jay_polymers_app.local` with version name 1.0.3, minimum API 24 and target 36. Updating test version code 1 to 2 preserved every field in one pending header, two lines and a saved cart. A separate Android integration run reached the signed-out login screen, showed the local label and confirmed an empty session. No operator credentials, payment writes or real vouchers were involved.

An APK is the file Android installs. The test app has a separate package name ending in `.local` and dummy settings. Keep both test files off client devices. These builds use the same checkout and database schema. The first starts a [test fixture](jay_polymers_app/tool/phase0/seed_upgrade.dart) and the second starts the ordinary app. This tests local persistence across an Android update. It cannot establish compatibility with a previously distributed release.

Use JDK 17 and Android platform tools on PATH. Start an empty Android 16 emulator named `JP_Phase0_API36` and use its serial from `adb devices`. The [rehearsal](scripts/phase0/rehearse_android.py) refuses physical devices, another AVD name or a pre-existing local install. Run from the repository root in PowerShell.

```powershell
$serial = 'emulator-5584'
$env:ANDROID_BUILD_TOOLS = Join-Path $env:ANDROID_HOME 'build-tools\36.0.0'
$out = New-Item -ItemType Directory -Force .phase0-local/verified-android
Set-Location jay_polymers_app
flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json --build-number=1 --target=tool/phase0/seed_upgrade.dart
if ($LASTEXITCODE) { throw 'Fixture build failed' }
Copy-Item build/app/outputs/flutter-apk/app-debug.apk "$out/fixture-v1.apk" -ErrorAction Stop
flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json --build-number=2
if ($LASTEXITCODE) { throw 'Application build failed' }
Copy-Item build/app/outputs/flutter-apk/app-debug.apk "$out/verified-v2.apk" -ErrorAction Stop
python ../scripts/phase0/rehearse_android.py --serial $serial --build-tools "$env:ANDROID_BUILD_TOOLS" --fixture "$out/fixture-v1.apk" --candidate "$out/verified-v2.apk"
if ($LASTEXITCODE) { throw 'Upgrade check failed' }
flutter test --no-pub -d $serial --dart-define-from-file=config/test.example.json integration_test/phase0_startup_test.dart
```

The rehearsal checks both APK signatures, package names and increasing version codes. It reads the synthetic order and cart on the emulator, runs an in-place update, then compares the complete stored order, lines and cart. Run the native startup test last because Flutter may replace the local test package. Use a fresh disposable AVD for a repeat run.

### Catalog maintenance

The merged [image uploader](upload_all_2026_images_to_supabase.py) only accepts the explicit local target and a dedicated `JP_LOCAL_SERVICE_ROLE_KEY`. Its three tests cover target and credential checks, redirects and offline operation. No images were sent.

### Android evidence required for release

**Release hold** — The merged [Shorebird workflow](.github/workflows/android-release.yml) can publish on pushes to main. It pins Flutter 3.38.5 and omits the required environment settings. Keep it out of use until the release owner verifies the SDK, production configuration, signing identity and update channel. No hosted release, patch or configuration change was initiated here.

The [APK checker](scripts/phase0/check_android.py) reads files locally using the Android SDK build tools and JDK 17. From the repository root, set `ANDROID_BUILD_TOOLS` to the installed build-tools version directory. Set `CLIENT_APK` and `CANDIDATE_APK` to private, authorized APK copies outside Git. Run the first check on the synthetic local debug artifact. Run the second separately when both release artifacts are available.

```powershell
python scripts/phase0/check_android.py --build-tools "$env:ANDROID_BUILD_TOOLS" --candidate jay_polymers_app/build/app/outputs/flutter-apk/app-debug.apk
python scripts/phase0/check_android.py --build-tools "$env:ANDROID_BUILD_TOOLS" --installed "$env:CLIENT_APK" --candidate "$env:CANDIDATE_APK"
```

The first check expects the isolated `.local` ID. The second holds mismatched identities, debug certificates, debuggable builds and non-increasing version codes for review. Neither command installs anything. After a successful comparison, verify an upgrade on a spare device with synthetic pending work. Compare all original draft and line IDs and saved quantities. Do not uninstall, clear app data or substitute a new signing key to force an upgrade.

## Known failures

The [12 regression cases](jay_polymers_app/tool/phase0/known_failures_test.dart) assert the desired safe behavior. They are separate from the passing controls. Run from the Flutter directory. The [original probes](AUDIT_CHECKS.md) are historical evidence. Use this executable suite for new comparisons.

```powershell
flutter test --no-pub --dart-define-from-file=config/test.example.json --reporter expanded tool/phase0/known_failures_test.dart
```

All 12 ran and failed their safety assertions again after the merge. Exit 1 is expected on this baseline. Check the named assertion for each case. Compilation, setup, transport and fixture errors do not count. As fixes land, move passing cases into required CI and update this record. Preserve the original baseline.

| Case | Observed unsafe result | Follow-up phase |
| --- | --- | --- |
| P01 | Error XML generated one simulated paid update | 1, 7 |
| P02 | Missing amount produced a bill and a different company reported connected | 1, 5, 7 |
| P03 | XML was out by 18 paise and an unverified number was accepted | 3, 6 |
| P04 | Submit enabled before settings loaded | 2, 3 |
| P05 | A second rep restored another rep's item | 4 |
| P06 | Replay acknowledged a header after a failed line write under the current rep | 1, 4 |
| P07 | Standalone action enabled while Tally settings were pending | 1, 6 |
| P08 | A posted, empty invoice still offered posting | 1, 6 |
| P09 | A reference for another party was accepted | 1, 6 |
| P10 | Conflicting bill references generated a partial payment update | 1, 7 |
| P11 | Two concurrent jobs sent two Create requests | 1, 6 |
| P12 | Conflicting normalized prices in the three supplied CSVs, 1, 189 and 54 keys respectively in the final Kisan, earlier Kisan and consolidated files | 8 |

## Environment and recovery inventory

Record actual values in the client's restricted change record with owner, timestamp, build, evidence reference and result. Leave credentials, exports and business identifiers out of Git.

| Area | Repository evidence | Still to verify with the client |
| --- | --- | --- |
| App and devices | Windows x64, Android ID `com.jaypolymers.jay_polymers_app`, Java 17. Nonproduction Android builds request `.local` or `.staging` suffixes. Release falls back to debug signing without a configured keystore. | List deployed versions and hashes, OS, operator, device owner, pending counts, printer model, paper size, driver and test print. Compare installed and proposed certificate fingerprints using `apksigner verify --print-certs` on authorized APK copies. Confirm package, version code and an in-place upgrade with pending work on a spare device. Never uninstall to bypass a mismatch. |
| Backend | Fifteen migrations, custom token hook, three public media buckets, one public release bucket and two private document buckets in source. Local CLI linkage was removed from the active checkout. | Confirm real project references and deployed functions. Run [inventory](scripts/sql/phase0_inventory.sql) against an authorized isolated copy, compare migration history, actual grants, policies, publications and bucket settings, then independently check the enabled Auth hook and token role mapping. Stand-ins cannot establish these results. |
| Tally | Migration 008 seeds localhost port 9000, Jay Polymers, Sales, Sales GST, CGST, SGST, IGST and Round Off. These are repository defaults. | Confirm Windows sender, Tally release, company identity and books path, financial years, numbering and resets, GST treatment, bill-wise allocation, currency precision, ledgers, item and unit mappings, printer and existing exceptions. |
| Local data | Explicit production retains `jay_polymers.db` and `active_cart_v1`. Other targets use separate environment and host names. The Supabase SDK persists sessions by project host prefix. | Confirm prior installed builds actually use the protected host before reusing original files. Map every pending draft to the owner. Preserve app preferences and a consistent database snapshot including any required sidecars. Account separation within one environment remains a Phase 4 issue. |

### Tally rehearsal

1. On a dedicated disconnected test workstation or VM, provision a separate test company with synthetic dealers, ledgers, stock and invoices. Keep production books, shares and credentials inaccessible. Document the contract above and compare it with the client's configuration. A different port alone does not establish isolation.
2. Use a separate staging Supabase project or a local synthetic instance. A local or staging test build may explicitly set `TALLY_TEST_URL` to `http://127.0.0.1:19000` only. Set that exact host and unique test company in the isolated database. Default nonproduction builds block every XML request. Production continues to use the existing configured host. The displayed company is configured, not independently verified.
3. Confirm the sole open company directly in Tally. Rehearse one supervised synthetic order through invoice, verified voucher readback, PDF and reprint. Compare customer, lines, discounts, tax, round-off, voucher number, reference, GUID, stock and outstanding balance. A reprint must create zero additional vouchers. Stop on any mismatch and register the exception.
4. Record recovery-point and recovery-time targets with the owner. Record start and finish times and consistent backup cutoffs across database, private files, closed local app and Tally. Restore into separate empty destinations with senders and sync offline. Compare counts, every original ID, balances, voucher identities, PDF hashes and readability, pending lines and cart contents. Review differences and record owner approval before any reconnect. Never restore over live books.

## Role and workflow matrix

This is the acceptance checklist for isolated accounts. Actual authorization and client sign-off are pending. Test UI, database and file access separately with two customers and two representatives.

| Actor | Must preserve | Must be held or denied |
| --- | --- | --- |
| Admin | Approved staff, assignments, catalog, business and Tally settings, reporting | Destructive cleanup, unreviewed bulk updates, bypass of billing supervision |
| Accountant | Queue, chit, pricing review, approved invoicing, verified reprints and payment review | Second original, ambiguous post retry, unsupported payment inference |
| Sales representative | Assigned buyers, cart, offline save, own order history | Another rep's drafts, unrelated buyers and billing controls |
| Customer | Own catalog, enabled self-order, own history and authorized PDF | Another customer's order, file or price edits |
| Signed out, inactive or pending | Authentication or approval status only | Private data, writes and offline replay |
| Designated Windows operator | One supervised issue to the verified test company | Parallel posting, another company, unverified retries |

## Discrepancy register and rollback

Run [order_discrepancies.sql](scripts/sql/order_discrepancies.sql) in a read-only transaction on an authorized, consistent copy with complete visibility. It returns order IDs, status, line count and review reasons without URLs or customer details. A repeated identifier across periods is a review candidate. No row is repaired automatically. An empty report from partial permissions is insufficient.

| Reason | Hold and review |
| --- | --- |
| EMPTY_ORDER or REPEATED_DRAFT | Preserve header, attachments and all local lines. Compare draft owner, other copies and receipts before considering a separately reviewed recovery. |
| REPEATED_INVOICE or REPEATED_VOUCHER | Compare company, financial period, party, document, number and GUID before choosing the canonical record. |
| CHECK_POST or CHECK_INVOICE | Locate positive voucher evidence and the original file. Hold reposts. Recover a missing PDF only from verified source data. |
| Manual exceptions | Record mismatched payments, unlinked files, orphaned local work, price conflicts and discrepancies from the client comparison separately. |

**Register state** — The synthetic empty header was flagged and preserved. Live counts are unknown. For each real exception use a private case ID, source snapshot, affected ID, reason, evidence links, held action, named owner, proposed disposition, accounting reviewer and verification time. Keep the review read-only until a specific repair is approved.

**Rollback** — No schema, release or client data switch was made. Retain the previously installed package, signer evidence and backup manifests. The nine pre-existing workspace changes were copied and verified in the ignored local folder `.phase0-local/baseline-008313d/` with hashes, a patch and a restored copy. Original CLI metadata was moved to its `supabase-link/` subdirectory. Keep it private and disconnected. The existing dependency versions are preserved. The lockfile now identifies sqlite3 as a direct development dependency and includes six test dependencies for native Flutter integration tests. Recover individual files from the verified copy as needed without resetting unrelated work. Suspend further rollout until the remaining gates have evidence.
