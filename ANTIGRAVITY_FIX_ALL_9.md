# Fix the nine counter billing and bulk-copy review findings in one execution

Act as the implementation and verification engineer in the open Jay Polymers OMS repository. Implement ALL nine fixes below in this session. Start with the current working tree, including the uncommitted counter billing and bulk-copy implementation. Do not stop at a plan, after one feature, or after the first green test run. Finish the code, migrations, regression tests, debugging, independent verification and rollout notes. Do not commit, push, deploy, issue a real invoice or change production data. I will review before pushing.

## Working agreement

- Run git status --short and inspect staged, unstaged and untracked files. Preserve all existing edits, including the untracked implementations and migrations. Do not reset, clean, stash, discard or regenerate unrelated files. Follow project instructions and CI. Keep changes focused. Avoid modifying generated files by hand or introducing a parallel billing implementation.
- Read ANTIGRAVITY_BOTH_FEATURES.md as the original feature specification if present. This prompt governs the corrections. Inspect the actual implementations, including later SQL replacements, grants, triggers and all callers. Work from the repository root for Supabase and Python, and jay_polymers_app for Flutter.
- Check the baseline before editing. The earlier review observed 294 Flutter tests, 3 isolated checks and 6 configuration checks passing. Existing tests did not prove all nine cases. Add failing regression tests or a reproducible demonstration before each fix, then prove the corrected behavior. Do not inflate counts, delete assertions, skip cases, weaken access controls or change expected financial results just to get green tests.
- Treat 049_counter_billing.sql and 050_admin_bulk_copy.sql as potentially applied. Add forward-only migration 051 or the next available number. Do not edit historical migrations. Ensure a clean installation, upgrade from 048, and upgrade from 050 with existing records all work. Preflight existing conflicts and report affected IDs safely. Never silently merge, delete, relink or archive customer or product data to make a constraint pass.
- Use disposable local PostgreSQL, synthetic users and orders, the repository test configuration and fake Tally transport by default. Do not use production.json, real customer accounts or live cloud data. No live Tally imports, pushes, master creation, payments or voucher posting in this task. For real Tally, supply a distinct manual sandbox acceptance procedure. If an isolated environment is unavailable, finish all independent checks and list the exact missing evidence.
- Preserve active-role checks, dealer scope, RLS, server-side pricing, operation IDs, revision locks, audit history, credit policy, chit requirements, offline recovery and existing Tally company, route and worker-mode safeguards. All new privileged RPCs need explicit authenticated authorization, fixed safe search paths, restricted grants and no direct client table-write workaround. Scope every UPDATE/DELETE appropriately, including trigger bodies. Retain migration 048's safe-update fix. Use stable lock ordering to prevent races and deadlocks.

## Implementation map

Trace these areas first. Paths below are relative to jay_polymers_app/lib unless otherwise noted.

- features/accountant/screens/counter_billing_screen.dart, features/accountant/providers/counter_draft_store.dart, core/supabase/counter_commands.dart, core/supabase/order_submission_service.dart and features/accountant/screens/generate_invoice_screen.dart.
- features/admin/screens/tally_sync_screen.dart, variant_list_screen.dart, bulk_copy_screen.dart, shared/widgets/catalog_helpers.dart and core/supabase/catalog_copy_commands.dart.
- core/tally/tally_gateway.dart, tally_client.dart, tally_master_matcher.dart, stock_auto_match.dart, tally_stock_observations.dart, invoice_readback.dart and core/supabase/billing_commands.dart.
- Trace migrations 027, 034, 037–044 and 046–050, specifically map_customer_tally_ledger, approve_checkout, check_accepted_quote, submit_order_with_quote, submit_counter_order, record_counter_ledger_progress, create_counter_customer, match_tally_stock_batch, map_variant_tally_stock_item, preview_copy_variants and commit_copy_variants. Verify effective signatures before changing them.
- Extend scripts/phase10/verify_counter_and_copy.py, feature tests and other relevant suites. If local review probes exist, inspect them for useful cases. Keep permanent regression tests independent of .phase0-local, machine-specific paths and credentials.

## Fix 1 — Enforce exclusive customer-to-Tally ledger ownership

Evidence: an accountant could call map_customer_tally_ledger for another customer using an already-owned ledger GUID. Two customers then shared the same debtor in a disposable database. The create-customer path alone does not prevent this.

- Establish one authoritative, company-scoped mapping invariant across manual mapping, automatic matching, counter creation, Tally-only import, reconnect, reactivation, unlink/relink and every other write path. Use stable verified company identity and ledger GUID. Do not invent a company association for historical data or rely only on the current company name. If the current schema is single-company, explicitly handle configuration changes and legacy links safely.
- Reject an identity owned by another customer, conflicting normalized ledger names, blank identity where verification is required, and mismatched configuration versions. An empty GUID must never bypass ownership or preserve an unrelated old GUID during a rename. Reapplying the same verified association must be idempotent.
- Make the invariant race-safe in PostgreSQL with appropriate uniqueness and/or transactional locking shared by every writer, including previously unlinked rows. Keep historical links and frozen invoices intact. Provide a read-only conflict report and a safe operator resolution path for pre-existing duplicates. Do not pick the first owner automatically.
- Test same customer replay, two customers racing for one GUID, conflicting name and GUID, archived or disabled owners, wrong company, stale version, old clients and role denial. Only one valid owner may remain. Verify the original owner is unchanged.

## Fix 2 — Stop linking customers by name when identities disagree

Evidence: _openTallyDebtorSearch can fall back to a matching ledger name after different GUIDs. _createDebtorInTally can link an existing same-name record after checking only the name and presence of a GUID.

- Introduce or reuse one identity resolver for these paths. Perform exact server-backed identity lookup independent of paginated display search, which is currently limited. A verified company/GUID match is primary. Conflicting GUIDs, incompatible GSTINs, multiple candidates, a disabled buyer, a non-bill-wise debtor or missing required evidence must block automatic selection, linking and posting. Preserve valid unregistered buyers without fabricating a GSTIN.
- Use names, phone or partial search only to find candidates. For legacy uncertain rows require explicit review against verified evidence. A same-name match must not silently attach the selected ledger. Clearly distinguish app-only, already-linked, Tally-only and conflict cases. A renamed ledger with the same verified GUID must not create another customer. Preserve buyer, address and registration details when creating a genuinely new debtor.
- Test same name/different GUID, conflicting GSTIN, exact GUID outside the first search page, renamed matching GUID, two companies, cancelled buyer switch and a non-bill-wise ledger. Assert no unintended customer, ledger or voucher writes.

## Fix 3 — Make ledger creation a durable exclusive operation

Evidence: repeated PENDING_CREATE requests were both accepted. The progress RPC accepted VERIFIED for an unrelated company. A client-controlled status overwrite is not an exclusive claim.

- Replace the read-then-unconditional-upsert flow with an atomic server claim bound to buyer, actor, stable company/route, configuration version, proposed identity and durable operation ID. Persist the operation before external work. Return a unique single-use send authorization only to the winning request. Check the active accountant, customer state, verified route and allowed state transition on every action. Prevent direct calls to obsolete progress endpoints from bypassing the new rules.
- Distinguish unsent claims from sends that may have crossed the network boundary. Concurrent callers or a double tap must not send a second request. A timeout, disconnect, lost reply, crash after send or unreadable readback must enter recovery, not ordinary retry. Do not grant another send merely because a timer expired. First use exact readback and reconcile. Any uncertain or contradictory outcome remains blocked for review.
- Mark VERIFIED only when the original operation's verified company and bill-wise ledger readback match and ownership is safely persisted. Record the link and verified status atomically. Reject forged status changes, stale tokens, actor substitution and wrong-company progress. Keep unrelated historical records intact. Never turn an existing confirmed link back into pending.
- Add real concurrent-session SQL tests plus fake-transport send counts for simultaneous creation, lost response, restart, wrong company, invalid transitions, failed readback, identical retries, and two staff members trying to create the same debtor. Assert one external create at most and one final link.

## Fix 4 — Require confirmed checkout approval for every new counter order

Evidence: submit_counter_order accepted a new draft without approve_checkout. Its current test submits directly and can pass despite missing approval.

- Make the server require a valid, fresh approval bound to the authenticated actor, counter workflow, draft identity, buyer, canonical products/quantities and current server quote fingerprint. Bind relevant price, tax, unit, discount and product revision data even when totals happen to match. Never trust totals or approval flags supplied by Flutter.
- Validate approval and consume it inside the same transaction as the accepted revision and order. Lock the relevant records and use existing canonical pricing, credit, inventory and quote infrastructure. Preserve compatibility for existing rep/customer workflows. Prevent a counter order from being marked or created via an alternate unguarded RPC. Preserve the actual accountant as actor and COUNTER origin.
- Resolve authenticated replay of an already committed identical request BEFORE requiring an already-consumed approval. Return the original order for identical retries. Reject changed payload, buyer, actor or channel reuse. New requests with absent, forged, expired or stale approvals must leave no partial order, price revision, stock commitment or invoice.
- Update positive tests to perform a real preview and approval. Preserve an explicit negative direct-submit test. Cover same-total substitutions, stale prices, missing approval, lost success response and two real concurrent submissions. Prove one order and one accepted revision.

## Fix 5 — Protect Tally before pushing copied stock items

Evidence: _pushMissingVariants attempts upsertStockItem before checking whether a copied variant's identity already exists. Rejecting the database mapping afterward is too late.

- Before any external stock create, verify the configured company, capability, current authoritative stock masters, active and reserved mappings, normalized names, GUID, units, HSN and duplicate-name counts across the full catalog. Use the same rules wherever a stock item can be created. Recheck after approval and guard concurrent requests. Handle partial master exports and configuration changes by blocking the write.
- If one safe existing identity is available, offer the verified link without sending an import. If ambiguous, shared, incompatible or missing reliable evidence, skip it and show the reason. Never send an automatic create using the copied source's name when the name is already taken. Do not automatically push unlinked copies. Show a review and explicit confirmation for genuine new stock masters. Allow distinct approved Tally names for identical app display names under different brands.
- Preserve independent SKUs, GUIDs, stock observations and balances across brands. Show brand, series, SKU, unit and Tally identity during selection. Do not overwrite an existing verified link. Handle uncertain master sends by readback instead of blind resend. Confirm the bulk action does not accidentally process hidden items outside its stated scope.
- Test fake request counts. Duplicate, ambiguous, mismatched and copied same-name cases must send ZERO stock-create requests. Confirm one safe new master creates once and recovers after a lost reply. Two intentionally mapped brands must remain separate in posting and stock refresh.

## Fix 6 — Recover checkout and allow safe buyer switching

Evidence: approve for buyer A, fail the subsequent submit, then select B using the same draft. The server returns Conflicting checkout dealer. Late asynchronous responses can also overwrite the currently displayed draft.

- Before changing buyers, distinguish a definitively unsubmitted draft from an uncertain submit and an already-linked order. For an approved but unsubmitted draft, invalidate only that actor's unconsumed approval safely or create a fresh draft ID for B after confirming the disposition of A. Preserve intended cart quantities only with explicit confirmation. Never reassign A's submitted order to B.
- For unknown results, look up the original order by the original authenticated request identity and reconcile before allowing a new submission. If it already exists, resume it. Preserve idempotency across restarts and edits. Clear buyer-specific notes, delivery and payment details, quote, discounts, tax, ledger progress and balances. Fetch a new quote and require explicit approval for B.
- Serialize local draft edits or use revision-aware saves. Bind asynchronous searches, links, quotes, receipts and navigation to user, draft, buyer and revision. Disable conflicting actions during critical writes. A late success must update its originating draft only. Do not lose a new draft or erase pending edits if storage fails. Remove completed items from active drafts while keeping a safe link to the submitted order.
- Test A approval then failed submit then B success, A timeout with an existing order, delayed quote after switching, logout mid-flight, overlapping saves, two restarts, edits during submission and reprint without another order or voucher.

## Fix 7 — Display truthful stock and fulfilment warnings

Evidence: the counter flow fetches stock_qty but does not present usable availability or propagate the returned stock_notice.

- Use the existing stock observation and commitment rules. Show product identity, requested quantity, unit and availability on search results, bill lines and final review. Display shortage, stale or unknown evidence, missing mapping and unit mismatch distinctly. A default zero, an unverified balance or a client refresh timestamp must never be treated as verified availability. Keep genuine negative stock visible and signed.
- Carry the server receipt's SHORT or UNKNOWN warning into the result and order details. Ensure immediate navigation does not conceal it. Preserve existing policy on warnings versus hard blocks. Do not change credit, stock deduction, reservation, dispatch or settlement rules. Repeated refreshes cannot double-deduct.
- Make Match This Order actually restrict writes to the current draft or submitted order's variant IDs. Check identity conflicts across the full catalog before narrowing the write set. Return to the same buyer and draft, reload links and revalidate the quote. Do not run global Auto-Match from the counter.
- Test fresh adequate stock, competing orders for the last units, zero, negative, stale and missing evidence, partial mappings, offline draft, server warning after quote, dispatch and refresh. Assert warnings are visible in widget tests.

## Fix 8 — Select only the intended product set

Evidence: VariantListScreen currently selects variantsList even when rendering a filtered subset.

- Provide clear Select visible, Select all filtered results, and Clear selection behavior. Apply the exact current brand, source series, active eligibility, filter and paging logic. Never silently select the entire series during filtered selection. Use stable IDs and deduplicate them. Preserve deliberate selection across pages. Show total selected, matching selected and hidden selected counts. Explicitly confirm inclusion of previously selected hidden products or let the admin exclude them. Never silently include hidden items.
- Revalidate source scope before preview and server commit. Do not silently truncate to the first API page or the current 500-row RPC limit. Enforce the real limit with a clear message before preview, or implement a tested atomic larger-operation strategy. Respect existing bulk-edit and archive behavior. No destructive operation may accidentally apply to hidden items.
- Test a 120-item series with 7 matches. Select all filtered must choose exactly 7. Also cover zero results, changed filter, multi-page selection, stale/archived rows, mixed hidden selection, duplicates, limit and limit+1. Verify the exact committed IDs.

## Fix 9 — Bind bulk-copy confirmation to an immutable server preview

Evidence: the Flutter preview stores a response after awaiting a request. The commit builds a new request from current controls. A catalog revision alone cannot prove the item list, prices or destination are what the admin reviewed.

- Freeze a canonical request when preview begins. Bind a server-issued preview token or stored record to the actor, source versions, target brand and series, catalog revision, selected and skipped IDs, SKU, price, image decisions, conflict acknowledgements and all other material inputs. Use the same canonicalization in preview, fingerprint and commit.
- Guard UI state with a generation ID. Ignore stale or out-of-order responses. Disable conflicting edits while committing. During preview either lock controls or invalidate the pending request on every edit. Any change to price, destination, SKU, filter-derived selection, skip or image choice requires a new preview. Show exact create/skip/conflict totals. Same-name/unit destination warnings require explicit acknowledgement or skip.
- Commit only the reviewed immutable request. Validate binding, role and current versions on the server. Reject missing, expired, reused-by-another-actor or altered previews, even if the catalog revision has not changed. Restrict obsolete callable signatures so they cannot bypass enforcement. Resolve a committed operation replay before rejecting a stale preview. Persist the operation identity through a lost reply or restart. Never duplicate copies.
- Test a delayed preview A followed by edits and preview B, direct preview-A/commit-B attempts, concurrent commits, changed source price, archived target, rejected child spec, expired preview and lost reply. Verify atomic rollback, audit records and cache refresh. Verify +10% on Rs 100 becomes 110 and changing to +20% becomes 120, not 132.

## Required integrated proof before finishing

1. Using an isolated database and a fake Tally transport, copy a Brand A product priced Rs 100 into Brand B at Rs 120, with the same display name and different SKU. Prove specs, GST, unit and packaging were preserved. Prove the source and historical lines did not change. The copy must have no inherited Tally link, stock observation, discount history or approval. Verify distinct verified stock identities in both brands.
2. Create one approved counter order with one unit of each at 18% GST, no discounts and round-off disabled. Assert taxable Rs 220, CGST Rs 19.80, SGST Rs 19.80 and payable Rs 259.60. Verify both individual lines and stock identities in the saved order, actual generated voucher XML, parsed Tally readback, immutable invoice snapshot and rendered PDF. Exercise actual app code. Do not substitute hand-written passing XML for the outgoing payload. Capture the number of outbound writes. Continue past CLAIMED to verified PDF publication and reprint using isolated storage or a controlled fake. Clearly identify any boundary that cannot be exercised.
3. Exercise lost response after a successful voucher send and rapid duplicate taps. Verify one original order, one invoice job, one voucher and one bill allocation. PDF failure must resume publication only. Never resend an uncertain sale. Keep original reference, amount, GST, voucher number and date identical on reprint.
4. Test two Rs 118 sales with Rs 30 and Rs 20 receipts against the first, zero opening and no other movements. At second issuance verify opening 0, debit 236, credit 50, closing 186 Dr, second invoice payable 118. The first PDF remains unchanged. Keep automatic settlement disabled. Preserve standalone manual balances and no-Tally behavior.
5. Test existing rep and customer checkout, dealer switching, offline queue, cart restart, recovery, payment review, dispatch, normal accountant billing, discount and chit paths, role separation, older invoice jobs and published catalog search. Test Windows keyboard use and narrow Android layouts. Include actual screen interaction tests for the corrected workflows.
6. Preserve zero-credit policy on new buyers. When credit enforcement blocks a walk-in, explain the authorized next step without silently marking a bill paid, disabling limits or assigning unlimited credit. Treat any new cash-sale policy as a separate business decision.

## Verification and delivery

Use the project SDK pin and CI-compatible commands. Run these from jay_polymers_app and capture exit codes:

    flutter pub get --enforce-lockfile
    flutter analyze --no-pub --no-fatal-infos
    flutter test --no-pub test/phase0_config_test.dart
    flutter test --no-pub --dart-define-from-file=config/test.example.json
    flutter test --no-pub --dart-define-from-file=config/test.example.json tool/phase0/isolated_test.dart
    flutter build windows --debug --no-pub --dart-define-from-file=config/test.example.json
    flutter build apk --debug --no-pub --dart-define-from-file=config/test.example.json

From the repository root run the appropriate installed PostgreSQL binaries and project scripts. Example for this workstation:

    python -X utf8 scripts/phase10/verify_counter_and_copy.py --pg-bin "C:/Program Files/PostgreSQL/18/bin"
    python -X utf8 scripts/phase6/verify_phase6.py --pg-bin "C:/Program Files/PostgreSQL/18/bin"
    git diff --check
    git status --short

Check that the migration harness actually applies every new migration and exercises both fresh install and upgrades. Run existing tooling tests, affected Edge Function checks and new SQL race and failure cases. If the environment lacks Supabase safeupdate, explicitly test for unscoped writes in affected functions and flag the remaining staging check. Review all untracked files because git diff alone excludes them. Inspect for secrets, generated artifacts and production data. Do not stage or include prompt files, local probes, build outputs or confidential fixtures in the proposed commit.

Fix each failure caused by these changes and rerun the final suites after the last code change. Do not stop at green unit tests or a successful order reservation. Distinguish a genuine deployment dependency from an implementation defect. If an external dependency is unavailable, complete all other work and report the precise blocker without fabricating a pass.

Provide one concise final report containing:
- A nine-row table with finding, root cause, files changed, regression test, actual result and remaining risk.
- The combined two-brand test evidence, including the last verified invoice state and actual voucher/master send counts.
- Exact commands, exit codes, counts, build results and skipped or blocked checks. Separate automated local, mocked Tally, live Tally, staging and physical-device evidence.
- Migration numbers and order, compatibility notes and a staging checklist for Atharva including preflight duplicate resolution, grants, PostgREST and safe-update checks. Include backout steps preserving all orders, confirmed links, stock history, invoices and audit records.
- A short solo test checklist for Jay using a disposable Tally company and staging build. Include wrong-company, conflict and retry scenarios and the expected figures above.
- A proposed file list for GitHub and separate recommendations for feature-branch review, merging and production deployment. Do not authorize a release solely from local tests.

Begin now and finish the entire correction pass in this session. Leave the changes in the working tree for independent review.
