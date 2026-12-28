# Phase 7 — Payments, stock and corrections

Migration [038](supabase/migrations/038_receipts_and_fulfilment.sql) depends on the originals in [Phase 6](PHASE_6.md). This is a local implementation. Keep automatic settlement off until the isolated-company checks below are complete.

## What staff can do

| Finding | Behavior |
| --- | --- |
| B01 | **Preview Payments** compares pending bills with recorded balances, including previously paid orders. Missing bills and unlinked legacy invoices are unknown. Even zero balances cannot settle a sale. |
| T01 | **Review Tally allocations** stages a source report. Applying it requires an active accountant or administrator and an explicit verification reason. The database validates the company, invoice fiscal year, voucher type and GUID, party, ledger GUID, full bill reference, order ID and allocation evidence. |
| T03 | Signed events update the balance in integer paise. Reversals reference a receipt on the same order. Duplicate reports and identical allocations cannot post twice. An edited allocation requires a reversal and a new identity. |
| T04 | **Record receipt** and **Reverse receipt** apply to standalone originals. **Log provisional receipt** on a Tally invoice requires the external allocation ID. The entry changes no balance until the matching report is reviewed. |
| O08 | Accept the order with a warning. Availability is never guaranteed. The checkout receipt and order detail flag insufficient or unknown stock. |
| O09 | Before issuance, **Reject order** or **Cancel order** preserves the order and releases commitments. After issuance, **Record dispatch** preserves the invoice. Use a reviewed external credit note for a Tally return, or **Record credit note** for standalone. Corrections reduce exposure and dashboard revenue without rewriting the original PDF. |

The manual report workflow trusts the authorized reviewer to check external evidence. A reason is required, but the database does not require a separate reviewer from the staff member who staged the run. The app does not create external receipts, returns or stock movements. Legacy invoices without a verified job or with pre-existing unlinked payments require accounting reconciliation.

## Receipt import

From Tally Sync or a confirmed Tally order, choose **Review Tally allocations**. Paste a JSON report or reopen a staged run by ID. Verify each row against source vouchers before applying. The following example is synthetic.

```json
{
  "company": "Sandbox Co",
  "fiscal_year": 2026,
  "revision": "close-2026-07-01-v1",
  "coverage": "2026-07-01, all receipt allocations for FY 2026 bills",
  "complete": true,
  "rows": [
    {
      "order_id": "66666666-6666-6666-6666-666666666666",
      "voucher_type": "Sales",
      "voucher_guid": "guid-1",
      "party": "Dealer 1",
      "ledger_guid": "guid-c1",
      "bill": "ORD-66666666-6666-6666-6666-666666666666",
      "transaction_id": "receipt-guid-1",
      "allocation_id": "receipt-guid-1-line-1",
      "kind": "RECEIPT",
      "paise": 100
    }
  ]
}
```

Use the starting year of the original invoice's April–March fiscal year. Split cross-period reports by that year. Each source transaction can allocate to several invoices, with one consolidated allocation per original. Use a positive integer for a receipt or credit note (`CREDIT`). For a reversal, supply a new transaction and allocation ID, `"kind": "REVERSAL"`, negative paise and `"reverses"` containing the original receipt allocation ID. Stay within the unreversed receipt and remaining invoice balance. Overpayments, refunds on fully settled sales and ambiguous links require separate accounting review.

A rejected batch changes no balances. Keep its original revision and stage corrected evidence under a fresh revision. Never create a new ID merely to retry the same transaction.

## Stock policy

The local freshness limit is 24 hours. No verified source time, future dates, stale or out-of-order reports, identity or unit mismatches, and missing conversions produce unknown stock. A compatible export can provide an ISO 8601 timestamp with a time zone in the optional `SOURCEOBSERVEDAT` field. Standard exports without that metadata remain unknown. Import time cannot substitute for observation time.

The database serializes decisions by variant and deducts existing local commitments when evaluating a new line. Posted or dispatched movements without a verified link produce an uncertainty warning. After dispatch and refresh, use **Verify stock movement** only after checking all lines against the sale in Tally. Enter the original voucher GUID. A fresh observation after dispatch must match the company, unit and original item GUID. Once linked, that commitment is no longer deducted from refreshed stock. Standalone dispatches without external movement evidence stay unverified.

## Verification and release

The Phase 6 harness creates both invoice modes and runs [Phase 7 checks](scripts/phase7/checks.py) on the same disposable PostgreSQL cluster. The [Flutter tests](jay_polymers_app/test/phase7/settlement_test.dart) cover comparison, decimal parsing, warnings and staff actions.

```powershell
python scripts/phase6/verify_phase6.py --pg-bin <postgres-bin>
Set-Location jay_polymers_app
flutter test --no-pub --dart-define-from-file=config/test.example.json
flutter analyze --no-pub --no-fatal-infos
```

Before release, repeat with the pinned SDK and an isolated company. Compare the sales voucher, bill, ₹1 partial receipt, final paise, reversal, corrected receipt and credit note with the ledger and printed documents. Repeat the export and check balances, exposure and counts. Verify the stock source timestamp, last-unit race, cancellation, dispatch and refresh against the actual connector. Retain redacted accounting evidence. If discrepancies arise, stop applying reports and preserve staged evidence and originals.
