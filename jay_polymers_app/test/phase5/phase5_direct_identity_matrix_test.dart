import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  const host = 'http://127.0.0.1:19000';
  const company = 'Sandbox Co';
  const guid = '11111111-2222-3333-4444-555555555555';

  Future<T> withMockXml<T>(String xml, Future<T> Function() fn) {
    return http.runWithClient(
      fn,
      () => MockClient((_) async => http.Response(xml, 200)),
    );
  }

  test('G03 direct reads reject missing, wrong, conflicting, and GUID-mismatched company identity', () async {
    final ops = <String, Future<Object?> Function()>{
      'fetchStockSummaryBatch': () => TallyClient.fetchStockSummaryBatch(host, company, expectedCompanyGuid: guid),
      'fetchLedgers': () => TallyClient.fetchLedgers(host, company, expectedCompanyGuid: guid),
      'fetchStockItems': () => TallyClient.fetchStockItems(host, company, expectedCompanyGuid: guid),
      'fetchPendingBills': () => TallyClient.fetchPendingBills(host, company, expectedCompanyGuid: guid),
      'findVoucherByReference': () => TallyClient.findVoucherByReference(host, company, 'ORD-1', expectedCompanyGuid: guid),
      'fetchVoucherByMasterId': () => TallyClient.fetchVoucherByMasterId(host, company, '7', expectedCompanyGuid: guid),
    };

    final badEnvelopes = <String, String>{
      'missing_company': '<ENVELOPE><BODY><DATA/></BODY></ENVELOPE>',
      'wrong_company': '<ENVELOPE><SVCURRENTCOMPANY>Other Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
      'conflicting_companies':
          '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><COMPANYNAME>Other Co</COMPANYNAME><BODY><DATA/></BODY></ENVELOPE>',
      'guid_mismatch':
          '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><SVCURRENTCOMPANYGUID>wrong-guid</SVCURRENTCOMPANYGUID><BODY><DATA/></BODY></ENVELOPE>',
      'ambiguous_guids':
          '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><SVCURRENTCOMPANYGUID>$guid</SVCURRENTCOMPANYGUID><COMPANYGUID>other-guid</COMPANYGUID><BODY><DATA/></BODY></ENVELOPE>',
      'line_error': '<ENVELOPE><LINEERROR>Company not open</LINEERROR></ENVELOPE>',
      'exception': '<ENVELOPE><EXCEPTION>Bad request</EXCEPTION></ENVELOPE>',
      'errors_nonzero': '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><ERRORS>1</ERRORS></ENVELOPE>',
      'errors_malformed': '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><ERRORS>oops</ERRORS></ENVELOPE>',
    };

    for (final op in ops.entries) {
      for (final env in badEnvelopes.entries) {
        await expectLater(
          () => withMockXml(env.value, op.value),
          throwsA(isA<TallyValidationException>()),
          reason: '${op.key} must reject ${env.key}',
        );
      }
    }
  });

  test('G03 duplicate identical company tags normalize and accept valid mixed stock batch', () async {
    const xml = '''
<ENVELOPE>
  <SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>
  <COMPANYNAME>sandbox co</COMPANYNAME>
  <SVCURRENTCOMPANYGUID>$guid</SVCURRENTCOMPANYGUID>
  <COMPANYGUID>$guid</COMPANYGUID>
  <STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM>
  <STOCKITEM NAME="Pipe B"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>12.3.4 Nos</CLOSINGBALANCE></STOCKITEM>
  <STOCKITEM NAME="Pipe C"><CLOSINGBALANCE>10</CLOSINGBALANCE></STOCKITEM>
  <STOCKITEM NAME="Pipe D"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>-2.5 Nos</CLOSINGBALANCE></STOCKITEM>
</ENVELOPE>''';

    final batch = await withMockXml(
      xml,
      () => TallyClient.fetchStockSummaryBatch(host, company, expectedCompanyGuid: guid),
    );
    expect(batch.validItems.map((i) => i.name).toList(), ['Pipe A', 'Pipe D']);
    expect(batch.quarantinedItems.map((i) => i.name).toList(), ['Pipe B', 'Pipe C']);
  });

  test('G03 mixed stock batch with missing company rejects the ENTIRE batch', () async {
    const xml = '''
<ENVELOPE>
  <STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM>
  <STOCKITEM NAME="Pipe B"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>20 Nos</CLOSINGBALANCE></STOCKITEM>
</ENVELOPE>''';
    await expectLater(
      () => withMockXml(xml, () => TallyClient.fetchStockSummaryBatch(host, company)),
      throwsA(isA<TallyValidationException>()),
    );
  });

  test('G03 DirectTallyGateway forwards configured companyGuid and rejects mismatch', () async {
    final cfg = TallyConfig(
      id: 'c1',
      host: host,
      companyName: company,
      companyGuid: guid,
      isEnabled: true,
      workerModeEnabled: false,
      directClientTallyDisabled: false,
    );
    final gw = TallyGateway.forConfig(cfg);
    expect(gw, isA<DirectTallyGateway>());

    const wrongGuidXml =
        '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
        '<SVCURRENTCOMPANYGUID>different-guid</SVCURRENTCOMPANYGUID>'
        '<STOCKITEM NAME="Pipe"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>5 Nos</CLOSINGBALANCE></STOCKITEM></ENVELOPE>';
    await expectLater(
      () => withMockXml(wrongGuidXml, () => gw.fetchStockSummary(company)),
      throwsA(isA<TallyValidationException>()),
    );
  });

  test('G03 payment preview returns error and zero proposals when company identity is missing', () async {
    final cfg = TallyConfig(
      id: 'c1',
      host: host,
      companyName: company,
      companyGuid: guid,
      isEnabled: true,
    );
    final res = await withMockXml(
      '<ENVELOPE><BILLFIXED><BILLREF>INV-1</BILLREF><BILLPARTY>Dealer A</BILLPARTY></BILLFIXED><BILLCL>100.00</BILLCL></ENVELOPE>',
      () => TallyPaymentSyncService.syncPayments(cfg),
    );
    expect(res.previewOnly, isTrue);
    expect(res.error, isNotNull);
    expect(res.checkedCount, 0);
    expect(res.wouldMarkPaid, 0);
    expect(res.discrepancies, 0);
    expect(res.markedPaid, 0);
  });

  test('G03 company-list discovery tolerates multiple open companies while rejecting wrong active company', () async {
    const multiOpen = '''
<ENVELOPE>
  <BODY>
    <DATA>
      <COMPANYNAME>Other Co</COMPANYNAME>
      <COMPANYNAME>Sandbox Co</COMPANYNAME>
    </DATA>
  </BODY>
</ENVELOPE>''';
    final ok = await withMockXml(multiOpen, () => TallyClient.testConnection(host, company));
    expect(ok.connected, isTrue, reason: ok.message);
    expect(ok.activeCompany, company);

    const wrongOpen = '<ENVELOPE><BODY><DATA><COMPANYNAME>Other Co</COMPANYNAME></DATA></BODY></ENVELOPE>';
    final bad = await withMockXml(wrongOpen, () => TallyClient.testConnection(host, company));
    expect(bad.connected, isFalse);
  });
}
