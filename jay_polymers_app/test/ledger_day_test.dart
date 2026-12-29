import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/ledger_day.dart';
import 'package:xml/xml.dart';

void main() {
  const evidence = {
    'date': '20261228',
    'company': 'Co',
    'guid': 'sale',
    'reference': 'R',
    'number': '6',
    'amount': 11800,
    'type': 'Sales',
    'party': 'Buyer',
  };
  String row(
    String id,
    String amount, {
    String party = 'Buyer',
    String flag = 'No',
    String prefix = '',
  }) =>
      '<VOUCHER><DATE>20261228</DATE><ISCANCELLED>$flag</ISCANCELLED><ISOPTIONAL>No</ISOPTIONAL><GUID>$id</GUID>'
      '<REFERENCE>R</REFERENCE><VOUCHERNUMBER>6</VOUCHERNUMBER><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME>'
      '<${prefix}LEDGERENTRIES.LIST><LEDGERNAME>$party</LEDGERNAME><AMOUNT>$amount</AMOUNT></${prefix}LEDGERENTRIES.LIST></VOUCHER>';
  final sale = row('sale', '-118.00');
  final all =
      sale +
      row('other', '-118') +
      row('a', '1.01', prefix: 'ALL') +
      row('b', '116.99', prefix: 'ALL') +
      row('different', '-20', party: 'Other') +
      row('void', '-20', flag: 'Yes') +
      row('draft', '-20').replaceAll('ISOPTIONAL>No', 'ISOPTIONAL>Yes');
  Map<String, dynamic> compute(String xml) => reconcileLedgerDay(
    XmlDocument.parse('<COLLECTION>$xml</COLLECTION>'),
    (opening: -20000, closing: -8200),
    'co',
    'l',
    evidence,
  );
  test(
    'all posted same-day debits and credits, signed opening and exact paise',
    () {
      final d = compute(all);
      expect(d['debit'], 23600);
      expect(d['credit'], 11800);
      expect(d['closing'], -8200);
    },
  );
  test('Tally debit sign and ledger identity', () {
    final doc = XmlDocument.parse(
      '<LEDGER NAME="Buyer"><GUID>l</GUID><OPENINGBALANCE>-2.01</OPENINGBALANCE><CLOSINGBALANCE>0.00</CLOSINGBALANCE></LEDGER>',
    );
    expect(ledgerBalances(doc, 'Buyer', 'l'), (opening: 201, closing: 0));
    expect(() => ledgerBalances(doc, 'Buyer', 'wrong'), throwsFormatException);
  });
  for (final entry in {
    'duplicate': all + sale,
    'missing invoice': all.replaceFirst('sale', 'x'),
    'wrong date': all.replaceFirst('20261228', '20261229'),
    'wrong amount': all.replaceFirst('-118.00', '-100.00'),
    'missing receipt': all.replaceFirst('116.99', '0'),
    'bad precision': all.replaceFirst('1.01', '1.001'),
    'wrong reference': all.replaceFirst('>R<', '>X<'),
  }.entries) {
    test(
      'reject ${entry.key}',
      () => expect(() => compute(entry.value), throwsFormatException),
    );
  }
}
