import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';

void main(){
  for (final balance in ['37.25 Nos','12.3.4 Nos','3 Box','1,2,3 Nos']){
    test('Tally closing quantity, base Nos, input $balance',() async {
      final valid=balance=='37.25 Nos';
      try {
        final rows=await http.runWithClient(
          ()=>TallyClient.fetchStockSummary('http://127.0.0.1:19000','Test Co'),
          ()=>MockClient((r)async=>http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY>'
            '<STOCKITEM NAME="Pipe"><BASEUNITS>Nos</BASEUNITS>'
            '<CLOSINGBALANCE>$balance</CLOSINGBALANCE></STOCKITEM></ENVELOPE>',200)));
        if(valid){
          expect(rows.single.closingQty,37.25);
        }else{
          expect(rows.where((r)=>r.closingQty.isFinite && r.closingQty>=0).map((r)=>r.closingQty),isEmpty,
            reason:'Do not return a usable stock quantity from invalid or conflicting XML');
        }
      }on TallyValidationException{
        if(valid) rethrow;
      }
    });
  }
}
