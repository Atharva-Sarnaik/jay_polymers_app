import 'package:flutter_test/flutter_test.dart';

import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('AppSettings model', () {
    test('fromJson applies safe defaults when fields are missing', () {
      final s = AppSettings.fromJson({'id': 'set-1'});
      expect(s.companyName, 'Jay Polymers');
      expect(s.invoicePrefix, 'JP');
      expect(s.defaultGstRatePct, closeTo(18.0, 0.001));
      expect(s.roundOffEnabled, isTrue);
      expect(s.maxAccountantDiscountPct, closeTo(100.0, 0.001));
      expect(s.allowDiscountStacking, isFalse);
      expect(s.requireChitBeforeInvoice, isTrue);
      expect(s.enforceCreditLimit, isFalse);
      expect(s.customerSelfOrderEnabled, isTrue);
    });

    test('fromJson and toUpdateJson round-trip custom business rules', () {
      final s = AppSettings.fromJson({
        'id': 'set-1',
        'company_name': 'Jay Polymers Pvt Ltd',
        'seller_gstin': '27AAAAA0000A1Z5',
        'invoice_prefix': 'JPL',
        'default_gst_rate_pct': 12.0,
        'max_accountant_discount_pct': 15.0,
        'allow_discount_stacking': true,
        'enforce_credit_limit': true,
        'require_chit_before_invoice': false,
        'customer_self_order_enabled': false,
      });

      expect(s.companyName, 'Jay Polymers Pvt Ltd');
      expect(s.sellerGstin, '27AAAAA0000A1Z5');
      expect(s.invoicePrefix, 'JPL');
      expect(s.maxAccountantDiscountPct, closeTo(15.0, 0.001));
      expect(s.allowDiscountStacking, isTrue);
      expect(s.enforceCreditLimit, isTrue);
      expect(s.requireChitBeforeInvoice, isFalse);
      expect(s.customerSelfOrderEnabled, isFalse);

      final json = s.toUpdateJson(updatedBy: 'user-1');
      expect(json['company_name'], 'Jay Polymers Pvt Ltd');
      expect(json['invoice_prefix'], 'JPL');
      expect(json['updated_by'], 'user-1');
    });
  });

  group('TallyInvoicePdf with AppSettings', () {
    test('uses AppSettings company profile and roundOffEnabled=false', () async {
      final order = Order(
        id: 'abcdef12-0000-0000-0000-000000000000',
        customerId: 'cust-1',
        status: 'DISCOUNTED',
        createdAt: DateTime(2026, 12, 11),
        updatedAt: DateTime(2026, 12, 11),
      );
      const customer = Customer(
        id: 'cust-1',
        name: 'Test Dealer',
        gstin: '27BBBBB1111B1Z5',
      );
      final variant = Variant(
        id: 'var-1',
        seriesId: 'ser-1',
        name: 'Elbow 50mm',
        mrp: 100.0,
        gstRatePct: 18.0,
        createdAt: DateTime(2026, 1, 1),
      );
      const lineItems = [
        OrderLineItem(
          id: 'li-1',
          orderId: 'abcdef12-0000-0000-0000-000000000000',
          variantId: 'var-1',
          qty: 1,
          mrpSnapshot: 100.0,
          variantName: 'Elbow 50mm',
        ),
      ];
      const settings = AppSettings(
        id: 'set-1',
        companyName: 'Jay Polymers Distributors',
        sellerGstin: '27AAAAA0000A1Z5',
        sellerAddress: 'Jaysingpur, MH',
        invoiceTerms: 'Subject to Jaysingpur jurisdiction.',
        roundOffEnabled: false,
      );

      final bytes = await TallyInvoicePdf.build(
        invoiceNumber: 'JPL/26-27/001',
        order: order,
        customer: customer,
        lineItems: lineItems,
        variantsById: {'var-1': variant},
        settings: settings,
      );

      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });
  });
}
