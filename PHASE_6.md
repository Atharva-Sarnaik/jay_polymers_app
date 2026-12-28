# Phase 6 — Invoice issuance and recovery

Local implementation and test record for migration 037. The [release checks](REMEDIATION_TRACKER.md#phase-6) still require an isolated Tally company, a deployed test environment and accounting review.

## Operating the workflow

Deploy the migration, both Edge Functions and Flutter build together during an issuance pause. Retire older posting clients before resuming. Back up the database and private invoice objects first. Inspect `invoice_legacy_review` for unresolved historical records. An operator must reconcile those with accounting before any replacement is considered.

| Findings | Behavior |
| --- | --- |
| B05, B10 | One job per order. A two-minute claim can be replaced before send. The database records send intent before HTTP. After that point, repeated actions can only read back the original or publish its document. |
| B07, B08, T02 | Use ORD- followed by the full uppercase order UUID. The buyer ledger must support bill-wise accounting. Verify the actual number, GUID, MasterID, business date, party, company, type, items, sales allocations, taxes, total and new bill allocation. Payment preview uses the confirmed bill reference. |
| B11 | A frozen order cannot be reopened or repriced. Older issuance procedures lose execution privileges. Reprint downloads the stored object. |
| F02, F11 | Both issuers render the frozen data with one Flutter renderer. The publication function stores the original without overwriting and records its SHA-256. Use **Check voucher against Tally** on a finalized Tally order to detect a discrepancy. This check is manual. |
| F12 | Standalone numbering keeps the configured prefix, calendar year and existing sequence. Digits grow beyond five. Numbers are unique within the stored issuer, company, financial year and series or voucher type. |
| F15 | The invoice shows series and SKU, falling back to the full variant ID when SKU is absent. It embeds Noto Sans, Devanagari and Gujarati fonts. The license is in the assets directory. |
| A08 | Seller contacts and terms are printed. Standalone uses the saved prefix. The GST default applies to new variants without an explicit slab. Customer order detail respects the discount visibility setting. Auto-approval is disabled because registration creates pending memberships subject to review. |

Tally posting requires the enabled direct route. The Phase 5 worker remains read-only. A blocked route never falls back to direct access. Voucher evidence and rendered bytes originate on the authorized accounting client. The server checks the reported fields and stored file integrity. It cannot independently attest to the external Tally response or the visual content of a client-supplied PDF.

## Local verification

Run from the repository root with PostgreSQL binaries in the indicated directory.

```powershell
python scripts/phase6/verify_phase6.py --pg-bin <postgres-bin>
deno check supabase/functions/generate-chit/index.ts supabase/functions/generate-invoice/index.ts
deno test --allow-env scripts/phase6/publish_test.ts
Set-Location jay_polymers_app
flutter test --no-pub --dart-define-from-file=config/test.example.json
```

The database test uses a temporary cluster, synthetic users and storage stubs. It races four connections across an admin and an accountant, expires a claim, rejects another send, checks conflicting voucher data, replays publication and verifies standalone numbering through 100002. The Edge test mocks storage and RPC responses. Flutter tests use synthetic XML and a lost-response simulation. With `JP_INVOICE_SAMPLE_DIR` set to a writable directory the PDF test exports both layouts. The local run used Flutter 3.44.2. Repeat with the repository pin before release.

## Release gates

1. Use a spare test company and a test database. Verify the configured company returns full reference, company identity, cancellation status, inventory and bill allocations in its XML export. Missing fields must hold the job for review.
2. Race two accountants on the same order. Interrupt after Tally accepts the sale, replace the client and recover the next day. Verify exactly one voucher and one bill in Tally. Compare partial and full receipts against that bill.
3. Change the catalog after confirmation. Interrupt upload and printing separately, then compare the original number, bytes, date and money. Check long and local-language text on physical output. Verify legacy placeholders and external edits never cause another Create.
4. Exercise registration, customer visibility, GST defaults and seller settings with actual buyer and staff sessions. Review any remaining accounting exceptions before rollout.

If a send outcome is unknown, stop further sends, preserve jobs, event evidence and originals, and reconcile in the target company. Missing lookup results never authorize a replacement. Corrections and reversals require a separate accounting process.
