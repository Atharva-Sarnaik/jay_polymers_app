import 'package:xml/xml.dart';

// A collection works on Tally installations that reject the legacy
// "List of Companies" report. No SVCURRENTCOMPANY is supplied to this query.
const openCompaniesXml = r'''<ENVELOPE><HEADER><VERSION>1</VERSION>
<TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>OpenCompanies</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVEXPORTFORMAT>$$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
<TDL><TDLMESSAGE><COLLECTION NAME="OpenCompanies" ISMODIFY="No">
<TYPE>Company</TYPE><FETCH>NAME, GUID</FETCH></COLLECTION></TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';

XmlDocument parseTallyExport(String body) {
  // Tally emits an XML 1.0 control character before the Primary group.
  final doc = XmlDocument.parse(body.replaceAll(RegExp(r'&#0?4;'), ''));
  final root = doc.rootElement;
  final header = root.getElement('HEADER');
  if (header != null &&
      header.findElements('STATUS').any((e) => e.innerText.trim() != '1')) {
    throw const FormatException('Tally export was unsuccessful.');
  }
  // CMPINFO contains numerical counters named VOUCHER, STOCKITEM, LEDGER etc.
  // They are metadata, never result rows.
  for (final desc
      in root.findElements('BODY').expand((e) => e.findElements('DESC'))) {
    desc.children.removeWhere(
      (e) => e is XmlElement && e.name.local == 'CMPINFO',
    );
  }
  return doc;
}

XmlElement? _nativeCollection(XmlDocument doc) {
  final root = doc.rootElement;
  if (root.name.local != 'ENVELOPE' ||
      root.getElement('HEADER')?.getElement('STATUS')?.innerText.trim() != '1')
    return null;
  final bodies = root.findElements('BODY');
  if (bodies.length != 1) return null;
  final data = bodies.single.findElements('DATA');
  if (data.length != 1 || data.single.childElements.length != 1) return null;
  return data.single.getElement('COLLECTION');
}

List<({String name, String guid})> openCompanies(XmlDocument doc) {
  if (['LINEERROR', 'EXCEPTION', 'ERRORS'].any(
    (tag) => doc.findAllElements(tag).any((e) => e.innerText.trim() != '0'),
  )) {
    throw const FormatException('Tally company export failed.');
  }
  final native = _nativeCollection(doc);
  if (native == null) {
    return [
      for (final e in doc.findAllElements('COMPANYNAME'))
        if (e.innerText.trim().isNotEmpty) (name: e.innerText.trim(), guid: ''),
    ];
  }
  return [
    for (final e in native.findElements('COMPANY'))
      (
        name: (e.getAttribute('NAME') ?? e.getElement('NAME')?.innerText ?? '')
            .trim(),
        guid: (e.getElement('GUID')?.innerText ?? '').trim(),
      ),
  ];
}

/// Native collection exports omit the company fields. Accept only an
/// independently identified, single open company at the same endpoint.
/// The caller still validates all returned identity fields for conflicts.
Future<void> bindNativeExport(
  XmlDocument doc,
  Future<XmlDocument> Function() identify,
) async {
  final native = _nativeCollection(doc);
  final bills =
      doc.rootElement.findElements('BILLFIXED').isNotEmpty &&
      doc.rootElement.findElements('BILLCL').isNotEmpty;
  if (native == null && !bills) return;
  // Explicitly tagged exports are validated as supplied. Never fill in
  // missing fields on a partially identified or contradictory response.
  if (['SVCURRENTCOMPANY','COMPANYNAME','SVCURRENTCOMPANYGUID','COMPANYGUID']
      .any((tag) => doc.findAllElements(tag).isNotEmpty)) return;
  final identity = await identify();
  final companies = openCompanies(identity);
  if (_nativeCollection(identity) == null ||
      companies.length != 1 ||
      companies.single.name.isEmpty ||
      companies.single.guid.isEmpty) {
    throw const FormatException('Cannot verify a unique open Tally company.');
  }
  final co = companies.single;
  for (final entry in {
    'SVCURRENTCOMPANY': co.name,
    'SVCURRENTCOMPANYGUID': co.guid,
  }.entries) {
    doc.rootElement.children.add(
      XmlElement(XmlName(entry.key), [], [XmlText(entry.value)]),
    );
  }
}

bool verifiedEmptyVoucherSearch(XmlDocument doc) {
  final root = doc.rootElement;
  if (root.name.local != 'ENVELOPE' || root.findElements('BODY').length != 1)
    return false;
  final body = root.getElement('BODY')!;
  if (body.findElements('DATA').length != 1) return false;
  final data = body.getElement('DATA')!;
  final collection = _nativeCollection(doc);
  if (collection != null)
    return collection.childElements.isEmpty &&
        collection.innerText.trim().isEmpty;
  return root.getElement('HEADER') == null &&
      data.childElements.isEmpty &&
      data.innerText.trim().isEmpty;
}
