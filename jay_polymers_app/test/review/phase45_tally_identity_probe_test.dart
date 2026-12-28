import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  for (final mode in [
    'exact',
    'missing_guid',
    'different_requested_company',
    'blank_requested_company',
  ]) {
    test('Direct stock identity $mode', () async {
      final gw = TallyGateway.forConfig(
        TallyConfig(
          id: 'c1',
          host: 'http://127.0.0.1:19000',
          companyName: 'Sandbox Co',
          companyGuid: 'guid-A',
          isEnabled: true,
        ),
      );
      final company = mode == 'different_requested_company'
          ? 'Another Co'
          : mode == 'blank_requested_company'
          ? '  '
          : 'Sandbox Co';
      final xml =
          '<ENVELOPE><SVCURRENTCOMPANY>$company</SVCURRENTCOMPANY>' +
          (mode == 'exact'
              ? '<SVCURRENTCOMPANYGUID>guid-A</SVCURRENTCOMPANYGUID>'
              : '') +
          '<STOCKITEM NAME="Pipe"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>5 Nos</CLOSINGBALANCE></STOCKITEM></ENVELOPE>';
      try {
        final rows = await http.runWithClient(
          () => gw.fetchStockSummary(company),
          () => MockClient((r) async => http.Response(xml, 200)),
        );
        if (mode == 'exact') {
          expect(rows.single.closingQty, 5);
        } else {
          expect(rows, isEmpty);
        }
      } on TallyValidationException {
        if (mode == 'exact') rethrow;
      }
    });
  }
}
