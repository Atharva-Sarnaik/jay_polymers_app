# 📦 Jay Polymers — Order Management & Catalog App

A cross-platform (Windows Desktop & Android Mobile) B2B Order Management and Catalog Application built for **Jay Polymers** (distributor of agricultural and industrial pipes, valves, fittings, and polymers brands like Kisan, Vectus, Finolex, Ashirvad, Kothari, and more).

---

## 🌟 Key Features & Role-Based Workflows

The application implements strict role-based access control (RBAC) powered by Supabase Auth and GoRouter guards:

### 1. 🛡️ Admin Suite
- **Catalog Management**: Hierarchical navigation (`Brands` ➔ `Series` ➔ `Variants` / SKUs) with full CRUD support, technical specification attributes, packaging details, and HSN codes.
- **Bulk CSV Import**: High-performance CSV parser to bulk import or update thousands of products and prices with live progress.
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

- **Framework**: [Flutter](https://flutter.dev/) (SDK ^3.10+) & Dart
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
│   ├── compare_catalogs.py             # Script to compare and diff catalog versions
│   ├── split_by_brands.py              # Script to categorize items by brand
│   └── upload_catalog.js               # Node.js script for direct database upload
└── supabase/                           # Backend database schemas and migrations
    ├── migrations/                     # SQL schema, RLS policies, and auth triggers
    └── functions/                      # Deno Edge Functions (generate-invoice, etc.)
```

---

## 🚀 How to Run Locally

### 1. Prerequisites
Ensure you have the following installed on your machine:
- **Flutter SDK** (3.10 or newer)
  - Verify with: `flutter doctor`
- **Git**
- **For Windows Desktop**:
  - Visual Studio 2022 with **"Desktop development with C++"** workload installed.
- **For Android Mobile**:
  - Android Studio with Android SDK & Emulator (or a physical device with USB debugging enabled).

---

### 2. Setup & Configuration

1. **Clone the repository**:
   ```bash
   git clone https://github.com/Atharva-Sarnaik/jay_polymers_app.git
   cd jay_polymers_app
   ```

2. **Navigate into the Flutter project folder**:
   ```bash
   cd jay_polymers_app
   ```

3. **Install dependencies**:
   ```bash
   flutter pub get
   ```

4. **Verify Supabase Configuration**:
   Open `lib/core/config/app_config.dart` and verify your Supabase URL and anon key:
   ```dart
   class AppConfig {
     static const String supabaseUrl = 'https://<your-project>.supabase.co';
     static const String supabaseAnonKey = '<your-anon-key>';
   }
   ```

---

### 3. Running the App

#### Running on Windows Desktop:
```bash
flutter run -d windows
```

#### Running on Android:
Connect an Android device or start an emulator, then run:
```bash
flutter devices
flutter run -d <device_id>
```

#### Running on Chrome / Web (Development):
```bash
flutter run -d chrome
```

---

### 4. Building Executables

#### Windows (Debug / Release Executable):
```bash
# Debug build
flutter build windows --debug

# Release build (outputs to build\windows\x64\runner\Release\)
flutter build windows --release
```

#### Android APK:
```bash
flutter build apk --release
```

---

## 🗄️ Database Setup (Supabase)

If setting up a fresh Supabase project:
1. Run the migration scripts in sequential order from `supabase/migrations/` using the Supabase SQL Editor:
   - `001_initial_schema.sql` (Creates tables: `brands`, `series`, `variants`, `customers`, `orders`, `order_line_items`, `profiles`)
   - `002_rls_policies.sql` (Applies role-based Row Level Security policies)
   - `003_auth_triggers.sql` (Sets up auth profile hooks and triggers)
   - `004_storage_buckets.sql` (Configures storage buckets for logos, chits, and invoices)
2. Deploy Supabase Edge Functions:
   ```bash
   supabase functions deploy generate-invoice
   supabase functions deploy generate-chit
   ```

---

## 📄 License

Proprietary software developed for **Jay Polymers**. All rights reserved.

