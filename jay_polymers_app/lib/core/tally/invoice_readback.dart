import 'package:xml/xml.dart';

/// Convert the actual exported voucher into the evidence checked by PostgreSQL.
/// Missing, duplicate or malformed fields cannot count as confirmation.
Map<String, dynamic> invoiceEvidence(XmlDocument doc) {
  String field(XmlElement e, String name) {
    final value = e.findElements(name).single.innerText.trim();
    if (value.isEmpty) throw FormatException('Missing $name');
    return value;
  }

  int money(XmlElement e) {
    final value = field(e, 'AMOUNT');
    if (!RegExp(r'^-?\d+(\.\d{1,2})?$').hasMatch(value)) {
      throw const FormatException('Invalid voucher amount');
    }
    return (double.parse(value) * 100).round();
  }

  final company = [
    ...doc.findAllElements('SVCURRENTCOMPANY'),
    ...doc.findAllElements('COMPANYNAME'),
  ].map((e) => e.innerText.trim()).toSet().single;
  if (company.isEmpty) throw const FormatException('Company missing');
  final voucher = doc.findAllElements('VOUCHER').single;
  if (field(voucher, 'ISCANCELLED').toLowerCase() != 'no') {
    throw const FormatException('Cancelled voucher');
  }
  final party = field(voucher, 'PARTYLEDGERNAME');
  final ledgers = [
    ...voucher.findElements('LEDGERENTRIES.LIST'),
    ...voucher.findElements('ALLLEDGERENTRIES.LIST'),
  ];
  final buyer = ledgers.singleWhere((e) => field(e, 'LEDGERNAME') == party);
  if (money(voucher).abs() != -money(buyer)) {
    throw const FormatException('Voucher total mismatch');
  }
  final bill = buyer.findElements('BILLALLOCATIONS.LIST').single;
  if (field(bill, 'BILLTYPE') != 'New Ref') {
    throw const FormatException('Expected a new bill allocation');
  }
  final taxes = <String, int>{};
  for (final ledger in ledgers.where((e) => e != buyer)) {
    final name = field(ledger, 'LEDGERNAME');
    if (taxes.containsKey(name)) {
      throw const FormatException('Duplicate tax ledger');
    }
    taxes[name] = money(ledger);
  }
  final lines = voucher.findElements('ALLINVENTORYENTRIES.LIST').map((line) {
    final qty = RegExp(
      r'^(\d+)(?:\.0+)?\s+(.+)$',
    ).firstMatch(field(line, 'BILLEDQTY'))!;
    final sale = line.findElements('ACCOUNTINGALLOCATIONS.LIST').single;
    if (money(line) != money(sale) ||
        field(line, 'ACTUALQTY') != field(line, 'BILLEDQTY')) {
      throw const FormatException('Inventory allocation mismatch');
    }
    return {
      'item': field(line, 'STOCKITEMNAME'),
      'qty': int.parse(qty[1]!),
      'unit': qty[2],
      'paise': money(line),
      'sales': field(sale, 'LEDGERNAME'),
    };
  }).toList();
  return {
    'company': company,
    'party': party,
    'bill': field(bill, 'NAME'),
    'bill_amount': -money(bill),
    'type': field(voucher, 'VOUCHERTYPENAME'),
    'reference': field(voucher, 'REFERENCE'),
    'date': field(voucher, 'DATE'),
    'guid': field(voucher, 'GUID'),
    'master': field(voucher, 'MASTERID'),
    'number': field(voucher, 'VOUCHERNUMBER'),
    'amount': -money(buyer),
    'taxes': taxes,
    'lines': lines,
  };
}
