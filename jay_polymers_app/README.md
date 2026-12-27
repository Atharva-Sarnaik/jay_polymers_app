# 📦 Jay Polymers App (Flutter Frontend)

This folder contains the cross-platform Flutter application for **Jay Polymers** (supporting Windows Desktop and Android Mobile).

For full project documentation, database setup, and architecture details, refer to the [Root README](../README.md).

---

## Quick start

Use Flutter 3.50.4 and Dart 3.14.4. Follow [the environment setup and locked build commands](../README.md#running-the-app) for Windows and Android. An explicit build configuration is required. Review [Phase 0](../PHASE_0.md) before any integration test.

## 🛠️ Key Directories

- `lib/core/` — App theme tokens, router (`go_router`), local Drift database, and Supabase config.
- `lib/features/` — Role-based screens and logic (`admin`, `rep`, `accountant`, `customer`, `auth`).
- `lib/shared/` — Reusable widgets (`AppCard`, `AppPrimaryButton`, `AppSecondaryButton`, `AppQtyStepper`, `StatusBadge`, `SyncIndicator`) and data models.
