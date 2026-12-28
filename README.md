# 📦 Jay Polymers — Order Management & Catalog App

A cross-platform (Windows Desktop & Android Mobile) B2B Order Management and Catalog Application built for **Jay Polymers** (distributor of agricultural and industrial pipes, valves, fittings, and polymers brands like Kisan, Vectus, Finolex, Ashirvad, Kothari, and more).

> **Phase 6–8 staging handoff**
> Apply migrations 037–039 in staging and complete the isolated Tally and device checks before any Android OTA release. [Start with the release checklist](PHASE_6_8_RELEASE_CHECKLIST.md).

---

## 🌟 Key Features & Role-Based Workflows

The workflows below describe intended access. The [audit](AUDIT.md) tracks outstanding enforcement gaps.

### 1. 🛡️ Admin Suite
- **Catalog Management**: Hierarchical navigation (`Brands` ➔ `Series` ➔ `Variants` / SKUs) with full CRUD support, technical specification attributes, packaging details, and HSN codes.
- **Bulk CSV Import**: Review supplier CSVs by verified SKU and publish catalog changes together. See [Phase 8](PHASE_8.md) for the file format and dry run.
- **Standard Discount Management**: Configure standard discount percentage rates per variant with effective timestamps and price preview.
- **Customer & Team Administration**: Approve and manage customer accounts, assign credit terms, and oversee Sales Representatives and Accountants.

### 2. 💼 Sales Representative Suite
- **Customer Assignment**: View assigned customer list, credit limits, and initiate new orders on behalf of customers.
- **Fast Catalog & Thumb-Friendly Cart**: Responsive product search, category browsing, and quantity steppers with standard packaging multiples.
- **Order Tracking**: Real-time status tracking (`Submitted`, `Chit Generated`, `Discounted`, `Invoiced`).

### 3. 📊 Accountant Suite
- **Order Queue & Filter Chips**: Filter incoming orders by status (`SUBMITTED`, `PROCESSING`, `APPROVED`, `INVOICED`).
- **Discount & Pricing Adjustments**: Review line items, apply custom negotiated discounts, and verify final totals.
- **Invoice & Delivery Chit Generation**: Edge-function and client-side PDF invoice generation, export, and printing.
- **Catalog Price Control**: Set or adjust variant standard discount rates directly from the accounting workspace.

### 4. 🛒 Customer Portal
- **Self-Service Catalog**: Real-time browsing of all authorized brands and series with MRP and discounted prices.
- **Order Placement & Cart**: Build carts, review estimated totals, and submit orders directly to the distributor queue.
- **Order History & Invoices**: Monitor order progress and view generated invoices.

---

## 🛠️ Architecture & Tech Stack

- **Framework**: [Flutter](https://flutter.dev/) 3.50.4 & Dart 3.14.4
- **State Management**: [Flutter Riverpod](https://pub.dev/packages/flutter_riverpod) (Notifier, FutureProvider, StreamProvider)
- **Routing**: [GoRouter](https://pub.dev/packages/go_router) with reactive auth guards
- **Backend & Database**: [Supabase](https://supabase.com/) (PostgreSQL, Row Level Security (RLS), Supabase Auth, Storage Buckets, Edge Functions)
- **Offline & Local Sync**: [Drift](https://drift.simonbinder.eu/) (SQLite) for offline draft storage & connectivity-aware syncing
- **UI / UX**: Custom warm-tone design system inspired by Stitch MCP:
  - Responsive breakpoint at `800px`:
    - **Desktop (≥ 800px)**: Left-side navigation rail (`AppSidebar`), expanded multi-column tables and grids.
    - **Mobile (< 800px)**: Thumb-friendly bottom navigation bar, touch-optimized stepper controls (`AppQtyStepper`).
  - Warm palette: Background `#F7F5F0`, Cards `#FFFFFF` with hairline `#EAE5D9` border, primary Teal `#147D82`, status-coded edge stripes and badges.

---

## 📁 Repository Structure

```text
POLYMERS APP/
├── data/                               # Catalog data files and normalized brand CSVs
│   ├── brand_catalogs/                 # Split catalog CSVs per brand (Kisan, Vectus, etc.)
│   └── jay_polymers_full_catalog.csv   # Consolidated master inventory
├── jay_polymers_app/                   # Flutter application root
│   ├── android/                        # Android platform project
│   ├── windows/                        # Windows Desktop C++ runner
│   ├── lib/
│   │   ├── core/                       # Core configuration, auth, DB, router, theme
│   │   │   ├── config/app_config.dart  # Supabase credentials & app settings
│   │   │   ├── db/                     # Drift SQLite local database & sync service
│   │   │   ├── router/app_router.dart  # GoRouter configuration & route guards
│   │   │   └── theme/app_theme.dart    # Theme data, color tokens, typography
│   │   ├── features/                   # Feature modules partitioned by role
│   │   │   ├── admin/                  # Admin dashboard & management screens
│   │   │   ├── rep/                    # Sales rep ordering & customer workflows
│   │   │   ├── accountant/             # Order verification & invoice generator
│   │   │   ├── customer/               # Customer portal & ordering
│   │   │   └── auth/                   # Login & registration screens
│   │   └── shared/                     # Shared models, widgets, and utilities
│   │       ├── models/                 # Data models (Order, Variant, Customer, etc.)
│   │       └── widgets/                # Reusable UI (AppCard, AppButtons, StatusBadge, etc.)
│   └── pubspec.yaml                    # Flutter dependencies
├── scripts/                            # Data normalization & import utilities
│   └── phase8/                         # Catalog validation report and regression checks
└── supabase/                           # Backend database schemas and migrations
    ├── migrations/                     # SQL schema, RLS policies, and auth triggers
    └── functions/                      # Deno Edge Functions (generate-invoice, etc.)
```

---

## Running the app

Phase 0 is in progress. See the [evidence and open release checks](PHASE_0.md) before using any client records. The supported targets are Windows desktop and Android. Web is outside this release.

Use Flutter **3.50.4 stable** with its Dart **3.14.4**, Git and the existing lockfile. Windows builds need Visual Studio 2022 with Desktop development with C++. Android uses JDK 17, SDK platform 36, build tools 36.0.0, platform tools, NDK 28.2.13676358 and a disposable emulator or test device. The Gradle wrapper selects Gradle 9.5.0. From the repository root run the following in PowerShell.

```powershell
Set-Location jay_polymers_app
flutter --version
flutter doctor -v
flutter pub get --enforce-lockfile
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub
flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart
dart ../scripts/phase0/check_targets.dart
```

For the native signed-out startup test, run `flutter test --no-pub -d windows --dart-define-from-file=config/test.example.json integration_test/phase0_startup_test.dart` on Windows. Substitute the ID of a disposable Android emulator for `windows` to run the same test on Android. Set the local JDK location through `JAVA_HOME` or your IDE. See [Android package and signer checks](PHASE_0.md#android-evidence-required-for-release) before attempting an upgrade.

### Select an isolated environment

Copy the appropriate example once to an ignored JSON file. Supply only the corresponding **public** Supabase client key. Build definitions are visible in a distributed app. Never put a service role, database password, operator password or signing key here. Preserve any site-specific `SELLER_GSTIN` and `SELLER_ADDRESS` overrides when preparing a build.

```powershell
if (!(Test-Path config/local.json)) { Copy-Item config/local.example.json config/local.json }
```

Set `APP_ENV`, `SUPABASE_URL` and `SUPABASE_ANON_KEY` in the copy. Use an origin without a trailing slash. An empty or invalid configuration shows **Setup required** before connecting or opening offline work.

| Target | Configuration |
| --- | --- |
| Local Windows | `local`, a standalone synthetic local Supabase instance at `http://127.0.0.1:54321` or `http://localhost:54321` |
| Android emulator | Copy the local settings to `config/emulator.json` and set the URL to `http://10.0.2.2:54321` for the host's local instance |
| Staging | Copy `config/staging.example.json` to `config/staging.json`. Use a separate synthetic project at `https://<20-character-project-ref>.supabase.co` and its own public key. Use staging for physical Android tests |
| Production | Reserved for a reviewed build using `config/production.example.json` as a template. The previous project host is reserved in `BuildTarget`. Confirm it against the installed client before rollout |
| Automated tests | `config/test.example.json` supplies dummy values to mocked tests. It cannot sign into a real backend |

Nonproduction builds block Tally XML by default. The test exception and the required company isolation are covered in [Phase 0](PHASE_0.md#tally-rehearsal). Never point the test port at live books.

### Launch and debug builds

```powershell
flutter run -d windows --no-pub --dart-define-from-file=config/local.json
flutter build windows --debug --no-pub --dart-define-from-file=config/local.json
flutter devices
flutter run -d <emulator-id> --no-pub --dart-define-from-file=config/emulator.json
flutter build apk --debug --no-pub --dart-define-from-file=config/emulator.json
```

Replace the device placeholder with the ID from `flutter devices`. Use `config/staging.json` instead on a dedicated staging device. Keep client installs intact. Android release configuration falls back to debug signing without a configured release keystore. Release distribution and Shorebird updates are on hold. See the [local Android update test](PHASE_0.md#android-upgrade-rehearsal-with-synthetic-data).

### Database and maintenance

Use an isolated project with all migrations 001–011 in order and independently configured Auth hooks, Storage and functions. The local [restore rehearsal](scripts/phase0/rehearse.py) uses synthetic fixtures and PostgreSQL stand-ins. It does not provision Supabase. This repository no longer ships a linked CLI project or a direct database uploader. Use the [read-only discrepancy query](scripts/sql/order_discrepancies.sql) for maintenance review.

Legacy Dart catalog scripts are restricted to a disposable local instance at `http://127.0.0.1:54321`. They read process variables `APP_ENV=local`, `SUPABASE_URL` and `SUPABASE_ANON_KEY`. Writers additionally require `JP_LOCAL_ADMIN_EMAIL` and `JP_LOCAL_ADMIN_PASSWORD` for a synthetic operator. Never provide credentials on the command line. Keep catalog imports paused on client projects.

---

## 📄 License

Proprietary software developed for **Jay Polymers**. All rights reserved.

