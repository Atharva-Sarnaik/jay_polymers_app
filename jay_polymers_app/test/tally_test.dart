import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('TallyClient XML helpers', () {
    test('escapeXml escapes special XML characters', () {
      expect(
        TallyClient.escapeXml('Jay & Co. <Pipes> "A\'1"'),
        'Jay &amp; Co. &lt;Pipes&gt; &quot;A&apos;1&quot;',
      );
    });

    test('parseImportResponse handles CREATED with LASTVCHID', () {
      final doc = XmlDocument.parse('''
        <RESPONSE>
          <CREATED>1</CREATED>
          <ALTERED>0</ALTERED>
          <LASTVCHID>1042</LASTVCHID>
        </RESPONSE>
      ''');
      final res = TallyClient.parseImportResponse(doc);
      expect(res.success, isTrue);
      expect(res.created, 1);
      expect(res.masterId, '1042');
      expect(res.error, isNull);
    });

    test('parseImportResponse handles LINEERROR failure', () {
      final doc = XmlDocument.parse('''
        <RESPONSE>
          <CREATED>0</CREATED>
          <LINEERROR>Ledger &apos;Missing Party&apos; does not exist!</LINEERROR>
        </RESPONSE>
      ''');
      final res = TallyClient.parseImportResponse(doc);
      expect(res.success, isFalse);
      expect(res.error, contains('Missing Party'));
    });

    test('parseImportResponse fails when CREATED and ALTERED are both 0', () {
      final doc = XmlDocument.parse('''
        <RESPONSE>
          <CREATED>0</CREATED>
          <ALTERED>0</ALTERED>
        </RESPONSE>
      ''');
      final res = TallyClient.parseImportResponse(doc);
      expect(res.success, isFalse);
      expect(res.error, isNotNull);
    });
  });

  group('TallyConfig model', () {
    test('fromJson applies defaults and toUpdateJson serializes fields', () {
      final cfg = TallyConfig.fromJson({
        'id': 'cfg-1',
        'host': 'http://192.168.1.50:9000',
        'company_name': 'Jay Polymers',
        'is_enabled': true,
      });
      expect(cfg.host, 'http://192.168.1.50:9000');
      expect(cfg.salesVoucherType, 'Sales');
      expect(cfg.cgstLedgerName, 'CGST');

      final json = cfg.toUpdateJson();
      expect(json['company_name'], 'Jay Polymers');
      expect(json['is_enabled'], isTrue);
    });
  });

  group('TallyInvoicePdf', () {
    test('builds a valid PDF byte stream stamped with Tally voucher number', () async {
      final order = Order(
        id: '12345678-aaaa-bbbb-cccc-1234567890ab',
        customerId: 'cust-1',
        status: 'DISCOUNTED',
        orderDiscountPct: 5.0,
        createdAt: DateTime(2026, 12, 9),
        updatedAt: DateTime(2026, 12, 9),
      );
      const customer = Customer(
        id: 'cust-1',
        name: 'Shree Ganesh Traders',
        gstin: '27ABCDE1234F1Z5',
        address: 'Jaysingpur, Maharashtra',
      );
      final variant = Variant(
        id: 'var-1',
        seriesId: 'ser-1',
        name: 'PVC Elbow 90mm',
        mrp: 100.0,
        hsnCode: '3917',
        tallyUnit: 'Nos',
        gstRatePct: 18.0,
        createdAt: DateTime(2026, 1, 1),
      );
      const lineItems = [
        OrderLineItem(
          id: 'li-1',
          orderId: '12345678-aaaa-bbbb-cccc-1234567890ab',
          variantId: 'var-1',
          qty: 10,
          mrpSnapshot: 100.0,
          stdDiscountRateSnapshot: 10.0,
          additionalDiscountRate: 0.0,
          brandName: 'Kisan',
          variantName: 'PVC Elbow 90mm',
          hsnCode: '3917',
        ),
      ];

      final bytes = await TallyInvoicePdf.build(
        invoiceNumber: 'JP/26-27/0015',
        order: order,
        customer: customer,
        lineItems: lineItems,
        variantsById: {'var-1': variant},
      );

      expect(bytes, isNotEmpty);
      // PDF magic header "%PDF-"
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });
  });

  group('Stock qty & per-item GST fixes', () {
    test('parseStockClosingQty parses Tally balance strings', () {
      expect(TallyClient.parseStockClosingQty('120.00 Nos'), closeTo(120.0, 0.001));
      expect(TallyClient.parseStockClosingQty('1,250.50 Box'), closeTo(1250.5, 0.001));
      expect(TallyClient.parseStockClosingQty('-5.00 Pcs'), closeTo(-5.0, 0.001));
      expect(TallyClient.parseStockClosingQty('0.00 Nos'), closeTo(0.0, 0.001));
      expect(
        () => TallyClient.parseStockClosingQty(''),
        throwsA(isA<TallyValidationException>()),
      );
    });

    test('computeOrderGrandTotal uses per-variant gst_rate_pct instead of hardcoded 18%', () {
      final total = TallyPaymentSyncService.computeOrderGrandTotal(
        lineItems: [
          {
            'qty': 2,
            'mrp_snapshot': 100.0,
            'std_discount_rate_snapshot': 0.0,
            'additional_discount_rate': 0.0,
            'variants': {'gst_rate_pct': 12.0},
          },
          {
            'qty': 1,
            'mrp_snapshot': 100.0,
            'std_discount_rate_snapshot': 0.0,
            'additional_discount_rate': 0.0,
            'variants': {'gst_rate_pct': 28.0},
          },
        ],
        orderDiscountPct: 0.0,
      );
      // 200 * 1.12 (224) + 100 * 1.28 (128) = 352.0
      expect(total, closeTo(352.0, 0.001));
    });

    test('Variant.fromJson and OrderLineItem.fromJson parse stockQty and gstRatePct', () {
      final v = Variant.fromJson({
        'id': 'v1',
        'series_id': 's1',
        'name': 'Pipe 40mm',
        'mrp': 250.0,
        'stock_qty': 45.0,
        'gst_rate_pct': 12.0,
        'created_at': '2026-12-09T00:00:00Z',
      });
      expect(v.stockQty, closeTo(45.0, 0.001));
      expect(v.gstRatePct, closeTo(12.0, 0.001));

      final li = OrderLineItem.fromJson({
        'id': 'li1',
        'order_id': 'o1',
        'variant_id': 'v1',
        'qty': 3,
        'mrp_snapshot': 250.0,
        'variants': {'name': 'Pipe 40mm', 'gst_rate_pct': 12.0},
      });
      expect(li.gstRatePct, closeTo(12.0, 0.001));
    });
  });
}
