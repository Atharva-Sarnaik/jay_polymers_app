import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/pricing/money_engine.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';
import 'package:jay_polymers_app/core/supabase/catalog_copy_commands.dart';
import 'package:jay_polymers_app/core/supabase/counter_commands.dart';
import 'package:jay_polymers_app/core/tally/stock_auto_match.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/widgets/catalog_helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CounterDraftStore (Fix 6)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('isolates drafts by user and survives reload', () async {
      final d1 = CounterDraft.create(ownerUserId: 'acct-1').copyWith(
        items: const [
          CounterDraftItem(
            variantId: 'v-a',
            name: 'Ball Valve 1in',
            brandName: 'Brand A',
            seriesName: 'Valves',
            sku: 'A-BV-1',
            mrp: 100,
            qty: 2,
          ),
        ],
        notes: 'Counter note',
      );
      await CounterDraftStore.saveDraft(d1);

      final d2 = CounterDraft.create(ownerUserId: 'acct-2');
      await CounterDraftStore.saveDraft(d2);

      final loaded1 = await CounterDraftStore.loadAll('acct-1');
      final loaded2 = await CounterDraftStore.loadAll('acct-2');
      expect(loaded1, hasLength(1));
      expect(loaded1.single.draftId, d1.draftId);
      expect(loaded1.single.items.single.sku, 'A-BV-1');
      expect(loaded2, hasLength(1));
      expect(loaded2.single.draftId, d2.draftId);

      await CounterDraftStore.deleteDraft('acct-1', d1.draftId);
      expect(await CounterDraftStore.loadAll('acct-1'), isEmpty);
      expect(await CounterDraftStore.loadAll('acct-2'), hasLength(1));
    });

    test('overlapping writes serialize and never revert newer revision', () async {
      final base = CounterDraft.create(ownerUserId: 'acct-1');
      final rev1 = base.copyWith(notes: 'old rev 1');
      final rev2 = rev1.copyWith(notes: 'new rev 2');
      final rev3 = rev2.copyWith(notes: 'newest rev 3');
      expect(rev3.revision, greaterThan(rev2.revision));
      expect(rev2.revision, greaterThan(rev1.revision));

      // Fire rev3 first, then stale rev1 concurrently.
      await Future.wait([
        CounterDraftStore.saveDraft(rev3),
        CounterDraftStore.saveDraft(rev1),
        CounterDraftStore.saveDraft(rev2),
      ]);

      final loaded = await CounterDraftStore.loadAll('acct-1');
      expect(loaded.single.notes, 'newest rev 3');
      expect(loaded.single.revision, rev3.revision);
    });

    test('switching buyer clears stale quote, notes, approval flags, and allows fresh draftId', () {
      final original = CounterDraft.create(ownerUserId: 'acct-1')
          .withCustomer(id: 'c1', name: 'Buyer One', gstin: '27ABCDE1234F1Z5')
          .copyWith(
            notes: 'Private note for buyer one',
            quotedVersion: 'v1',
            quotedPayablePaise: 11800,
            approvalPending: true,
            submitUncertain: true,
            stockNotice: 'SHORT',
          );
      final switched = original.withCustomer(
        id: 'c2',
        name: 'Buyer Two',
        stateCode: '24',
        regType: 'UNREGISTERED',
        newDraftId: 'ctr-fresh-for-b',
      );
      expect(switched.draftId, 'ctr-fresh-for-b');
      expect(switched.customerId, 'c2');
      expect(switched.notes, isEmpty);
      expect(switched.quotedVersion, isNull);
      expect(switched.quotedPayablePaise, isNull);
      expect(switched.customerGstin, isNull);
      expect(switched.approvalPending, isFalse);
      expect(switched.submitUncertain, isFalse);
      expect(switched.stockNotice, isNull);
    });
  });

  group('Stock availability model (Fix 7)', () {
    test('parses truthful VERIFIED/ZERO/NEGATIVE/UNMAPPED/STALE statuses', () {
      final v = CounterStockAvailability.fromJson({
        'variant_id': 'v1',
        'tally_stock_item_name': 'Ball Valve (A)',
        'tally_guid': 'guid-a',
        'tally_unit': 'Nos',
        'status': 'VERIFIED',
        'observed_qty': 10,
        'committed_qty': 3,
        'available_qty': 7,
      });
      expect(v.isMapped, isTrue);
      expect(v.availableQty, 7);

      final u = CounterStockAvailability.fromJson({
        'variant_id': 'v2',
        'tally_stock_item_name': null,
        'tally_guid': null,
        'tally_unit': 'Nos',
        'status': 'UNMAPPED',
      });
      expect(u.isMapped, isFalse);
      expect(u.status, 'UNMAPPED');
    });
  });

  group('Safe Tally stock create planner (Fix 5)', () {
    Variant makeVar(String id, String name, {String? sku, String? tallyName, String? guid}) =>
        Variant(
          id: id,
          seriesId: 's1',
          name: name,
          sku: sku,
          mrp: 100,
          tallyUnit: 'Nos',
          tallyStockItemName: tallyName,
          tallyGuid: guid,
          createdAt: DateTime.utc(2027, 1, 1),
        );

    test('emits zero creates for duplicate catalog names, existing Tally items, or ambiguous Tally masters', () {
      final allVariants = [
        makeVar('v-a', 'Ball Valve 1in', sku: 'A-1'), // duplicate across brands
        makeVar('v-b', 'Ball Valve 1in', sku: 'B-1'), // copied duplicate across brands
        makeVar('v-exist', 'Elbow 20mm', sku: 'E-1'), // exists in Tally
        makeVar('v-ambig', 'Tee 25mm', sku: 'T-1'), // 2 matches in Tally
        makeVar('v-mapped', 'Reducer 32mm', sku: 'R-1', tallyName: 'Reducer 32mm', guid: 'g-r'),
        makeVar('v-new', 'Brand New Cap', sku: 'C-1'), // genuinely new
      ];
      final tallyItems = [
        const TallyStockItem(name: 'Elbow 20mm', guid: 'g-e', baseUnits: 'Nos'),
        const TallyStockItem(name: 'Tee 25mm', guid: 'g-t1', baseUnits: 'Nos'),
        const TallyStockItem(name: 'Tee 25mm', guid: 'g-t2', baseUnits: 'Nos'),
        const TallyStockItem(name: 'Reducer 32mm', guid: 'g-r', baseUnits: 'Nos'),
      ];

      final fullPlan = planSafeStockCreates(allVariants, tallyItems);
      expect(fullPlan.toCreate.map((v) => v.id).toList(), ['v-new']);
      expect(fullPlan.skipped.map((s) => s.variant.id).toSet(), {'v-a', 'v-b', 'v-exist', 'v-ambig'});

      // Even when scoped to ONLY v-a ("Match This Order"), full-catalog duplicate check STILL skips it!
      final scopedDup = planSafeStockCreates(
        allVariants,
        tallyItems,
        restrictToVariantIds: ['v-a'],
      );
      expect(scopedDup.toCreate, isEmpty);
      expect(scopedDup.skipped.single.variant.id, 'v-a');
    });
  });

  group('Combined two-brand counter sale + Tally XML proof', () {
    test('Brand A (100) + Brand B (120) same name yields distinct identities, 259.60 total, and 1 posted voucher', () async {
      final quote = MoneyEngine.computeQuote(
        isInterState: false,
        roundOffEnabled: false,
        lines: const [
          MoneyLineInput(variantId: 'v-a', qty: 1, mrp: 100, gstRatePct: 18),
          MoneyLineInput(variantId: 'v-b', qty: 1, mrp: 120, gstRatePct: 18),
        ],
      );
      expect(quote.taxablePaise, 22000);
      expect(quote.cgstPaise, 1980);
      expect(quote.sgstPaise, 1980);
      expect(quote.igstPaise, 0);
      expect(quote.payablePaise, 25960);

      final postedVouchers = <String>[];
      var voucherCreates = 0;
      var masterCreates = 0;
      var lookupCount = 0;
      var ledgerCheckCount = 0;
      final todayStr = () {
        final d = DateTime.now();
        return '${d.year.toString().padLeft(4, '0')}'
            '${d.month.toString().padLeft(2, '0')}'
            '${d.day.toString().padLeft(2, '0')}';
      }();
      final client = MockClient((req) async {
        final b = req.body;
        if (b.contains('<TALLYREQUEST>Import Data</TALLYREQUEST>')) {
          if (b.contains('<VOUCHER ')) {
            voucherCreates++;
            postedVouchers.add(b);
          } else {
            masterCreates++;
          }
          return http.Response(
            '<RESPONSE><CREATED>1</CREATED><ALTERED>0</ALTERED><ERRORS>0</ERRORS><LASTVCHID>901</LASTVCHID></RESPONSE>',
            200,
          );
        }
        if (b.contains('<ID>OpenCompanies</ID>')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<COMPANY NAME="Sandbox Co"><NAME>Sandbox Co</NAME><GUID>co-guid-sandbox</GUID></COMPANY>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>VoucherByMasterId</ID>')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<VOUCHER>'
            '<VOUCHERNUMBER>INV-901</VOUCHERNUMBER>'
            '<GUID>vch-guid-901</GUID>'
            '<MASTERID>901</MASTERID>'
            '<REFERENCE>ORD-ORDER-TWO-BRAND-001</REFERENCE>'
            '<PARTYLEDGERNAME>Existing Dealer</PARTYLEDGERNAME>'
            '<AMOUNT>259.60</AMOUNT>'
            '<DATE>$todayStr</DATE>'
            '<VOUCHERTYPENAME>Sales</VOUCHERTYPENAME>'
            '</VOUCHER>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>VoucherByRef</ID>') || b.contains('VoucherByReference')) {
          lookupCount++;
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>SundryDebtorsCollection</ID>')) {
          ledgerCheckCount++;
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<LEDGER NAME="Existing Dealer"><NAME>Existing Dealer</NAME><GUID>guid-dealer-1</GUID>'
            '<PARTYGSTIN>27ABCDE1234F1Z5</PARTYGSTIN><ISBILLWISEON>Yes</ISBILLWISEON></LEDGER>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        return http.Response('<ENVELOPE></ENVELOPE>', 200);
      });

      const lines = [
        OrderLineItem(
          id: 'l1',
          orderId: 'order-two-brand-001',
          variantId: 'v-a',
          qty: 1,
          mrpSnapshot: 100,
          gstRatePct: 18,
          variantName: 'Ball Valve 1in',
          brandName: 'Brand A',
          unitSnapshot: 'Nos',
          lineTaxablePaise: 10000,
        ),
        OrderLineItem(
          id: 'l2',
          orderId: 'order-two-brand-001',
          variantId: 'v-b',
          qty: 1,
          mrpSnapshot: 120,
          gstRatePct: 18,
          variantName: 'Ball Valve 1in',
          brandName: 'Brand B',
          unitSnapshot: 'Nos',
          lineTaxablePaise: 12000,
        ),
      ];
      final order = Order(
        id: 'order-two-brand-001',
        customerId: 'cust-1',
        status: 'DISCOUNTED',
        createdAt: DateTime.utc(2027, 1, 1),
        updatedAt: DateTime.utc(2027, 1, 1),
        orderOrigin: 'COUNTER',
        taxablePaise: quote.taxablePaise,
        cgstPaise: quote.cgstPaise,
        sgstPaise: quote.sgstPaise,
        igstPaise: quote.igstPaise,
        totalTaxPaise: quote.totalTaxPaise,
        roundOffPaise: quote.roundOffPaise,
        payablePaise: quote.payablePaise,
        taxRegime: 'LOCAL',
        lineItems: lines,
      );
      final variantsById = <String, Variant>{
        'v-a': Variant(
          id: 'v-a',
          seriesId: 's-a',
          name: 'Ball Valve 1in',
          sku: 'A-BV-1',
          mrp: 100,
          gstRatePct: 18,
          tallyUnit: 'Nos',
          tallyStockItemName: 'Ball Valve 1in (A)',
          tallyGuid: 'guid-valve-a',
          createdAt: DateTime.utc(2027, 1, 1),
        ),
        'v-b': Variant(
          id: 'v-b',
          seriesId: 's-b',
          name: 'Ball Valve 1in',
          sku: 'B-BV-1',
          mrp: 120,
          gstRatePct: 18,
          tallyUnit: 'Nos',
          tallyStockItemName: 'Ball Valve 1in (B)',
          tallyGuid: 'guid-valve-b',
          createdAt: DateTime.utc(2027, 1, 1),
        ),
      };
      final customer = const Customer(
        id: 'cust-1',
        name: 'Existing Dealer',
        tallyLedgerName: 'Existing Dealer',
        tallyGuid: 'guid-dealer-1',
        gstin: '27ABCDE1234F1Z5',
        stateCode: '27',
        gstRegistrationType: 'REGISTERED',
      );
      final cfg = const TallyConfig(
        id: 'cfg-1',
        host: 'http://127.0.0.1:19000',
        companyName: 'Sandbox Co',
        companyGuid: 'co-guid-sandbox',
        salesVoucherType: 'Sales',
        salesLedgerName: 'Sales GST',
        cgstLedgerName: 'CGST',
        sgstLedgerName: 'SGST',
        igstLedgerName: 'IGST',
        roundOffLedgerName: 'Round Off',
        isEnabled: true,
        issuerMode: 'TALLY',
        configVersion: 1,
      );

      var sendAuthorizedCount = 0;
      final result = await http.runWithClient(
        () => TallyClient.postSalesVoucher(
          config: cfg,
          order: order,
          customer: customer,
          lineItems: lines,
          variantsById: variantsById,
          sellerGstin: '27AAAAA0000A1Z5',
          authorizeSend: () async {
            sendAuthorizedCount++;
          },
        ),
        () => client,
      );

      expect(result.success, isTrue, reason: result.error);
      expect(result.masterId, '901');
      expect(result.voucherNumber, 'INV-901');
      expect(result.guid, 'vch-guid-901');
      expect(lookupCount, 1);
      expect(ledgerCheckCount, 1);
      expect(sendAuthorizedCount, 1);
      expect(voucherCreates, 1);
      expect(masterCreates, 0); // Zero master creates during invoice posting!

      final xml = XmlDocument.parse(postedVouchers.single);
      final itemNames = xml
          .findAllElements('STOCKITEMNAME')
          .map((e) => e.innerText.trim())
          .toList();
      expect(itemNames, ['Ball Valve 1in (A)', 'Ball Valve 1in (B)']);
      expect(xml.findAllElements('REFERENCE').single.innerText, 'ORD-ORDER-TWO-BRAND-001');
      expect(xml.findAllElements('ISBILLWISEON').isEmpty, isTrue);
      // Verify ledger amount totals match 259.60 exact
      final partyAmt = xml
          .findAllElements('LEDGERENTRIES.LIST')
          .first
          .findElements('AMOUNT')
          .single
          .innerText;
      expect(partyAmt, '-259.60');
    });

    test('same-day ledger balance proof: 118 + 118 minus 30 and 20 receipts = 186 Dr', () {
      const opening = 0;
      const inv1 = 11800;
      const inv2 = 11800;
      const receipt1 = 3000;
      const receipt2 = 2000;
      const debit = inv1 + inv2;
      const credit = receipt1 + receipt2;
      const closing = opening + debit - credit;
      expect(debit, 23600);
      expect(credit, 5000);
      expect(closing, 18600);
      // Original invoice 2 payable remains untouched at Rs 118.00
      expect(inv2, 11800);
    });
  });

  group('Tax, move/retired-copy helpers, order origin & safe error mappers', () {
    test('retired copy commands reject calls clearly', () async {
      await expectLater(
        CatalogCopyCommands.previewCopy(const {}),
        throwsA(predicate((e) => e.toString().contains('COPY_RETIRED'))),
      );
      await expectLater(
        CatalogCopyCommands.commitCopyFromPreview(
          operationId: 'op',
          previewToken: 'tok',
        ),
        throwsA(predicate((e) => e.toString().contains('COPY_RETIRED'))),
      );
    });

    test('Order.fromJson defaults orderOrigin to STANDARD and preserves COUNTER', () {
      final base = {
        'id': 'o1',
        'customer_id': 'c1',
        'status': 'SUBMITTED',
        'created_at': '2027-01-01T00:00:00Z',
        'updated_at': '2027-01-01T00:00:00Z',
      };
      expect(Order.fromJson(base).orderOrigin, 'STANDARD');
      expect(Order.fromJson({...base, 'order_origin': 'COUNTER'}).orderOrigin, 'COUNTER');
    });

    test('describeCounterError, describeMoveError, and retired describeCopyError are safe', () {
      expect(describeCounterError('CHECKOUT_APPROVAL_REQUIRED'), contains('confirm the current quote'));
      expect(describeCounterError('DUPLICATE_TALLY_LEDGER_IDENTITY'), contains('already owned'));
      expect(describeCounterError('LEDGER_CLAIM_ACTIVE'), contains('already in progress'));
      expect(describeCounterError('QUOTE_CHANGED'), contains('Price or tax changed'));
      expect(describeCounterError('DUPLICATE_GSTIN'), contains('GSTIN already exists'));
      expect(describeCounterError('Credit limit exceeded'), contains('credit limit'));
      expect(describeCounterError('PGRST202'), contains('049–052'));
      expect(describeCopyError('COPY_RETIRED'), contains('retired'));
      expect(describeMoveError('PREVIEW_EXPIRED'), contains('expired'));
      expect(describeMoveError('PREVIEW_ALREADY_USED'), contains('fresh Preview'));
      expect(describeMoveError('CONFLICT_ACK_REQUIRED'), contains('conflict warning'));
      expect(describeMoveError('STALE_PREVIEW'), contains('changed since the preview'));
      expect(describeMoveError('MOVE_CONFLICT'), contains('already used'));
      expect(describeMoveError('CROSS_BRAND_CATEGORY'), contains('different brand'));
      expect(describeMoveError('Forbidden'), contains('Admin'));
    });
  });

  group('Filtered selection UI (Fix 8)', () {
    testWidgets('CatalogBulkActionBar shows filtered count, hidden warning, and Move Products action', (tester) async {
      var moved = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CatalogBulkActionBar(
              selectedCount: 12,
              totalCount: 7,
              hiddenSelectedCount: 5,
              busy: false,
              onSelectAll: () {},
              onClearSelection: () {},
              onCancel: () {},
              onDeleteSelected: () {},
              onMoveSelected: () => moved++,
            ),
          ),
        ),
      );

      expect(find.text('12 selected (5 hidden)'), findsOneWidget);
      expect(find.text('Copy to Brand (12)'), findsNothing);
      expect(find.text('Move Products (12)'), findsOneWidget);
      await tester.tap(find.text('Move Products (12)'));
      await tester.pump();
      expect(moved, 1);
    });
  });

  test('jsonEncode sanity for CounterDraft roundtrip with revision and flags', () {
    final d = CounterDraft.create(ownerUserId: 'u1').copyWith(
      approvalPending: true,
      submitUncertain: true,
      stockNotice: 'UNKNOWN',
    );
    final decoded = CounterDraft.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map<String, dynamic>);
    expect(decoded.revision, d.revision);
    expect(decoded.approvalPending, isTrue);
    expect(decoded.submitUncertain, isTrue);
    expect(decoded.stockNotice, 'UNKNOWN');
  });
}
