# Phase 5 — Tally Connection, Company-Side Worker & Master Data

**Status:** Phase 5 Complete Locally After Post-`036` Response-Guard Review (PostgreSQL 18 `001`–`036`, cross-platform `scripts/phase5/verify_phase5.py`, **6/6** `phase5_direct_identity_matrix_test.dart`, **28/28** `test/review` incl. `N07`–`N08`, `R05`–`R07`, and `G03`, **3/3** `isolated_test.dart`, **215/215** full Flutter suite, Android/Windows debug builds, and R8 minification passed). Live worker pairing, activation, real master mutations, voucher posting, and hosted Ubuntu CI confirmation remain disabled/pending isolated Tally test-company acceptance and accountant sign-off.

---

## 1. Seven-ID Traceability Matrix (`T05`, `T07`–`T12`)

| ID | Requirement | Implementation | Evidence |
| :--- | :--- | :--- | :--- |
| **T05** | Balanced XML & Round-Off Ledger | `TallyClient.validateBalancedVoucherEntries` enforces exact integer-paise balance (`-party + taxable + cgst + sgst + igst + round_off == 0`), required non-blank Sales/Tax/Round Off ledgers, and both rounding directions before sending XML. | `test/phase5/phase5_regression_test.dart` (₹119.18 exact, ₹119.00 with −₹0.18, ₹120.00 with +₹0.35, blank ledger block, Diagnostic 3 inverted). |
| **T07** | Safe Master Identity Matching | `TallyMasterMatcher` (`lib/core/tally/tally_master_matcher.dart`) matches customers and variants by stable `tallyGuid` first or unique exact agreed fields; flags duplicate names, conflicting GSTINs, unit/HSN mismatches, and cross-brand duplicates for review. | `test/phase5/phase5_regression_test.dart` (`T07`) + wired into `tally_sync_screen.dart` `_autoMatchCustomers` / `_autoMatchVariants`. |
| **T08** | Units & Signed Decimal Stock Observations | `StockObservation` (`lib/core/tally/tally_stock_observations.dart`) + `tally_stock_observations` table (`034`) preserve zero, fractions, negative balances, missing, malformed, and unknown conversions distinctly without coercing invalid values to zero or fabricating source times. | `test/phase5/phase5_regression_test.dart` (`T08`) + `scripts/phase5/verify_phase5.py` (`NEGATIVE` `-5.2500` & `VALID` `22.7500`). |
| **T09** | Company Identity & Readiness | `TallyClient.testConnection` distinguishes network `reachable` from verified company `connected`, rejects blank/wrong/duplicate companies, and returns the exact matched company name. | `test/phase5/phase5_regression_test.dart` (`T09`, Diagnostic 2 inverted). |
| **T10** | Master Setup Separated from Billing | Per-record error tracking and reporting in `tally_sync_screen.dart` (`_pushMissingCustomers`, `_pushMissingVariants`) + `tally_master_setup_runs` table (`034`); unresolved failures report exact `created / failed` counts without aborting silently or claiming false success. | `034_phase5_tally_worker_and_masters.sql` + `tally_sync_screen.dart`. |
| **T11** | Connection Boundary & Windows Worker | `TallyGateway` / `DirectTallyGateway` narrow interface (`lib/core/tally/tally_gateway.dart`), `tally_workers` + `tally_worker_jobs` + `claim_tally_worker_job` (`034`, `FOR UPDATE SKIP LOCKED`, read-only default, revocable), cutover flags on `tally_config`, and `tool/tally_worker/worker_main.dart` loopback-guarded read-only worker skeleton. | `scripts/phase5/verify_phase5.py` (`T11` registration, read-only claim skipping `POST_SALES_VOUCHER`, unauthorized/revoked rejection) + `test/phase5/phase5_regression_test.dart` (`DirectTallyGateway` disabled block). |
| **T12** | Safe Stale Manual Mapping & Unlink | `showManualMappingDialog` warns on missing/renamed entries, never throws when saving without a valid selection, and provides explicit audited **Unlink** backed by `unlink_customer_tally_ledger` / `unlink_variant_tally_stock_item` (`034`). | `test/phase5/phase5_regression_test.dart` (`T12` widget test) + `scripts/phase5/verify_phase5.py` (2 unlink audit rows in `audit_logs`). |

---

## 2. Migration `034_phase5_tally_worker_and_masters.sql`
Additive forward migration (preserves `001`–`033`):
- `tally_config`: adds `company_guid`, `expected_fy_start`, `worker_mode_enabled` (`FALSE`), `direct_client_tally_disabled` (`FALSE`).
- `tally_workers`: company/environment-bound worker identities storing only `token_sha256`, `read_only` (`TRUE` default), `can_post_vouchers` (`FALSE` default), `status` (`ACTIVE`/`PAUSED`/`REVOKED`), `last_heartbeat_at`, `revoked_at`.
- `tally_worker_jobs`: scoped job queue with `register_tally_worker`, `revoke_tally_worker`, and `claim_tally_worker_job` (`authenticated` cannot call `claim_tally_worker_job` directly; restricted to trusted backend/service role).
- `tally_master_mappings`: versioned company-scoped mappings + `unlink_customer_tally_ledger` and `unlink_variant_tally_stock_item` RPCs using existing `customers.tally_guid` / `variants.tally_guid` columns and `audit_logs.previous_value`.
- `tally_stock_observations` and `tally_master_setup_runs`.

---

## 3. Worker Installation, Revocation & Least-Privilege Configuration
1. **Provisioning (deferred until test-company approval)**: Generate a random high-entropy worker token, store the raw secret in OS-protected storage (Windows Credential Manager / service environment), and register only its SHA-256 hex digest via `register_tally_worker(..., p_read_only => TRUE, p_can_post_vouchers => FALSE)`.
2. **Loopback Enforcement**: `tool/tally_worker/worker_main.dart` rejects non-loopback `JP_TALLY_LOCAL_URL` hosts and refuses `readOnly=false` in Phase 5.
3. **Revocation**: Admin executes `revoke_tally_worker(worker_id)`. Revoked workers immediately fail `claim_tally_worker_job` with `WORKER_REVOKED`, and unstarted claimed jobs return to `PENDING` without losing queued work.
4. **No Client Secrets**: Android and ordinary desktop builds never embed `service_role` keys or require direct Tally HTTP port access once `direct_client_tally_disabled = TRUE`.

---

## 4. Staged Cutover Controls & Feature Switches
- `worker_mode_enabled = FALSE` (default): keeps existing compatible workflow untouched during Phase 5 local verification.
- `direct_client_tally_disabled = FALSE` (default): flip to `TRUE` via controlled admin rollout only after the Windows worker is paired and verified in the isolated test company. No dual writers or silent fallback to direct posting.
- **Read-Only Recovery**: On any mismatch or suspected external discrepancy, stop or revoke the worker, keep mappings read-only, preserve `tally_master_mappings` history and `tally_stock_observations`, and never delete external Tally masters or resend uncertain vouchers automatically.

---

## 5. Known Unsupported Cases & Pending Live Test-Company Acceptance
- **Live TallyPrime Validation Pending**: All XML and worker checks in Phase 5 used deterministic mock HTTP responses and disposable local PostgreSQL 18 clusters. No live Tally company was contacted and no evidence is fabricated about the client's installed TallyPrime 7.2 runtime.
- **Test-Company Acceptance Checklist (Required Before Live Enablement)**:
  - [ ] Confirm stable `GUID` and `MASTERID` persistence across ledger/item rename and backup restore.
  - [ ] Confirm exact `REFERENCE` round-trip length and duplicate lookup behavior on the client's TallyPrime release.
  - [ ] Confirm bill-wise allocations and partial/full receipt export schema.
  - [ ] Confirm exact unit strings and explicit conversion table (e.g., `Box` ↔ `Nos`, `Mtr` decimals) with accountant sign-off.
  - [ ] Confirm Round Off ledger name, parent group, and sign convention for both `+` and `−` adjustments on real test vouchers.
  - [ ] Obtain owner & accountant sign-off before enabling `worker_mode_enabled = TRUE` or disabling legacy direct access.
