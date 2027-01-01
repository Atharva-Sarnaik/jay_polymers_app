import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/features/accountant/screens/generate_invoice_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_detail_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:xml/xml.dart';

void main() {
  const config = TallyConfig(
    id: 'test',
    host: 'http://127.0.0.1:19000',
    companyName: 'Sandbox & Co',
  );
  const line = OrderLineItem(
    id: 'l',
    orderId: '12345678-test',
    variantId: 'v',
    variantName: 'Pipe',
    qty: 1,
    mrpSnapshot: 100,
  );
  final time = DateTime(2026);
  final order = Order(
    id: line.orderId,
    customerId: 'c',
    status: 'DISCOUNTED',
    createdAt: time,
    updatedAt: time,
    lineItems: const [line],
  );
  setUpAll(() {
    expect(AppConfig.target.environment, 'local');
    expect(
      AppConfig.latestReleaseManifestUrl,
      'http://127.0.0.1:54321/storage/v1/object/public/app-releases/latest.json',
    );
    expect(AppConfig.target.allowsTally(Uri.parse(config.host)), isTrue);
  });

  test(
    'Tally sales creation preserves company, reference, voucher number and GUID',
    () async {
      final requests = <XmlDocument>[];
      final reference = 'ORD-${order.id.toUpperCase()}';
      const customer = Customer(id: 'c', name: 'Sandbox dealer');
      final variants = {
        'v': Variant(
          id: 'v',
          name: 'Pipe',
          seriesId: 's',
          mrp: 100,
          createdAt: time,
        ),
      };
      final result = await http.runWithClient(
        () => TallyClient.postSalesVoucher(
          config: config,
          order: order,
          customer: customer,
          lineItems: order.lineItems,
          sellerGstin: '',
          variantsById: variants,
        ),
        () => MockClient((req) async {
          expect(req.url.toString(), config.host);
          expect(req.method, 'POST');
          final doc = XmlDocument.parse(req.body);
          requests.add(doc);
          if (req.body.contains('VoucherByRef')) {
            return http.Response(
              '<ENVELOPE><SVCURRENTCOMPANY>Sandbox &amp; Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
              200,
            );
          }
          if (req.body.contains('AllLedgerNames')) {
            return http.Response(
              '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/>'
              '<LEDGER NAME="SGST"/><LEDGER NAME="IGST"/><LEDGER NAME="Round Off"/></ENVELOPE>',
              200,
            );
          }
          if (req.body.contains('VoucherByMasterId')) {
            final now = DateTime.now();
            final y = now.year.toString().padLeft(4, '0');
            final m = now.month.toString().padLeft(2, '0');
            final d = now.day.toString().padLeft(2, '0');
            return http.Response(
              '<ENVELOPE><SVCURRENTCOMPANY>Sandbox &amp; Co</SVCURRENTCOMPANY>'
              '<VOUCHER><VOUCHERNUMBER>SAFE-1</VOUCHERNUMBER>'
              '<GUID>test-guid</GUID><MASTERID>7</MASTERID>'
              '<PARTYLEDGERNAME>Sandbox dealer</PARTYLEDGERNAME>'
              '<REFERENCE>$reference</REFERENCE>'
              '<VOUCHERTYPENAME>Sales</VOUCHERTYPENAME>'
              '<AMOUNT>118.00</AMOUNT><DATE>$y$m$d</DATE>'
              '</VOUCHER></ENVELOPE>',
              200,
            );
          }
          return http.Response(
            '<RESPONSE><CREATED>1</CREATED><LASTVCHID>7</LASTVCHID></RESPONSE>',
            200,
          );
        }),
      );
      expect(result.success, isTrue, reason: result.error);
      // T10: Voucher posting must NOT call ensureSystemLedgers (AllLedgerNames) or create masters implicitly.
      expect(requests, hasLength(3));
      expect(
        requests.any((doc) => doc.findAllElements('ID').any((e) => e.innerText == 'AllLedgerNames')),
        isFalse,
      );
      for (final request in requests) {
        expect(
          request.findAllElements('SVCURRENTCOMPANY').single.innerText,
          config.companyName,
        );
      }
      final voucher = requests
          .expand((doc) => doc.findAllElements('VOUCHER'))
          .single;
      expect(voucher.getAttribute('ACTION'), 'Create');
      expect(voucher.getElement('REFERENCE')?.innerText, reference);
      final allocation = voucher.findAllElements('BILLALLOCATIONS.LIST').single;
      expect(allocation.getElement('NAME')?.innerText, reference);
      expect(allocation.getElement('BILLTYPE')?.innerText, 'New Ref');
      expect(
        (result.masterId, result.voucherNumber, result.guid),
        ('7', 'SAFE-1', 'test-guid'),
      );
      final bytes = await http.runWithClient(
        () => TallyInvoicePdf.build(
          invoiceNumber: result.voucherNumber!,
          order: order,
          customer: customer,
          lineItems: order.lineItems,
          variantsById: variants,
          settings: const AppSettings(id: 'test', companyName: 'Sandbox & Co'),
        ),
        () => MockClient(
          (_) async => fail('Rendering must not send another request'),
        ),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      final file = File('build/phase0/sold.pdf');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
    },
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'loaded Tally mode shows configured company and invoice action on $platform',
      (tester) async {
        await tester.binding.setSurfaceSize(
          platform == TargetPlatform.windows
              ? const Size(1280, 800)
              : const Size(390, 844),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              roleProvider.overrideWith((ref) => AppRole.accountant),
              invoiceTallyMappingCheckProvider(order.id).overrideWith(
                (ref) async => (dealerMapped: true, unmappedItems: const <String>[]),
              ),
              orderDetailProvider(order.id).overrideWith((ref) async => order),
              tallyConfigProvider.overrideWith((ref) async => config),
              appSettingsProvider.overrideWith(
                (ref) async => const AppSettings(id: 'test', companyName: 'Sandbox & Co'),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(platform: platform),
              home: GenerateInvoiceScreen(orderId: order.id),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Tally · Sandbox & Co'), findsOneWidget);
        expect(find.text('Post to Tally & Finalize Invoice'), findsOneWidget);
        expect(find.text('Generate & Print Invoice'), findsNothing);
      },
    );
  }
}
