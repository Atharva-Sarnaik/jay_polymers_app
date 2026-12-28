import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/invoice_readback.dart';
import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = 'abcdef12-1111-2222-3333-444444444444';
  const xml =
      '''<ENVELOPE><SVCURRENTCOMPANY>Sandbox</SVCURRENTCOMPANY><VOUCHER>
  <ISCANCELLED>No</ISCANCELLED><PARTYLEDGERNAME>Dealer</PARTYLEDGERNAME>
  <VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><DATE>20261001</DATE>
  <GUID>external</GUID><MASTERID>1</MASTERID><VOUCHERNUMBER>INV-56</VOUCHERNUMBER>
  <REFERENCE>ORD-$id</REFERENCE><AMOUNT>118.00</AMOUNT>
  <LEDGERENTRIES.LIST><LEDGERNAME>Dealer</LEDGERNAME><AMOUNT>-118.00</AMOUNT>
  <BILLALLOCATIONS.LIST><NAME>ORD-$id</NAME><BILLTYPE>New Ref</BILLTYPE>
  <AMOUNT>-118.00</AMOUNT></BILLALLOCATIONS.LIST></LEDGERENTRIES.LIST>
  <LEDGERENTRIES.LIST><LEDGERNAME>IGST</LEDGERNAME><AMOUNT>18</AMOUNT></LEDGERENTRIES.LIST>
  <ALLINVENTORYENTRIES.LIST><STOCKITEMNAME>Pipe</STOCKITEMNAME>
  <ACTUALQTY>3 Nos</ACTUALQTY><BILLEDQTY>3 Nos</BILLEDQTY><AMOUNT>100</AMOUNT>
  <ACCOUNTINGALLOCATIONS.LIST><LEDGERNAME>Sales GST</LEDGERNAME><AMOUNT>100</AMOUNT>
  </ACCOUNTINGALLOCATIONS.LIST></ALLINVENTORYENTRIES.LIST></VOUCHER></ENVELOPE>''';
  test('Full reference, line, allocation and tax are exported separately', () {
    final data = invoiceEvidence(XmlDocument.parse(xml));
    expect(data['bill'], 'ORD-$id');
    expect(data['number'], 'INV-56');
    expect(data['bill_amount'], 11800);
    expect(data['taxes'], {'IGST': 1800});
    expect(data['lines'].single['paise'], 10000);
  });
  test(
    'Reject missing identity, cancellation, duplicates and inconsistent allocations',
    () {
      for (final bad in [
        xml.replaceFirst('INV-56', ''),
        xml.replaceFirst('>No<', '>Yes<'),
        xml.replaceFirst('New Ref', 'On Account'),
        xml.replaceFirst('>100<', '>101<'),
        xml.replaceFirst('</ENVELOPE>', '<VOUCHER/></ENVELOPE>'),
        xml.replaceFirst('Sandbox', ''),
      ]) {
        expect(
          () => invoiceEvidence(XmlDocument.parse(bad)),
          throwsA(anything),
        );
      }
    },
  );
  test(
    'Bill-wise ledger and accepted lease precede Create, lost reply never retries',
    () async {
      for (final scenario in ['no bill', 'expired', 'timeout']) {
        final events = <String>[];
        final seenXml = <String>[];
        const cfg = TallyConfig(
          id: 'cfg',
          host: 'http://127.0.0.1:19000',
          companyName: 'Sandbox Co',
          salesLedgerName: 'Sales GST',
          cgstLedgerName: 'CGST',
          sgstLedgerName: 'SGST',
          igstLedgerName: 'IGST',
          roundOffLedgerName: 'Round Off',
          isEnabled: true,
          issuerMode: 'TALLY',
        );
        final order = Order(
          id: '12345678-1111-1111-1111-111111111111',
          customerId: 'c1',
          status: 'CHIT_CREATED',
          taxablePaise: 10000,
          cgstPaise: 900,
          sgstPaise: 900,
          igstPaise: 0,
          totalTaxPaise: 1800,
          roundOffPaise: 0,
          payablePaise: 11800,
          taxRegime: 'LOCAL',
          invoicedAt: DateTime(2026, 6, 1),
          createdAt: DateTime(2026, 6, 1),
          updatedAt: DateTime(2026, 6, 1),
        );
        final line = OrderLineItem(
          id: 'l1',
          orderId: order.id,
          variantId: 'v1',
          qty: 1,
          mrpSnapshot: 100,
          gstRatePct: 18,
          lineTaxablePaise: 10000,
          lineTaxPaise: 1800,
          lineTotalPaise: 11800,
          variantName: 'Pipe 1',
          unitSnapshot: 'Nos',
        );
        final variant = Variant(
          id: 'v1',
          seriesId: 's1',
          name: 'Pipe 1',
          mrp: 100,
          tallyStockItemName: 'Pipe 1',
          tallyUnit: 'Nos',
          createdAt: DateTime(2026),
        );

        final res = await http.runWithClient(
          () => TallyClient.postSalesVoucher(
            authorizeSend: () async {
              events.add('authorize');
              if (scenario == 'expired') throw StateError('Expired lease');
            },
            config: cfg,
            order: order,
            customer: const Customer(
              id: 'c1',
              name: 'Dealer A',
              tallyLedgerName: 'Dealer A',
            ),
            lineItems: [line],
            variantsById: {'v1': variant},
            sellerGstin: '27ABCDE1234F1Z5',
          ),
          () => MockClient((req) async {
            seenXml.add(req.body);
            if (req.body.contains('VoucherByRef')) {
              return http.Response(
                '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
                200,
              );
            }
            if (req.body.contains('SundryDebtorsCollection')) {
              events.add('ledger');
              return http.Response(
                '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><LEDGER NAME="Dealer A"><ISBILLWISEON>${scenario == "no bill" ? "No" : "Yes"}</ISBILLWISEON></LEDGER></ENVELOPE>',
                200,
              );
            }
            events.add('create');
            throw const SocketException('Lost reply');
          }),
        );
        expect(res.success, isFalse);
        expect(events, [
          'ledger',
          if (scenario != 'no bill') 'authorize',
          if (scenario == 'timeout') 'create',
        ]);
        expect(res.uncertain, scenario == 'timeout');
        if (scenario == 'timeout') {
          expect(
            seenXml.last,
            contains('<REFERENCE>ORD-${order.id.toUpperCase()}</REFERENCE>'),
          );
          expect(
            seenXml.last,
            contains(
              '<NAME>ORD-${order.id.toUpperCase()}</NAME><BILLTYPE>New Ref</BILLTYPE>',
            ),
          );
          expect(seenXml.last, contains('<DATE>20260601</DATE>'));
        }
      }
    },
  );
  test(
    'Both invoice modes preserve identifiers, fractional rates and long multi-page lines',
    () async {
      final date = DateTime(2026, 10, 1);
      final order = Order(
        id: id,
        customerId: 'buyer',
        status: 'DISCOUNTED',
        createdAt: date,
        updatedAt: date,
        taxablePaise: 400000,
        totalTaxPaise: 72000,
        payablePaise: 472000,
        igstPaise: 72000,
        taxRegime: 'INTERSTATE',
      );
      const buyer = Customer(id: 'buyer', name: 'Dealer', address: 'पुणे');
      const settings = AppSettings(
        id: 's',
        companyName: 'Test Seller',
        sellerAddress: 'Mumbai',
        sellerPhone: '0123456789',
        sellerGstin: '27AAAAA0000A1Z5',
        invoiceTerms: 'Payment in 15 days',
      );
      final lines = List.generate(
        40,
        (i) => OrderLineItem(
          id: '$i',
          orderId: id,
          variantId: id,
          qty: 3,
          mrpSnapshot: 40,
          variantName:
              'Heavy duty water supply pipe with reinforced connection $i',
          seriesName: 'Series 91',
          lineTaxablePaise: 10000,
          gstRatePct: 18,
        ),
      );
      final model = TallyInvoicePdf.computeDisplayModel(
        order: order,
        customer: buyer,
        lineItems: lines,
        variantsById: {},
        sellerGstin: settings.sellerGstin,
      );
      expect(model.rows.first[1], contains(id));
      expect(model.rows.first[1], contains('Series 91'));
      expect(model.rows.first[5], '33.3333');
      for (final standalone in [true, false]) {
        final pdf = await TallyInvoicePdf.build(
          order: order,
          customer: buyer,
          lineItems: lines,
          variantsById: {},
          invoiceNumber: 'INV-56',
          invoiceDate: date,
          standalone: standalone,
          settings: settings,
        );
        expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
        final dir = Platform.environment['JP_INVOICE_SAMPLE_DIR'];
        if (dir != null) {
          await File('$dir/sample-$standalone.pdf').writeAsBytes(pdf);
        }
      }
    },
  );
}
