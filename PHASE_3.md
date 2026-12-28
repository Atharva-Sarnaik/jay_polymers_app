# Phase 3 — Orders, Pricing, Credit & Quote Consistency

**Status:** Implemented & Locally Verified (PostgreSQL 18 `001`–`032` + Flutter unit/widget/regression suites + Windows/Android debug builds). Live Supabase cloud deployment, Edge Function execution, and live TallyPrime voucher posting remain pending external cutover.

---

## 1. Migration Order & Contracts (`030`, `031`, `032`)
Apply `030_phase3_pricing_orders_credit.sql`, `031_phase3_review_fixes.sql`, and `032_phase3_gate_fixes.sql` strictly in order after `029`.

### Part A Gate Corrections (`032_phase3_gate_fixes.sql`)
- **A1 (Preview/Save Parity)**: `preview_order_quote` now matches `apply_discounts_atomic` stacking, explicit `p_clear_order_discount`, duplicate-line validation, and order-dealer verification.
- **A2 (No Silent Ambiguous Tax)**: `submit_order_atomic` and `apply_discounts_atomic` always pass `p_require_known_tax := TRUE` (rejecting `AMBIGUOUS_SUPPLY_STATE` even when `seller_state_code` is blank) and assert `cgst + sgst + igst = total_tax` and `taxable + total_tax + round_off = payable`.
- **A3 (Pre-Network Request ID Durability)**: `CartNotifier._restoreCart` restores `_pendingDraftKey` bound to `env`, `user_id`, `scope_id`, `revision`, and basket fingerprint; `ensurePendingDraftId()` awaits durable write + `prefs.reload()` readback before network calls.
- **A4 (Per-Actor Replay & Shared Document Model)**: Added `orders.submitted_by_user_id` (preventing cross-member receipt disclosure for the same dealer), replay resolution before `acceptance_paused`, `lookup_order_submission_receipt` RPC, `TallyInvoicePdf.computeDisplayModel`, and stored-paise rendering in `supabase/functions/generate-invoice/index.ts`.

### New & Evolved Server Contracts
- **`resolve_supply_tax_regime(p_seller_state, p_seller_gstin, p_buyer_state, p_buyer_gstin, p_buyer_reg)` (`F10`)**:
  - Resolves `LOCAL` (CGST+SGST), `INTERSTATE` (IGST), or `AMBIGUOUS` (missing seller/buyer state, unregistered buyer without explicit supply state, or conflicting `state_code` vs GSTIN prefix).
- **`compute_order_quote_internal(...)` (`F05`, `F13`, `F14`, `A09`)**:
  - Single PostgreSQL `NUMERIC(20,8)` fixed-precision pricing engine shared by `preview_order_quote`, `submit_order_atomic`, and `apply_discounts_atomic`.
  - Aggregates duplicate `variant_id`s before validating `std_pkg_qty` multiples when `enforce_pkg_multiples = TRUE`.
  - Queries `discount_rate_history` with `effective_from <= p_as_of ORDER BY effective_from DESC, created_at DESC, id DESC LIMIT 1` (ignoring future rates).
  - Computes `line_taxable_paise = ROUND(effective_unit * qty * 100)::BIGINT`, `line_tax_paise = ROUND(line_taxable_paise * gst_pct / 100)::BIGINT`, odd-paise split (`cgst_paise = line_tax_paise / 2`, `sgst_paise = line_tax_paise - cgst_paise`), and rupee round-off (`round_off_enabled`).
- **`preview_order_quote(...)` (`F08`, `F01`)**:
  - Read-only `SECURITY DEFINER` RPC returning exact `MoneyQuote` JSON (`taxable_paise`, `cgst_paise`, `sgst_paise`, `igst_paise`, `total_tax_paise`, `round_off_paise`, `payable_paise`, `tax_regime`, `business_date`, `lines`).
- **`compute_dealer_exposure_paise(p_customer_id)` (`F06`, `F07`)**:
  - Sums unpaid exposure across all channels (`SUBMITTED`, `CHIT_GENERATED`, `DISCOUNTED`, `INVOICED`, `SENT_TO_CUSTOMER`) using `COALESCE(orders.payable_paise, legacy_compute) - ROUND(paid_amount * 100)`.
- **`submit_order_atomic(..., p_client_created_at DEFAULT NULL)` (`B04`, `O01`)**:
  - Serializes `local_draft_id` via `pg_advisory_xact_lock(hashtext(local_draft_id))` and locks the `customers` row (`FOR UPDATE`).
  - Inserts `orders`, `order_line_items` (sealed by `guard_sealed_order_lines` trigger), `order_price_revisions` (`revision_no = 1`, `ACCEPTED`), and `audit_logs` (`ORDER_ACCEPTED`) atomically.
  - Idempotent replay returns the original receipt (`deduplicated: TRUE`); conflicting payloads raise an exception.
- **`apply_discounts_atomic(..., p_expected_revision DEFAULT NULL)` (`F08`, `F09`)**:
  - Locks `orders` and `customers` (`FOR UPDATE`), checks `p_expected_revision`, validates all `p_line_discounts` IDs belong to the order, recomputes `compute_order_quote_internal`, rechecks credit if payable increased, increments `current_price_revision`, and records `order_price_revisions` (`DISCOUNTED`) + `audit_logs`.
- **`get_dashboard_summary()` (`F01`, `F04`)**:
  - Reads `orders.payable_paise / 100.0` so dashboard totals match Order Detail, PDFs, and Payment Sync to the paise.

---

## 2. Issue Traceability Matrix (All 13 Phase 3 Findings)
| ID | Implementation | Verification |
| :--- | :--- | :--- |
| **B04** | `submit_order_atomic` + `guard_sealed_order_lines` trigger + `MoneyEngine` | `verify_phase3.py` (sealed lines, forged price/unassigned rep rejection) + `phase3_regression_test.dart` |
| **F01** | `orders.payable_paise` + `MoneyEngine` shared by `CreditLimitHelper`, `TallyPaymentSyncService`, `TallyInvoicePdf`, `get_dashboard_summary` | `verify_phase3.py` + `phase3_regression_test.dart` (`₹100 @ 12% = ₹112.00`) |
| **F04** | `order_price_revisions` + `order_line_items` snapshots (`gst_rate_pct_snapshot`, `hsn_code_snapshot`, `unit_snapshot`, `variant_name_snapshot`) | `verify_phase3.py` (catalog MRP/GST change leaves accepted order unchanged) |
| **F05** | `compute_order_quote_internal` (`NUMERIC(20,8)`) + `MoneyEngine` (`BigInt` scaled paise) | `verify_phase3.py` + `phase3_regression_test.dart` (odd-paise 2+3=5 split, mixed slabs, round-off on/off) |
| **F06** | `compute_dealer_exposure_paise` + `CreditLimitHelper.checkLimit` | `verify_phase3.py` (`₹112 + ₹112 > ₹150` rejected across rep & portal) |
| **F07** | `SELECT ... FROM customers FOR UPDATE` in `submit_order_atomic` and `apply_discounts_atomic` | `verify_phase3.py` (2-connection `threading.Barrier` race allows 1 of 2 orders) |
| **F08** | `ApplyDiscountScreen` (`preview_order_quote` + `MoneyEngine`) | `verify_phase3.py` + `phase3_regression_test.dart` (stackable 10%+10% = `₹81.00` taxable) |
| **F09** | `apply_discounts_atomic` (`p_expected_revision`, full rollback on invalid line, credit recheck) | `verify_phase3.py` (stale revision conflict + invalid line rollback) |
| **F10** | `resolve_supply_tax_regime` + `customers.state_code` / `gst_registration_type` + `app_settings.seller_state_code` | `verify_phase3.py` (`LOCAL`, `INTERSTATE`, `UNREGISTERED` missing -> `AMBIGUOUS`, `CONFLICT` -> `AMBIGUOUS`) |
| **F13** | Server UTC `NOW()` + `app_settings.business_timezone` (`business_date`) + audit-only `client_created_at` | `030` `compute_order_quote_internal` + `submit_order_atomic` |
| **F14** | `discount_rate_history` `WHERE effective_from <= p_as_of ORDER BY effective_from DESC, created_at DESC, id DESC` | `verify_phase3.py` (future 50% rate ignored; active 10% rate used) |
| **A09** | `MoneyEngine.validatePackageQty` + server variant aggregation in `compute_order_quote_internal` | `verify_phase3.py` (split `6+7=13` on 12-pack rejected) + `phase3_regression_test.dart` |
| **O01** | `pg_advisory_xact_lock` + atomic header/lines/revision/audit insert + `Rep CartScreen` safe async disposal/customer-switch guard | `verify_phase3.py` + `phase3_regression_test.dart` |

---

## 3. Staged Rollout & Recovery Plan
1. **Staged Rollout**:
   - Deploy `030_phase3_pricing_orders_credit.sql` (backward-compatible defaults preserve existing rows and callers).
   - Run comparison reads (`preview_order_quote` vs legacy displays) on staging before enabling strict `p_require_known_tax` or retiring legacy clients.
   - Roll out updated Flutter clients using `MoneyEngine`, `p_expected_revision`, and `p_client_created_at`.
2. **Rollback / Recovery**:
   - If any parity, ownership, or credit discrepancy is detected, pause new order acceptance (`customer_self_order_enabled = FALSE`), preserve queued local drafts and `order_price_revisions`, and correct exposure via linked audit/adjustment entries—never delete historical orders or resend Tally vouchers automatically.

### Decisions Pending Accountant Approval
- Explicit treatment for legacy `UNKNOWN`/`UNREGISTERED` buyers without a `state_code` (`AMBIGUOUS` hold vs counter-sale local default).
- Tax rounding mode (`LINE_SUM` default vs invoice-level sum) if Tally company rounding differs on mixed-slab multi-line invoices.

---

## 4. Verification Results
- `python scripts/phase0/rehearse.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`001`–`032`, exit 0).
- `python scripts/phase1/verify_db_rls.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`ALL PHASE 1 POSTGRESQL RLS/GRANT/STORAGE CHECKS PASSED`, exit 0).
- `python scripts/phase2/verify_phase2.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`ALL PHASE 2 POSTGRESQL CHECKS PASSED`, exit 0).
- `python scripts/phase3/verify_phase3.py --pg-bin "C:\Program Files\PostgreSQL\18\bin"` — **Passed** (`ALL PHASE 3 POSTGRESQL CHECKS PASSED`, exit 0; includes all 6 ported independent review cases, Part A gate checks, 2-connection credit race, `compute_dealer_exposure_paise` caller checks, `guard_phase3_order_totals`, and `set_order_acceptance_paused`).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase3` — **9 passed, 0 failed** (exit 0; includes saved 12% vs 18% Tally XML test, `AMBIGUOUS` taxRegime hold, cart `gstRatePct`/`tallyUnit`/stable `localDraftId` persistence, and `A4` `TallyInvoicePdf.computeDisplayModel`).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json test/phase2` — **50 passed, 0 failed** (exit 0).
- `flutter analyze --no-pub --no-fatal-infos` — **Passed** (exit 0; 84 infos, 0 errors, 0 warnings).
- `flutter test --no-pub test/phase0_config_test.dart` — **6 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json` — **123 passed, 0 failed** (exit 0).
- `flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart` — **3 passed, 0 failed** (exit 0).
- `flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json` — **Passed** (exit 0, 65.3s).
- `flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json` — **Passed** (exit 0, 35.1s).
- `git diff --check` — **Passed** (exit 0).
