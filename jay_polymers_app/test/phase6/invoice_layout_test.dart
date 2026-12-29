import 'package:flutter/material.dart';
import 'package:jay_polymers_app/shared/widgets/invoice_details_dialog.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/invoice_fields.dart';
import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'delivery details retain order fields and omit disabled ship-to data',
    (tester) async {
      Map<String, String>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await invoiceDetailsDialog(context, {
                    'shipName': 'Depot',
                    'delivery': 'D-01',
                    'opening': '-12.50',
                    'credit': '0',
                  });
                },
                child: const Text('Edit'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use on invoice'));
      await tester.pumpAndSettle();
      expect(result, {'delivery': 'D-01', 'opening': '-12.50', 'credit': '0'});
    },
  );
  test(
    'Indian currency, states, balance and invoice-specific payment request',
    () {
      expect(
        rupeeWords(3720900),
        'Indian Rupees Thirty Seven Thousand Two Hundred Nine Only',
      );
      expect(
        rupeeWords(123456789),
        'Indian Rupees Twelve Lakh Thirty Four Thousand Five Hundred Sixty Seven and Eighty Nine Paise Only',
      );
      expect(balancePaise('-11.1'), -1110);
      expect(balancePaise(''), isNull);
      expect(stateLine('29AAAA', '27'), contains('Karnataka'));
      expect(paymentUri('', 'A', 'B', 100), isNull);
      final uri = Uri.parse(
        paymentUri('demo@example', 'Demo & Co', 'INV/1', 10005)!,
      );
      expect(uri.queryParameters['am'], '100.05');
      expect(uri.queryParameters['tn'], 'Invoice INV/1');
    },
  );
  test(
    'Print mixed tax sale with delivery, payment, packing and balance',
    () async {
      final date = DateTime(2026, 12, 26);
      final order = Order(
        id: 'preview',
        customerId: 'sample',
        status: 'DISCOUNTED',
        createdAt: date,
        updatedAt: date,
        taxRegime: 'INTERSTATE',
      );
      const buyer = Customer(
        id: 'sample',
        name: 'Sample Trading Co.',
        address: 'Market Road, Belagavi',
        stateCode: '29',
        gstin: '29XXXXX0000X0ZX',
      );
      const settings = AppSettings(
        id: 's',
        companyName: 'Jay Polymers',
        sellerGstin: '27XXXXX0000X0ZX',
        sellerAddress: 'Jaysingpur, Tal. Shirol, Dist. Kolhapur, Maharashtra',
        sellerPhone: '0000000000',
        sellerEmail: 'sales@example.com',
        invoiceTerms: 'Please quote the invoice number when making payment.',
      );
      final rows = [
        ('PP Rope 4 mm', '56074900', 9, 'Kg', 182.86, 5, 0),
        ('PVC End Cap 3 inch', '39172390', 25, 'Nos', 40.68, 18, 48),
        ('PVC Tee 2 inch 6 kg', '39172390', 12, 'Nos', 75.42, 18, 48),
        ('Foot Valve 2 inch', '39173990', 5, 'Nos', 75.42, 18, 0),
        ('HDPE Clip 4 inch', '73269099', 3, 'Doz', 457.63, 18, 0),
        ('Sprinkler TS-2', '84248100', 20, 'Nos', 98.21, 12, 0),
        ('Suction Pipe 3 inch', '39172390', 1, 'Rolls', 4244.07, 18, 0),
        ('Packing & Forwarding (GST)', '996711', 1, 'Job', 30.0, 18, 0),
      ];
      final items = [
        for (final (i, r) in rows.indexed)
          OrderLineItem(
            id: '$i',
            orderId: order.id,
            variantId: 'JP-10$i',
            qty: r.$3,
            unitSnapshot: r.$4,
            variantName: r.$1,
            hsnCode: r.$2,
            mrpSnapshot: r.$5,
            gstRatePct: r.$6.toDouble(),
            stdDiscountRateSnapshot: r.$7.toDouble(),
          ),
      ];
      final data = await TallyInvoicePdf.build(
        invoiceNumber: 'SAMPLE/26-27/001',
        order: order,
        customer: buyer,
        lineItems: items,
        variantsById: {},
        settings: settings,
        invoiceDate: date,
        details: const {
          'holder': 'DEMO ONLY',
          'bank': 'Sample Bank',
          'account': 'XXXX XXXX 0000',
          'branch': 'Kolhapur',
          'ifsc': 'DEMO0000000',
          'upi': 'sample@invalid',
          'udyam': 'SAMPLE - Micro',
          'delivery': 'DN-009',
          'deliveryDate': '26 Dec 2026',
          'payment': '15 days',
          'reference': 'REF-38 / 24 Dec 2026',
          'po': 'PO-174',
          'poDate': '24 Dec 2026',
          'dispatch': 'DC-009',
          'through': 'Road',
          'destination': 'Belagavi',
          'terms': 'Delivery to warehouse',
          'other': 'Warehouse 2',
          'shipName': 'Sample Trading Co. - Depot',
          'shipAddress': 'Industrial Area, Belagavi',
          'shipState': '29',
          'opening': '19299',
          'credit': '0',
          'remarks': 'SAMPLE ONLY. Do not pay.',
        },
      );
      expect(data.length, greaterThan(1000));
      final dir = Platform.environment['JP_INVOICE_SAMPLE_DIR'];
      if (dir != null)
        await File('$dir/invoice-preview.pdf').writeAsBytes(data);
    },
  );
}
