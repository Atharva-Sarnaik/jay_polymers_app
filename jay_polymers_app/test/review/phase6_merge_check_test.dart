import 'dart:io';
import 'package:xml/xml.dart';
import 'package:jay_polymers_app/core/tally/export_context.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Native Tally metadata never counts as vouchers or stock', () async {
    String collection(String rows) =>
        '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER>'
        '<BODY><DESC><CMPINFO><VOUCHER>6</VOUCHER><STOCKITEM>8</STOCKITEM></CMPINFO></DESC>'
        '<DATA><COLLECTION>$rows</COLLECTION></DATA></BODY></ENVELOPE>';
    final empty = parseTallyExport(collection(''));
    expect(empty.findAllElements('VOUCHER'), isEmpty);
    expect(empty.findAllElements('STOCKITEM'), isEmpty);
    expect(verifiedEmptyVoucherSearch(empty), isTrue);
    expect(
      verifiedEmptyVoucherSearch(parseTallyExport(collection('<LEDGER/>'))),
      isFalse,
    );
    const company = '<COMPANY NAME="Sandbox"><GUID>test-guid</GUID></COMPANY>';
    await expectLater(
      bindNativeExport(
        empty,
        () async => parseTallyExport(collection(company + company)),
      ),
      throwsFormatException,
    );
    await bindNativeExport(
      empty,
      () async => parseTallyExport(collection(company)),
    );
    expect(
      empty.findAllElements('SVCURRENTCOMPANY').single.innerText,
      'Sandbox',
    );
    expect(
      empty.findAllElements('SVCURRENTCOMPANYGUID').single.innerText,
      'test-guid',
    );
    expect(
      () => parseTallyExport(
        '<ENVELOPE><HEADER><STATUS>0</STATUS></HEADER></ENVELOPE>',
      ),
      throwsFormatException,
    );
  });

  test(
    'Empty voucher body or conflicting buyer company cannot reach Create',
    () async {
      final results = <String, bool>{};
      for (final scenario in ['emptyBody', 'ledgerGuid', 'valid']) {
        final events = <String>[];
        final seenXml = <String>[];
        const cfg = TallyConfig(
          id: 'cfg',
          host: 'http://127.0.0.1:19000',
          companyName: 'Sandbox Co',
          companyGuid: 'expected',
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

        await http.runWithClient(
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
              expect(req.body, contains('LEDGERENTRIES.*'));
              expect(req.body, isNot(contains('ALLLEDGERENTRIES.*')));
              return http.Response(
                '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><COMPANYGUID>expected</COMPANYGUID><BODY>${scenario == "emptyBody" ? "" : "<DATA/>"}</BODY></ENVELOPE>',
                200,
              );
            }
            if (req.body.contains('SundryDebtorsCollection')) {
              events.add('ledger');
              return http.Response(
                '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><COMPANYGUID>${scenario == "ledgerGuid" ? "wrong" : "expected"}</COMPANYGUID><LEDGER NAME="Dealer A"><ISBILLWISEON>${scenario == "no bill" ? "No" : "Yes"}</ISBILLWISEON></LEDGER></ENVELOPE>',
                200,
              );
            }
            events.add('create');
            throw const SocketException('Lost reply');
          }),
        );
        results[scenario] = events.contains('create');
      }
      expect(results, {'emptyBody': false, 'ledgerGuid': false, 'valid': true});
    },
  );
}
