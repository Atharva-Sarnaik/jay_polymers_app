# Manual release checklist for Phases 6–8

Use an isolated Tally company, a staging Supabase project and spare client devices. Record the app build, applied migration versions, Tally company, business date and the person who verified each item. Attach redacted screenshots, XML or tally counts to the handoff.

## Local checks already completed

Flutter 3.50.4 with Dart 3.14.4 passed the locked dependency install, 197 app tests, three isolated smoke tests and analysis with zero errors or warnings. PostgreSQL passed the restore and Phase 6–8 checks through migration 039. The Deno type checks and PDF publication retry test passed. The restored fixture retained invoice SAFE-1 and its original total. Both invoice layouts passed a three-page sample check with 40 lines and embedded Devanagari text. The dry run reproduced the report for all 21 CSVs. The Android debug APK built with JDK 17 and passed package and signature verification as the isolated `com.jaypolymers.jay_polymers_app.local` app, version code 3. The local Windows build requires a Visual Studio C++ toolchain, which this machine lacks.

## Your mate — prepare the release environment

- [ ] Keep the verified Flutter and Dart pins in CI. Run the release builds and retain the exact build identifiers. Use JDK 17 for the Android build, as CI does. Use a Windows runner with the Visual Studio C++ toolchain for the native Windows build.
- [ ] Restore a recent backup into staging. Apply migrations 037, 038 and 039, deploy both invoice and chit functions, and install the matching client build. Keep older posting clients out of the issuance trial. Confirm existing orders, original PDFs and authorized access survive the upgrade.
- [ ] Smoke-test the installed Windows and Android clients with accountant, admin and buyer sessions. Use a spare device to verify the upgrade from the client build in use. Verify that the local debug APK and test-company settings cannot route to the live environment.
- [ ] Confirm the target Tally build returns full reference, voucher and ledger GUIDs, actual number and date, cancellation status, line amounts and bill allocations in the configured XML exports. Verify the bill-wise buyer setup and that the configured posting route targets the isolated company.
- [ ] Check the authorized account directory for obsolete sample logins and confirm they are disabled or removed. Keep any credentials out of the handoff.

## You and accounting — Phase 6 invoice issuance

- [ ] Open one order on two accountant sessions. Issue it simultaneously and repeat the action. Count exactly one original voucher and one bill allocation in Tally. Match the party, voucher number, date, inventory, GST, rounding and total to the app.
- [ ] Interrupt the connection after Tally accepts the voucher. Recover the next business day on a restarted client. Confirm the original date and voucher survive. A missing, ambiguous or mismatched lookup must hold for accounting review.
- [ ] Interrupt PDF upload, then retry printing after a printer failure. Confirm that the app retrieves the original file and the voucher count stays at one. Physically inspect a multipage invoice with a long product name, fractional rate and a local-language address. Compare a standalone invoice with an equivalent Tally invoice.
- [ ] Review legacy placeholders and unresolved attempts. Check that an external edit or cancellation raises a discrepancy and that the original PDF remains available. Verify seller details, footer, GST defaults, standalone prefix, registration approval and buyer discount visibility using the actual staff and buyer sessions.

## You and the warehouse lead — Phase 7 payments and stock

- [ ] Compare a ₹1 partial receipt, one-paise residual, final settlement, reversal, corrected receipt and credit note with the original Tally bill. Reimport the same report and verify paid amount, outstanding balance, dashboard revenue and dealer credit exposure stay consistent.
- [ ] Check an empty, incomplete and wrong-company report. Confirm that missing bills remain unknown and that a provisional manual receipt changes balances only after its verified counterpart is applied. Keep automatic settlement disabled while receipt evidence still requires manual review.
- [ ] Submit two orders for the last units. Confirm both can be accepted and the shortage warning appears on the order that exceeds observed stock. Check stale and unknown observations, rejection and cancellation, dispatch, then refresh and link the observed external movement. Confirm that the local commitment clears once. If the source cannot provide an observation timestamp, confirm that availability stays unknown.

## You and the catalog owner — Phase 8 catalog publication

- [ ] Approve one source price for the Kisan 90×75 mm threaded reducer tee. The source lists ₹207.50 and ₹281.50. Resolve generic brands, blank series, missing SKUs and units, and zero prices with the supplier or catalog owner. Keep supporting records for intentionally free items.
- [ ] Import a reviewed file in staging. Verify source brands, products, package quantities, tax and an existing SKU rename in the preview. Publish once, reimport, and confirm there are zero additional product changes and the original SKU IDs, Tally links and order lines remain.
- [ ] Confirm the bulk pricing preview count against the staging catalog, change the catalog while a preview is open and verify stale publication is rejected. Search for a shared product name across brands and verify a result on the next page.
- [ ] Archive one sold SKU and one unsold SKU. Confirm both are unavailable for fresh orders and the sold SKU's earlier order line, pricing history and issued PDF remain accessible to authorized users.

## Final sign-off

- [ ] Accounting, warehouse and catalog owners approve their evidence. Resolve open discrepancies before enabling their corresponding workflows for customers.
- [ ] Record the production rollout owner, the backup identifier and who can pause invoice issuance or receipt application. Carry unresolved legacy items into the handoff with an owner.
