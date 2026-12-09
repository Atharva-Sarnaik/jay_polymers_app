# 🏛️ Jay Polymers Order Management App — System Architecture & Developer Handover Guide

> **Document Purpose**: This comprehensive guide serves as the single source of truth for the architecture, business domain, data models, state flows, and implementation details of the **Jay Polymers Order Management System**. It is structured to allow any incoming developer to immediately understand what has been built, how all components fit together, and how to continue extending the application.

---

## 📑 Table of Contents
1. [Business & Domain Overview](#1-business--domain-overview)
2. [High-Level System Architecture](#2-high-level-system-architecture)
3. [User Personas & Role-Based Workflows (RBAC)](#3-user-personas--role-based-workflows-rbac)
4. [Catalog & Pricing Domain Logic](#4-catalog--pricing-domain-logic)
5. [Order Lifecycle & State Transitions](#5-order-lifecycle--state-transitions)
6. [Frontend Architecture (Flutter & Riverpod)](#6-frontend-architecture-flutter--riverpod)
7. [Design System & Responsive Engine](#7-design-system--responsive-engine)
8. [Backend & Database Architecture (Supabase PostgreSQL)](#8-backend--database-architecture-supabase-postgresql)
9. [Offline Architecture & Sync Strategy (Drift SQLite)](#9-offline-architecture--sync-strategy-drift-sqlite)
10. [Edge Functions & PDF Generation](#10-edge-functions--pdf-generation)
11. [Codebase Map & Directory Layout](#11-codebase-map--directory-layout)
12. [Developer Environment & Local Run Guide](#12-developer-environment--local-run-guide)
13. [Key Engineering Nuances & Gotchas](#13-key-engineering-nuances--gotchas)
14. [Future Roadmap & Open Tasks](#14-future-roadmap--open-tasks)

---

## 1. Business & Domain Overview

**Jay Polymers** is a B2B wholesale distributor and supplier of agricultural, plumbing, and industrial piping systems, valves, and fittings based in Jaysingpur (Maharashtra, India).

### Key Business Realities Handled by the App:
1. **Multi-Brand Catalog**: Jay Polymers distributes products from top brands (Kisan, Vectus, Finolex, Ashirvad, Supreme, Prince, Prayag, Kothari, Tata, Ambika, Venus/Gloria, etc.).
2. **Deep Spec-Driven SKUs**: Products range across diameters (e.g. 20mm to 250mm), pressure ratings (e.g. 4kg, 6kg, 10kg, PN6, PN10), wall thicknesses (SDR 13.6, SDR 17, SDR 21), and materials (HDPE, PVC, CPVC, PTMT, Brass).
3. **Complex Compounded Wholesale Pricing**: Unlike retail e-commerce, wholesale pricing is calculated off MRP using multiple discount tiers:
   - **Standard Brand/Variant Trade Discount** (set by Admin)
   - **Customer/Negotiated Deal Discount** (reviewed by Accountant)
   - **Order-Level Flat Cash/Volume Discount** (applied prior to invoice)
4. **Warehouse Picking vs Tax Invoice**: The workflow requires an intermediate **Warehouse Picking Chit** before the final **GST Tax Invoice** is legally sealed.
5. **Field Sales Offline Need**: Sales representatives frequently visit agricultural dealers and rural hardware stores with weak network connectivity, requiring offline catalog browsing and draft order storage.

---

## 2. High-Level System Architecture

```mermaid
graph TD
    subgraph Client ["Client Tier (Flutter Codebase)"]
        DeskWin["Windows Desktop App\n(Left Nav Rail, Multi-Column)"]
        MobAnd["Android Mobile App\n(Bottom Nav, Steppers)"]
    end

    subgraph StateAndStorage ["Local Client Engine"]
        Riverpod["Riverpod State Notifiers\n(Cart, Auth, Catalog)"]
        GoRouter["GoRouter Engine\n(Role Guards & Redirects)"]
        DriftDB["Drift SQLite Local DB\n(Offline Drafts & Cached Catalog)"]
        Connectivity["Connectivity Plus\n(Live Online/Offline Detection)"]
    end

    subgraph Backend ["Backend Tier (Supabase)"]
        SupaAuth["Supabase Auth + JWT Hook\n(Claims: app_role)"]
        Postgres["PostgreSQL Database\n(RLS Policies Enabled)"]
        EdgeFunc["Deno Edge Functions\n(PDF Generation: Invoice/Chit)"]
        Storage["Storage Buckets\n(Logos, Images, Invoices, Chits)"]
    end

    Client --> Riverpod
    Client --> GoRouter
    Riverpod --> DriftDB
    Riverpod --> Connectivity
    Riverpod -->|HTTPS / WSS| Postgres
    Riverpod -->|Auth API| SupaAuth
    Riverpod -->|Functions API| EdgeFunc
    EdgeFunc -->|pdf-lib & Service Role| Postgres
    EdgeFunc -->|Upload PDF| Storage
```

---

## 3. User Personas & Role-Based Workflows (RBAC)

The application supports four distinct user roles, authenticated through Supabase Auth with custom claims (`app_role`):

```mermaid
flowchart LR
    User([User Logs In]) --> AuthCheck{Check app_role in JWT}
    AuthCheck -->|admin| AdminShell[Admin Workspace]
    AuthCheck -->|employee| RepShell[Sales Rep Workspace]
    AuthCheck -->|accountant| AcctShell[Accountant Workspace]
    AuthCheck -->|customer| CustShell[Customer Portal]
```

### 1. 🛡️ Administrator (`admin`)
- **Full Catalog Authority**: Add, edit, archive brands, series, variants, and technical spec attributes.
- **Bulk Catalog Ingestion**: Upload massive CSV price lists with automatic parsing and progress reporting.
- **Discount Governance**: Set standard discount percentages per variant with timestamped audit history.
- **Team & Customer Management**: Approve new customer and employee sign-ups; assign customers to specific sales representatives.

### 2. 💼 Sales Representative (`employee`)
- **Assigned Dealer Hub**: Views their assigned portfolio of retail dealers/customers.
- **On-Field Ordering**: Selects a customer, searches variants by diameter/pressure/spec, sets packaging quantities, and submits orders.
- **Order Tracking**: Monitors submitted order statuses from warehouse picking to delivery.

### 3. 📊 Accountant (`accountant`)
- **Order Queue Verification**: Receives submitted orders in real time.
- **Pricing & Margin Control**: Inspects standard discounts, applies additional negotiated line-item discounts, and adds order-level cash discounts.
- **Document Dispatch**: Triggers PDF Warehouse Delivery Chit and GST Tax Invoice generation (`JP-YYYY-NNNNN`).
- **Catalog Discount Fast-Entry**: Directly adjusts standard variant discount rates from an accounting perspective.

### 4. 🛒 Retail Customer / Dealer (`customer`)
- **Self-Service Ordering**: Browses authorized brands/series with clear MRP and standard discounts.
- **Cart & Draft Review**: Assembles items with package-quantity increments.
- **Order History & Invoices**: Tracks processing status and downloads finalized invoices.

---

## 4. Catalog & Pricing Domain Logic

### The 3-Tier Catalog Hierarchy
```text
Brand (e.g. Kisan)
  └── Series (e.g. HDPE Pipes PE-100)
        └── Variant / SKU (e.g. 63mm 6kg PN6 SDR 21)
              └── Spec Attributes (e.g. Material: HDPE, Pressure: 6kg, Size: 63mm)
```

### The Compounded Wholesale Pricing Formula
Wholesale pricing in this sector does **not** subtract flat sums. Discounts are multiplicative:

$$\text{Unit Price} = \text{MRP Snapshot} \times \left(1 - \frac{\text{Std Discount \%}}{100}\right) \times \left(1 - \frac{\text{Additional Discount \%}}{100}\right)$$

$$\text{Line Total} = \text{Unit Price} \times \text{Quantity}$$

$$\text{Subtotal} = \sum \text{Line Total}$$

$$\text{Taxable Total} = \text{Subtotal} \times \left(1 - \frac{\text{Order Flat Discount \%}}{100}\right)$$

$$\text{CGST (9\%)} = \text{Taxable Total} \times 0.09, \quad \text{SGST (9\%)} = \text{Taxable Total} \times 0.09$$

$$\text{Grand Invoice Total} = \text{Taxable Total} + \text{CGST} + \text{SGST}$$

> [!IMPORTANT]
> **Immutability Rule**: When an order is submitted, the variant's `MRP` and `currentDiscountRate` are copied as **snapshots** (`mrp_snapshot`, `std_discount_rate_snapshot`) into `order_line_items`. Subsequent catalog price updates never alter past or in-flight orders.

---

## 5. Order Lifecycle & State Transitions

```mermaid
stateDiagram-v2
    [*] --> DRAFT: Rep or Customer builds cart
    DRAFT --> SUBMITTED: Order submitted (online / synced)
    SUBMITTED --> CHIT_GENERATED: Accountant / Warehouse generates picking chit
    CHIT_GENERATED --> DISCOUNTED: Accountant applies line-item or order discounts
    DISCOUNTED --> INVOICED: Final GST invoice generated & numbered
    INVOICED --> SENT_TO_CUSTOMER: Dispatched with tracking/PDF sent
    SENT_TO_CUSTOMER --> [*]
```

### Status Descriptions:
- `DRAFT`: Local in-memory cart or SQLite draft before dispatch to Supabase.
- `SUBMITTED`: Order placed into the central queue; inventory holds pending.
- `CHIT_GENERATED`: Warehouse picking slip generated for physical stock retrieval.
- `DISCOUNTED`: Accountant has verified pricing and applied trade/order discounts.
- `INVOICED`: Formal GST invoice sequence issued (`JP-YYYY-NNNNN`), PDF compiled.
- `SENT_TO_CUSTOMER`: Order dispatched and completed.

---

## 6. Frontend Architecture (Flutter & Riverpod)

The Flutter codebase is modularized by feature with a shared core:

```text
jay_polymers_app/lib/
├── app.dart                   # Root MaterialApp with theme & router configuration
├── main.dart                  # Async initialization (Supabase, Drift DB, RunApp)
├── core/
│   ├── auth/                  # AuthState, AuthNotifier, role extraction from JWT
│   ├── config/app_config.dart # Static environment keys, Supabase URLs, buckets
│   ├── db/                    # Drift SQLite database & offline synchronization
│   ├── providers/             # Global providers (Connectivity, Network status)
│   ├── router/app_router.dart # GoRouter declaration, route paths, redirects
│   ├── supabase/              # Supabase singleton client
│   └── theme/app_theme.dart   # Design tokens, color palette, typography
├── features/
│   ├── admin/                 # Admin Shell, Screens (Brands, Series, Variants, Team, Import, Discount)
│   ├── rep/                   # Rep Shell, Screens (Customers, Catalog, Cart, History)
│   ├── accountant/            # Accountant Shell, Screens (Queue, Detail, Discount, Invoice)
│   ├── customer/              # Customer Shell, Screens (Catalog, Detail, Cart)
│   └── auth/                  # LoginScreen, SignupScreen
└── shared/
    ├── models/models.dart     # Immutable model entities (Brand, Series, Variant, Order, LineItem)
    ├── screens/               # Shared search and splash screens
    └── widgets/               # Reusable UI component library (AppCard, AppButtons, StatusBadge, etc.)
```

### State Management Conventions
- **`NotifierProvider`**: Used for stateful mutations like `cartProvider` (`CartNotifier`).
- **`FutureProvider.autoDispose.family`**: Used for database queries with automatic disposal when leaving the screen (e.g. `variantsForSeriesProvider(seriesId)`).
- **`StateProvider`**: Used for simple UI filtering (e.g. `orderStatusFilterProvider`, `variantSearchQueryProvider`).

---

## 7. Design System & Responsive Engine

The application adopts a unified design system inspired by **Stitch MCP design tokens**:

| Token Category | Value | Purpose |
| :--- | :--- | :--- |
| **Page Background** | `#F7F5F0` | Warm, low-fatigue off-white canvas |
| **Surface Cards** | `#FFFFFF` | Content containers with `0.5px solid #EAE5D9`, radius `10–12px`, 0 elevation |
| **Primary Text** | `#1E2A38` | Deep navy ink for high readability |
| **Secondary Text** | `#6B7280` | Subtle gray for metadata and specs |
| **Accent Primary** | `#147D82` | Industrial Teal for primary buttons, active tabs, and highlights |
| **Accent Active** | `#0F5F63` | Darker teal for button press and hover |
| **Status: Success** | `#1F9254` (Tint `#E3F5EA`) | `INVOICED`, `SENT_TO_CUSTOMER`, active indicators |
| **Status: Pending** | `#C2410C` (Tint `#FDECE1`) | `SUBMITTED`, `DRAFT`, offline items |
| **Status: In-Progress**| `#3B5BDB` (Tint `#E8ECFB`) | `CHIT_GENERATED`, `DISCOUNTED`, processing |

### Responsive Engine (`800px Breakpoint`)
Rather than maintaining separate desktop and mobile apps, every role shell (`admin_shell.dart`, `rep_shell.dart`, etc.) checks `MediaQuery.of(context).size.width`:
- **Desktop (Width ≥ 800px)**: Persistent 240px navigation rail ([`AppSidebar`](file:///c:/Users/Atharva%20Sarnaik/Desktop/POLYMERS%20APP/jay_polymers_app/lib/shared/widgets/app_sidebar.dart)), multi-column grid layouts, comfortable desktop density.
- **Mobile (Width < 800px)**: Bottom Navigation Bar, top sync indicator, single-column touch lists, and [`AppQtyStepper`](file:///c:/Users/Atharva%20Sarnaik/Desktop/POLYMERS%20APP/jay_polymers_app/lib/shared/widgets/app_buttons.dart) controls.

---

## 8. Backend & Database Architecture (Supabase PostgreSQL)

### Entity-Relationship Diagram
```mermaid
erDiagram
    PROFILES ||--o{ ORDERS : "employee places"
    CUSTOMERS ||--o{ ORDERS : "receives"
    ORDERS ||--|{ ORDER_LINE_ITEMS : "contains"
    BRANDS ||--|{ SERIES : "owns"
    SERIES ||--|{ VARIANTS : "categorizes"
    VARIANTS ||--o{ VARIANT_SPEC_ATTRIBUTES : "describes"
    VARIANTS ||--o{ DISCOUNT_RATE_HISTORY : "tracks rates"
    VARIANTS ||--o{ ORDER_LINE_ITEMS : "referenced in"
    PROFILES ||--o{ EMPLOYEE_CUSTOMER_ASSIGNMENTS : "assigned to"
    CUSTOMERS ||--o{ EMPLOYEE_CUSTOMER_ASSIGNMENTS : "assigned to"

    PROFILES {
        uuid id PK
        text full_name
        app_role role
        timestamptz created_at
    }

    BRANDS {
        uuid id PK
        text name
        text logo_url
    }

    SERIES {
        uuid id PK
        uuid brand_id FK
        text name
        text hero_image_url
    }

    VARIANTS {
        uuid id PK
        uuid series_id FK
        text name
        numeric mrp
        int std_pkg_qty
        int box_pkg_qty
        text hsn_code
        boolean is_active
    }

    ORDERS {
        uuid id PK
        uuid customer_id FK
        uuid employee_id FK
        order_status status
        numeric order_discount_pct
        text invoice_number
        text chit_pdf_url
        text invoice_pdf_url
    }

    ORDER_LINE_ITEMS {
        uuid id PK
        uuid order_id FK
        uuid variant_id FK
        int qty
        numeric mrp_snapshot
        numeric std_discount_rate_snapshot
        numeric additional_discount_rate
    }
```

### Security & Row Level Security (RLS)
Security is enforced directly at the Postgres engine level using custom JWT claims:
- Helper SQL function `get_my_role()` reads `auth.jwt() ->> 'app_role'`.
- `is_admin()`, `is_employee()`, `is_accountant()` enforce role-specific permissions.
- **Sales Rep Isolation**: Employees can only see their assigned customers (`employee_customer_assignments`) and orders they personally created.
- **Accountant Visibility**: Accountants have read/write access across all orders to review queues and apply discounts.

---

## 9. Offline Architecture & Sync Strategy (Drift SQLite)

To support sales reps in rural hardware markets with unreliable internet:
1. **Local Drift Database**: Defines `LocalBrands`, `LocalSeries`, `LocalVariants`, `LocalOrders`, and `LocalOrderLineItems`.
2. **Offline Draft Creation**: When `ref.read(isOnlineProvider)` is `false`, order submission assigns a local UUID (`local_draft_id`), saves items to SQLite with `pendingSync = true`, and informs the user.
3. **Sync Service (`sync_service.dart`)**: Listens to connectivity changes. Upon regaining network connectivity, it iterates pending drafts, submits them to Supabase, replaces local IDs with remote IDs, and clears `pendingSync`.
4. **Top Bar Indicator ([`SyncIndicator`](file:///c:/Users/Atharva%20Sarnaik/Desktop/POLYMERS%20APP/jay_polymers_app/lib/shared/widgets/sync_indicator.dart))**: Visually confirms whether the app is currently `Online` (green pill) or `Offline` (gray pill).

---

## 10. Edge Functions & PDF Generation

Located under `supabase/functions/`:

### 1. `generate-invoice` (`index.ts`)
- Invoked when the accountant approves an order.
- Fetches order, line items, customer GSTIN, and company GST details.
- Computes CGST/SGST (18% split into 9% + 9%).
- Uses `pdf-lib` to construct a formal tax invoice.
- Uploads the resulting PDF to Supabase Storage bucket `invoices/` and saves the signed URL and sequential invoice number (`generate_invoice_number()`) to `orders.invoice_number`.

### 2. `generate-chit` (`index.ts`)
- Generates warehouse delivery/picking chits listing variant names, sizes, packaging quantities, and box counts without financial pricing to facilitate physical order packing.

---

## 11. Codebase Map & Directory Layout

```text
c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\
├── ARCHITECTURE.md                  # This document
├── README.md                        # Quick start & repository overview
├── data/                            # Raw and normalized CSV inventory files
│   ├── brand_catalogs/              # Individual split CSVs per brand
│   └── jay_polymers_full_catalog.csv# Consolidated master catalog
├── scripts/                         # Operational data scripts
│   ├── compare_catalogs.py          # Diff checking between catalog versions
│   ├── split_by_brands.py           # Catalog splitting and fuzzy brand normalizer
│   └── upload_catalog.js            # Node script for direct catalog batch insertion
├── supabase/                        # Backend assets
│   ├── migrations/                  # 001_schema, 002_rls, 003_auth, 004_storage
│   └── functions/                   # Deno Edge Functions (generate-invoice, generate-chit)
└── jay_polymers_app/                # Flutter frontend project
    ├── pubspec.yaml                 # Dependencies & Flutter configurations
    ├── lib/
    │   ├── main.dart                # App entrypoint
    │   ├── app.dart                 # App widget, GoRouter setup, Theme injection
    │   ├── core/                    # Core infrastructure
    │   │   ├── config/app_config.dart
    │   │   ├── router/app_router.dart
    │   │   ├── theme/app_theme.dart
    │   │   ├── auth/auth_provider.dart
    │   │   ├── db/local_database.dart
    │   │   └── supabase/supabase_client.dart
    │   ├── features/                # Domain role feature implementations
    │   │   ├── admin/screens/       # Catalog, team, customer management, CSV import
    │   │   ├── rep/screens/         # Rep customer list, catalog browse, cart
    │   │   ├── accountant/screens/  # Order queue, review, discount, invoice
    │   │   ├── customer/screens/    # Customer self-service catalog & tracking
    │   │   └── auth/                # Login and registration
    │   └── shared/                  # Shared components
    │       ├── models/models.dart   # Entities (Brand, Series, Variant, Order, etc.)
    │       ├── widgets/app_card.dart# Hairline surface card with 3px status stripe
    │       ├── widgets/app_buttons.dart # Teal Primary, Outlined Secondary, AppQtyStepper
    │       └── widgets/status_badge.dart# Tinted status badges
```

---

## 12. Developer Environment & Local Run Guide

### 1. Requirements
- **Flutter SDK**: `^3.10.0` or higher
- **Dart SDK**: `^3.0.0`
- **For Windows**: Visual Studio 2022 Community with **Desktop development with C++**
- **For Android**: Android Studio, Android SDK 33+, JDK 17

### 2. Setup Steps
```bash
# 1. Clone repository
git clone https://github.com/Atharva-Sarnaik/jay_polymers_app.git
cd jay_polymers_app/jay_polymers_app

# 2. Install Flutter packages
flutter pub get

# 3. Verify toolchain
flutter doctor
```

### 3. Running Locally
```bash
# Run on Windows Desktop
flutter run -d windows

# Run on Android Device / Emulator
flutter run -d <device_id>

# Run in Chrome (Web)
flutter run -d chrome
```

### 4. Compiling Builds
```bash
# Windows Debug Executable
flutter build windows --debug

# Windows Production Release
flutter build windows --release

# Android Production APK
flutter build apk --release
```

---

## 13. Key Engineering Nuances & Gotchas

> [!WARNING]
> **Read before modifying code**:

1. **`AppQtyStepper` Target Size**:
   On Windows desktop, standard Flutter `IconButton` with default padding can suffer from hit-test clipping inside tight list tiles. Use `AppQtyStepper` (which uses explicit `InkWell` containers with horizontal padding) instead of raw text fields or miniature icon buttons.
2. **`setVariantQty` vs `setQty`**:
   `CartNotifier.setQty(variantId, qty)` expects the item to already exist in the cart. When adding an item starting from quantity `0`, always invoke `CartNotifier.setVariantQty(variant, qty)` so the `Variant` entity is available to create the new `CartItem`.
3. **CSV Package Ingestion**:
   In `csv: ^8.0.0`, `CsvToListConverter` was restructured. Use `const CsvDecoder().convert(csvString)` as implemented in `catalog_import_screen.dart`.
4. **Color Values Modernization**:
   Flutter 3.27+ deprecated `withOpacity(x)` in favor of `.withValues(alpha: x)` to avoid precision loss. When modifying theme colors, prefer `withValues(alpha: ...)` or use predefined tints (`AppTheme.successTint`, `AppTheme.pendingTint`, `AppTheme.inProgressTint`).
5. **Supabase Auth Hook for JWT**:
   If a new developer creates a new Supabase project, they **must** enable the Custom Access Token Hook (`custom_access_token_hook` in `003_auth_triggers.sql`) under *Project Settings -> Auth -> Hooks*. Without this hook, the JWT will lack the `app_role` claim, causing RLS to fail.

---

## 14. Future Roadmap & Open Tasks

For the developer taking over, here are the recommended next priorities:
- [ ] **Push Notifications**: Integrate Firebase Cloud Messaging (FCM) or Supabase Realtime broadcast to alert Accountants when a new order is submitted.
- [ ] **WhatsApp Invoice Sharing**: Integrate WhatsApp Cloud API or `url_launcher` with pre-filled order confirmation messages for Indian retail dealers.
- [ ] **Excel Export for Tally / Accounting Software**: Add an admin/accountant export option to export orders directly into Tally XML or standard format for Indian bookkeeping.
- [ ] **Barcode / QR Scanning**: Integrate camera scanning for instant variant lookup in physical warehouse shelves.

---
*Authored for Jay Polymers App Engineering Handover — November 2026.*

