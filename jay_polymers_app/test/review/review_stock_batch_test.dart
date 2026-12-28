import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';

void main() {
  test('Control: stock balance with matching explicit unit is valid', () async {
    final rows = await http.runWithClient(
      () => TallyClient.fetchStockSummary('http://127.0.0.1:19000', 'Test Co'),
      () => MockClient((_) async => http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY>'
            '<STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS>'
            '<CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM></ENVELOPE>',
            200,
          )),
    );
    expect(rows.single.closingQty, 37.25);
    expect(rows.single.unit, 'Nos');
  });

  test('N07: stock balance with missing unit is NOT treated as valid sellable stock', () async {
    try {
      final rows = await http.runWithClient(
        () => TallyClient.fetchStockSummary('http://127.0.0.1:19000', 'Test Co'),
        () => MockClient((_) async => http.Response(
              '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY>'
              '<STOCKITEM NAME="Pipe D"><CLOSINGBALANCE>37.25</CLOSINGBALANCE></STOCKITEM></ENVELOPE>',
              200,
            )),
      );
      expect(
        rows.where((r) => r.closingQty.isFinite && r.closingQty >= 0 && (r.unit == null || r.unit!.trim().isEmpty)),
        isEmpty,
        reason: 'N07: unitless closing balance must not be accepted as valid sellable stock',
      );
    } on TallyValidationException {
      // Properly rejected
    }
  });

  test('N08: one malformed stock record does not abort valid records in the same batch', () async {
    final rows = await http.runWithClient(
      () => TallyClient.fetchStockSummary('http://127.0.0.1:19000', 'Test Co'),
      () => MockClient((_) async => http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY>'
            '<STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe B"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>12.3.4 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe C"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>20 Nos</CLOSINGBALANCE></STOCKITEM>'
            '</ENVELOPE>',
            200,
          )),
    );
    expect(rows.map((r) => r.name).toList(), containsAll(['Pipe A', 'Pipe C']));
  });
}
