# 📦 Jay Polymers App (Flutter Frontend)

This folder contains the cross-platform Flutter application for **Jay Polymers** (supporting Windows Desktop and Android Mobile).

For full project documentation, database setup, and architecture details, refer to the [Root README](../README.md).

---

## 🚀 Quick Start

### 1. Install Dependencies
```bash
flutter pub get
```

### 2. Run on Windows Desktop
```bash
flutter run -d windows
```

### 3. Run on Android Mobile
```bash
flutter run -d <device_id>
```

### 4. Build Windows Executable
```bash
flutter build windows --debug
```

### 5. Build Android APK
```bash
flutter build apk --release
```

---

## 🛠️ Key Directories

- `lib/core/` — App theme tokens, router (`go_router`), local Drift database, and Supabase config.
- `lib/features/` — Role-based screens and logic (`admin`, `rep`, `accountant`, `customer`, `auth`).
- `lib/shared/` — Reusable widgets (`AppCard`, `AppPrimaryButton`, `AppSecondaryButton`, `AppQtyStepper`, `StatusBadge`, `SyncIndicator`) and data models.
