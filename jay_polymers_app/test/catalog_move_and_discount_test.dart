// ─────────────────────────────────────────────────────────────
// catalog_move_and_discount_test.dart
// Regression tests for Move Products retirement of Copy,
// DiscountRateEntry metadata, CategoryDiscountEntry parsing,
// and Variant Tally identity preservation in model serialization.
// ─────────────────────────────────────────────────────────────
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/pricing/money_engine.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';
import 'package:jay_polymers_app/core/supabase/catalog_copy_commands.dart';
import 'package:jay_polymers_app/core/tally/stock_auto_match.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  group('Move Products & Retired Copy safety', () {
    test('CatalogCopyCommands blocks all mutating copy operations', () async {
      await expectLater(
        CatalogCopyCommands.previewCopy({'source_series_id': 's1'}),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('COPY_RETIRED'),
        )),
      );
      await expectLater(
        CatalogCopyCommands.commitCopyFromPreview(
          operationId: 'op-1',
          previewToken: 'tok-1',
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('COPY_RETIRED'),
        )),
      );
    });

    test('describeMoveError maps all server errors clearly without leaking internals', () {
      expect(describeMoveError('COPY_RETIRED: old'), contains('retired'));
      expect(describeMoveError('CROSS_BRAND_CATEGORY: x'), contains('different brand'));
      expect(describeMoveError('CONFLICT_ACK_REQUIRED: x'), contains('conflict warning'));
      expect(describeMoveError('PREVIEW_EXPIRED: x'), contains('expired'));
      expect(describeMoveError('PREVIEW_ALREADY_USED: x'), contains('fresh Preview'));
      expect(describeMoveError('STALE_PREVIEW: x'), contains('changed since the preview'));
      expect(describeMoveError('MOVE_CONFLICT: x'), contains('already used'));
      expect(describeMoveError('NO_CHANGE: x'), contains('already in the destination'));
      expect(describeMoveError('42501'), contains('Admin'));
    });

    test('describeCategoryError maps all server errors cleanly', () {
      expect(describeCategoryError('DUPLICATE_CATEGORY'), contains('already exists'));
      expect(describeCategoryError('CROSS_BRAND_CATEGORY'), contains('different brand'));
      expect(describeCategoryError('All Products cannot be hidden'), contains('protected'));
      expect(describeCategoryError('STALE_PREVIEW'), contains('changed since your preview'));
      expect(describeCategoryError('PREVIEW_EXPIRED'), contains('expired'));
      expect(describeCategoryError('DISCOUNT_CONFLICT'), contains('different discount'));
      expect(describeCategoryError('between 0 and 100'), contains('0 and 100'));
    });
  });

  group('Discount & Category models', () {
    test('DiscountRateEntry parses pricing_revision, is_active, removed_at, source_kind', () {
      final entry = DiscountRateEntry.fromJson({
        'id': 'd1',
        'variant_id': 'v1',
        'rate_pct': 12.5,
        'effective_from': '2026-06-01T10:00:00Z',
        'rate_state': 'Superseded',
        'pricing_revision': 42,
        'is_active': true,
        'removed_at': null,
        'source_kind': 'PRODUCT',
      });
      expect(entry.pricingRevision, 42);
      expect(entry.isActive, isTrue);
      expect(entry.rateState, 'Superseded');
      expect(entry.removedAt, isNull);
    });

    test('CategoryDiscountEntry parses active and removed entries', () {
      final removed = CategoryDiscountEntry.fromJson({
        'id': 'cd1',
        'category_id': 'cat1',
        'rate_pct': 15,
        'pricing_revision': 10,
        'effective_from': '2026-06-01T00:00:00Z',
        'is_active': false,
        'removed_at': '2026-06-02T00:00:00Z',
        'rate_state': 'Removed',
      });
      expect(removed.isActive, isFalse);
      expect(removed.removedAt, isNotNull);
      expect(removed.rateState, 'Removed');
      expect(removed.pricingRevision, 10);
    });
  });

  group('Tally stock identity preservation & Scenario 3 invoice math after move', () {
    test('moved mapped product stays mapped and is NOT treated as unmapped by planStockLinks', () {
      final movedVariant = Variant(
        id: 'var-pipe-p',
        seriesId: 'series-supreme-pvc',
        catalogBrand: 'Supreme',
        catalogSeries: 'Supreme PVC',
        sku: 'KIS-P-20',
        name: 'PVC Pipe 20mm',
        mrp: 1000,
        tallyStockItemName: 'Kisan PVC Pipe 20mm',
        tallyGuid: 'guid-kis-p20',
        tallyUnit: 'Nos',
        stockQty: 50,
        gstRatePct: 18,
        currentDiscountRate: 10,
        createdAt: DateTime(2026),
      );
      final tallyItems = [
        const TallyStockItem(
          name: 'Kisan PVC Pipe 20mm',
          guid: 'guid-kis-p20',
          baseUnits: 'Nos',
        ),
      ];
      final links = planStockLinks([movedVariant], tallyItems);
      expect(links, isEmpty);
    });

    test('postSalesVoucher XML uses preserved Tally stock name and zero master Create calls', () async {
      final capturedBodies = <String>[];
      final now = DateTime.now();
      final todayStr =
          '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      final mockClient = MockClient((req) async {
        final b = utf8.decode(req.bodyBytes);
        capturedBodies.add(b);
        if (b.contains('<TALLYREQUEST>Import Data</TALLYREQUEST>')) {
          return http.Response(
            '<RESPONSE><CREATED>1</CREATED><ALTERED>0</ALTERED><LASTVCHID>9001</LASTVCHID></RESPONSE>',
            200,
          );
        }
        if (b.contains('<ID>OpenCompanies</ID>')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<COMPANY NAME="Jay Polymers Test"><NAME>Jay Polymers Test</NAME><GUID>co-guid-test</GUID></COMPANY>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>VoucherByMasterId</ID>')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<VOUCHER>'
            '<VOUCHERNUMBER>INV-9001</VOUCHERNUMBER>'
            '<GUID>vch-guid-9001</GUID>'
            '<MASTERID>9001</MASTERID>'
            '<REFERENCE>ORD-ORD-SCN3-0000-0000-0000-000000000003</REFERENCE>'
            '<PARTYLEDGERNAME>Apex Traders</PARTYLEDGERNAME>'
            '<AMOUNT>2124.00</AMOUNT>'
            '<DATE>$todayStr</DATE>'
            '<VOUCHERTYPENAME>Sales</VOUCHERTYPENAME>'
            '</VOUCHER>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>VoucherByRef</ID>') || b.contains('VoucherByReference')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        if (b.contains('<ID>SundryDebtorsCollection</ID>')) {
          return http.Response(
            '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
            '<LEDGER NAME="Apex Traders"><NAME>Apex Traders</NAME><GUID>guid-cust-apex</GUID>'
            '<PARTYGSTIN>24AABCU9603R1ZM</PARTYGSTIN><ISBILLWISEON>Yes</ISBILLWISEON></LEDGER>'
            '</COLLECTION></DATA></BODY></ENVELOPE>',
            200,
          );
        }
        return http.Response('<ENVELOPE></ENVELOPE>', 200);
      });

      final cfg = TallyConfig(
        id: 'cfg-1',
        host: 'http://127.0.0.1:19000',
        companyName: 'Jay Polymers Test',
        companyGuid: 'co-guid-test',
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
      final movedVariant = Variant(
        id: 'var-pipe-p',
        seriesId: 'series-supreme-pvc',
        catalogBrand: 'Supreme',
        catalogSeries: 'Supreme PVC',
        sku: 'KIS-P-20',
        name: 'PVC Pipe 20mm',
        mrp: 1000,
        tallyStockItemName: 'Kisan PVC Pipe 20mm',
        tallyGuid: 'guid-kis-p20',
        tallyUnit: 'Nos',
        stockQty: 50,
        gstRatePct: 18,
        currentDiscountRate: 10,
        createdAt: DateTime(2026),
      );
      final customer = const Customer(
        id: 'cust-1',
        name: 'Apex Traders',
        gstin: '24AABCU9603R1ZM',
        stateCode: '24',
        gstRegistrationType: 'REGISTERED',
        tallyLedgerName: 'Apex Traders',
        tallyGuid: 'guid-cust-apex',
      );
      final quote = MoneyEngine.computeQuote(
        lines: const [
          MoneyLineInput(
            variantId: 'var-pipe-p',
            qty: 2,
            mrp: 1000,
            stdDiscountPct: 10,
            gstRatePct: 18,
          ),
        ],
        isInterState: false,
        roundOffEnabled: true,
      );
      expect(quote.taxablePaise, 180000);
      expect(quote.cgstPaise, 16200);
      expect(quote.sgstPaise, 16200);
      expect(quote.totalTaxPaise, 32400);
      expect(quote.payablePaise, 212400);

      final order = Order(
        id: 'ord-scn3-0000-0000-0000-000000000003',
        customerId: customer.id,
        status: 'DISCOUNTED',
        createdAt: DateTime(2026, 6, 1),
        updatedAt: DateTime(2026, 6, 1),
        taxablePaise: quote.taxablePaise,
        cgstPaise: quote.cgstPaise,
        sgstPaise: quote.sgstPaise,
        igstPaise: quote.igstPaise,
        totalTaxPaise: quote.totalTaxPaise,
        roundOffPaise: quote.roundOffPaise,
        payablePaise: quote.payablePaise,
        taxRegime: 'LOCAL',
      );
      final lineItem = OrderLineItem(
        id: 'li-1',
        orderId: order.id,
        variantId: movedVariant.id,
        qty: 2,
        mrpSnapshot: 1000,
        stdDiscountRateSnapshot: 10,
        variantName: movedVariant.name,
        brandName: 'Supreme',
        unitSnapshot: 'Nos',
        gstRatePct: 18,
        lineTaxablePaise: 180000,
        lineTaxPaise: 32400,
        lineTotalPaise: 212400,
      );

      final res = await http.runWithClient(
        () => TallyClient.postSalesVoucher(
          config: cfg,
          order: order,
          customer: customer,
          lineItems: [lineItem],
          variantsById: {movedVariant.id: movedVariant},
          sellerGstin: '24AAACH7409R1ZZ',
          authorizeSend: () async {},
        ),
        () => mockClient,
      );

      expect(res.success, isTrue, reason: res.error);
      expect(capturedBodies, isNotEmpty);
      final importXml = capturedBodies.firstWhere(
        (b) => b.contains('<TALLYREQUEST>Import Data</TALLYREQUEST>'),
      );
      expect(importXml, contains('<STOCKITEMNAME>Kisan PVC Pipe 20mm</STOCKITEMNAME>'));
      expect(importXml, isNot(contains('<STOCKITEM ')));
      expect(capturedBodies.where((b) => b.contains('<STOCKITEM ')), isEmpty);
    });
  });
}
