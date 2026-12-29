import 'package:xml/xml.dart';

String _field(XmlElement e, String key) {
  final value = e.findElements(key).single.innerText.trim();
  if (value.isEmpty) throw FormatException('Missing $key');
  return value;
}

int _money(String value) {
  final m = RegExp(r'^(-?)(\d{1,14})(?:\.(\d{1,2}))?$').firstMatch(value);
  if (m == null) throw const FormatException('Invalid ledger amount');
  final n = int.parse(m[2]!) * 100 + int.parse((m[3] ?? '').padRight(2, '0'));
  return m[1] == '-' ? -n : n;
}

({int opening, int closing}) ledgerBalances(
  XmlDocument doc,
  String party,
  String guid,
) {
  final ledger = doc
      .findAllElements('LEDGER')
      .singleWhere((e) => e.getAttribute('NAME')?.trim() == party);
  if (guid.isEmpty || _field(ledger, 'GUID') != guid) {
    throw const FormatException('Ledger mismatch');
  }
  // Native Tally exports represent debits with a minus sign.
  return (
    opening: -_money(_field(ledger, 'OPENINGBALANCE')),
    closing: -_money(_field(ledger, 'CLOSINGBALANCE')),
  );
}

Map<String, dynamic> reconcileLedgerDay(
  XmlDocument vouchers,
  ({int opening, int closing}) balances,
  String companyGuid,
  String ledgerGuid,
  Map<String, dynamic> evidence,
) {
  var debit = 0, credit = 0, matched = 0;
  final seen = <String>{};
  for (final v in vouchers.findAllElements('VOUCHER')) {
    if (_field(v, 'DATE') != evidence['date']) {
      throw const FormatException('Wrong ledger date');
    }
    final flags = [_field(v, 'ISCANCELLED'), _field(v, 'ISOPTIONAL')];
    if (flags.contains('Yes')) continue;
    if (flags.any((f) => f != 'No')) {
      throw const FormatException('Unknown voucher status');
    }
    final id = _field(v, 'GUID');
    if (!seen.add(id)) throw const FormatException('Duplicate voucher');
    var net = 0;
    for (final row in v.childElements.where(
      (e) => const {
        'LEDGERENTRIES.LIST',
        'ALLLEDGERENTRIES.LIST',
      }.contains(e.name.local),
    )) {
      if (_field(row, 'LEDGERNAME') != evidence['party']) continue;
      final n = _money(_field(row, 'AMOUNT'));
      net -= n;
      if (n < 0) {
        debit -= n;
      } else {
        credit += n;
      }
    }
    if (id == evidence['guid']) {
      if (net <= 0 ||
          net != evidence['amount'] ||
          _field(v, 'REFERENCE') != evidence['reference'] ||
          _field(v, 'VOUCHERNUMBER') != evidence['number'] ||
          _field(v, 'VOUCHERTYPENAME') != evidence['type']) {
        throw const FormatException('Invoice mismatch');
      }
      matched++;
    }
  }
  if (matched != 1 || balances.opening + debit - credit != balances.closing) {
    throw const FormatException('Ledger day does not reconcile');
  }
  return {
    'company': evidence['company'],
    'company_guid': companyGuid,
    'ledger_guid': ledgerGuid,
    'date': evidence['date'],
    'invoice': evidence['amount'],
    'voucher_guid': evidence['guid'],
    'opening': balances.opening,
    'closing': balances.closing,
    'debit': debit,
    'credit': credit,
  };
}
