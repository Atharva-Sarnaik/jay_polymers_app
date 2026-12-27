import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:xml/xml.dart';
import '../config/app_config.dart';
import '../../shared/models/models.dart';

class TallyConnectionResult {
  final bool connected;
  final String? activeCompany;
  final String message;

  const TallyConnectionResult({
    required this.connected,
    this.activeCompany,
    required this.message,
  });
}

class TallyLedger {
  final String name;
  final String? guid;
  final String? gstin;
  final String? phone;

  const TallyLedger({
    required this.name,
    this.guid,
    this.gstin,
    this.phone,
  });
}

class TallyStockItem {
  final String name;
  final String? guid;
  final String? baseUnits;
  final String? hsnCode;

  const TallyStockItem({
    required this.name,
    this.guid,
    this.baseUnits,
    this.hsnCode,
  });
}

class TallyImportResult {
  final bool success;
  final int created;
  final int altered;
  final String? masterId;
  final String? error;

  const TallyImportResult({
    required this.success,
    this.created = 0,
    this.altered = 0,
    this.masterId,
    this.error,
  });
}

class TallyValidationException implements Exception {
  final String message;
  const TallyValidationException(this.message);
  @override
  String toString() => message;
}

class TallyVoucherResult {
  final bool success;
  final bool uncertain;
  final String? voucherNumber;
  final String? masterId;
  final String? guid;
  final String? error;

  const TallyVoucherResult({
    required this.success,
    this.uncertain = false,
    this.voucherNumber,
    this.masterId,
    this.guid,
    this.error,
  });
}

class TallyPendingBill {
  final String billRef;
  final String partyName;
  final double pendingAmount;

  const TallyPendingBill({
    required this.billRef,
    required this.partyName,
    required this.pendingAmount,
  });
}

class TallyStockBalance {
  final String name;
  final double closingQty;
  final String? unit;

  const TallyStockBalance({
    required this.name,
    required this.closingQty,
    this.unit,
  });
}

class TallyClient {
  TallyClient._();

  static const Duration _timeout = Duration(seconds: 25);
  static final Map<String, Future<TallyVoucherResult>> _inFlightPosts = {};

  /// Parses Tally stock balance strings like "120.00 Nos" or "-5.00 Pcs" into a double.
  /// Throws [TallyValidationException] if empty or non-numeric.
  static double parseStockClosingQty(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const TallyValidationException('Missing stock closing balance.');
    }
    final match = RegExp(r'^-?[\d,]+(?:\.\d+)?').firstMatch(trimmed);
    if (match == null) {
      throw TallyValidationException('Invalid stock closing balance: "$trimmed"');
    }
    final parsed = double.tryParse(match.group(0)!.replaceAll(',', ''));
    if (parsed == null || !parsed.isFinite) {
      throw TallyValidationException('Invalid numeric stock balance: "$trimmed"');
    }
    return parsed;
  }

  static double _parseStrictMoney(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const TallyValidationException('Missing monetary amount in Tally response.');
    }
    // Strip optional trailing Dr/Cr and commas
    final cleaned = trimmed
        .replaceAll(RegExp(r'\s*(Dr|Cr)\s*$', caseSensitive: false), '')
        .replaceAll(',', '')
        .trim();
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) {
      throw TallyValidationException('Invalid monetary amount: "$trimmed"');
    }
    return parsed.abs();
  }

  static int _parseOptionalNonNegativeInt(XmlDocument doc, String tagName) {
    final elements = doc.findAllElements(tagName).toList();
    if (elements.isEmpty) return 0;
    int? resolved;
    for (final el in elements) {
      final raw = el.innerText.trim();
      final parsed = int.tryParse(raw);
      if (parsed == null || parsed < 0) {
        throw TallyValidationException('Malformed $tagName counter: "$raw"');
      }
      if (resolved != null && resolved != parsed) {
        throw TallyValidationException(
          'Contradictory $tagName counters in Tally response: $resolved vs $parsed',
        );
      }
      resolved = parsed;
    }
    return resolved ?? 0;
  }

  static int _indianFinancialYear(DateTime dt) =>
      dt.month >= 4 ? dt.year : dt.year - 1;

  static int? _parseTallyDateFy(String? rawDate) {
    final clean = rawDate?.trim() ?? '';
    if (clean.isEmpty) return null;
    if (!RegExp(r'^\d{8}$').hasMatch(clean)) {
      throw TallyValidationException('Malformed Tally voucher date: "$clean"');
    }
    final year = int.parse(clean.substring(0, 4));
    final month = int.parse(clean.substring(4, 6));
    final day = int.parse(clean.substring(6, 8));
    if (month < 1 || month > 12 || day < 1 || day > 31) {
      throw TallyValidationException('Invalid Tally voucher date: "$clean"');
    }
    return month >= 4 ? year : year - 1;
  }

  static void _validateResponseEnvelope(
    XmlDocument doc, {
    String? expectedCompany,
  }) {
    final hasEnvelope = doc.findAllElements('ENVELOPE').isNotEmpty;
    final hasResponse = doc.findAllElements('RESPONSE').isNotEmpty;
    final hasAnyChild = doc.rootElement.children.whereType<XmlElement>().isNotEmpty;
    final hasBodyOrData = doc.findAllElements('BODY').isNotEmpty ||
        doc.findAllElements('DATA').isNotEmpty ||
        doc.findAllElements('VOUCHER').isNotEmpty ||
        doc.findAllElements('LEDGER').isNotEmpty ||
        doc.findAllElements('STOCKITEM').isNotEmpty ||
        doc.findAllElements('BILLFIXED').isNotEmpty ||
        doc.findAllElements('IMPORTRESULT').isNotEmpty ||
        doc.findAllElements('CREATED').isNotEmpty ||
        doc.findAllElements('ALTERED').isNotEmpty ||
        doc.findAllElements('IGNORED').isNotEmpty ||
        doc.findAllElements('ERRORS').isNotEmpty ||
        doc.findAllElements('LINEERROR').isNotEmpty ||
        doc.findAllElements('EXCEPTION').isNotEmpty;
    if (hasEnvelope && hasAnyChild && !hasResponse && !hasBodyOrData) {
      throw const TallyValidationException('Incomplete Tally XML response: missing BODY.');
    }

    final lineErrors = doc
        .findAllElements('LINEERROR')
        .map((e) => e.innerText.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (lineErrors.isNotEmpty) {
      throw TallyValidationException(lineErrors.join('; '));
    }

    final exceptions = doc
        .findAllElements('EXCEPTION')
        .map((e) => e.innerText.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (exceptions.isNotEmpty) {
      throw TallyValidationException(exceptions.join('; '));
    }

    final errCount = _parseOptionalNonNegativeInt(doc, 'ERRORS');
    if (errCount > 0) {
      throw TallyValidationException('Tally reported $errCount error(s).');
    }

    if (expectedCompany != null && expectedCompany.trim().isNotEmpty) {
      final respCompanies = [
        ...doc.findAllElements('SVCURRENTCOMPANY'),
        ...doc.findAllElements('COMPANYNAME'),
      ].map((e) => e.innerText.trim()).where((s) => s.isNotEmpty).toList();

      final distinct = respCompanies.map((c) => c.toLowerCase()).toSet();
      if (distinct.length > 1) {
        throw TallyValidationException(
          'Ambiguous Tally company identity in response: ${respCompanies.join(", ")}.',
        );
      }

      if (respCompanies.isNotEmpty &&
          !respCompanies.any(
            (c) => c.toLowerCase() == expectedCompany.trim().toLowerCase(),
          )) {
        throw TallyValidationException(
          'Wrong Tally company: expected "$expectedCompany", got "${respCompanies.first}".',
        );
      }
    }
  }

  static String escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static Future<XmlDocument> _postXml(String host, String xmlPayload) async {
    final uri = Uri.tryParse(host.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw Exception('Invalid Tally host URL: $host');
    }
    if (!AppConfig.target.allowsTally(uri)) {
      throw StateError('Tally connection blocked for this build. Check the environment and test host.');
    }
    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/xml'},
          body: xmlPayload,
        )
        .timeout(_timeout);

    if (response.statusCode != 200) {
      throw Exception('Tally returned HTTP ${response.statusCode}');
    }
    return XmlDocument.parse(response.body);
  }

  static TallyImportResult parseImportResponse(XmlDocument doc) {
    try {
      _validateResponseEnvelope(doc);
      final created = _parseOptionalNonNegativeInt(doc, 'CREATED');
      final altered = _parseOptionalNonNegativeInt(doc, 'ALTERED');
      final ignored = _parseOptionalNonNegativeInt(doc, 'IGNORED');
      final cancelled = _parseOptionalNonNegativeInt(doc, 'CANCELLED');
      final deleted = _parseOptionalNonNegativeInt(doc, 'DELETED');
      final masterId =
          doc.findAllElements('LASTVCHID').firstOrNull?.innerText.trim();

      if (cancelled > 0 || deleted > 0) {
        return TallyImportResult(
          success: false,
          created: created,
          altered: altered,
          error: 'Unexpected import counters (cancelled=$cancelled, deleted=$deleted).',
        );
      }

      if ((created > 0 || altered > 0) && ignored > 0) {
        return TallyImportResult(
          success: false,
          created: created,
          altered: altered,
          error: 'Contradictory Tally import counters: created=$created, altered=$altered, ignored=$ignored.',
        );
      }

      if (created == 0 && altered == 0) {
        return TallyImportResult(
          success: false,
          created: created,
          altered: altered,
          error: ignored > 0
              ? 'Tally ignored $ignored record(s).'
              : 'Tally did not create or alter any record.',
        );
      }

      return TallyImportResult(
        success: true,
        created: created,
        altered: altered,
        masterId: masterId,
      );
    } on TallyValidationException catch (e) {
      return TallyImportResult(success: false, error: e.message);
    }
  }

  /// Verifies TallyPrime / Tally.ERP 9 XML server is reachable and checks open companies.
  static Future<TallyConnectionResult> testConnection(
    String host,
    String expectedCompany,
  ) async {
    const xmlPayload = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Export Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <EXPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>List of Companies</REPORTNAME>
        <STATICVARIABLES>
          <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
        </STATICVARIABLES>
      </REQUESTDESC>
    </EXPORTDATA>
  </BODY>
</ENVELOPE>''';

    try {
      final doc = await _postXml(host, xmlPayload);
      _validateResponseEnvelope(doc);
      final companies = doc
          .findAllElements('COMPANYNAME')
          .map((e) => e.innerText.trim())
          .where((name) => name.isNotEmpty)
          .toList();

      if (companies.isEmpty) {
        return const TallyConnectionResult(
          connected: false,
          message: 'Connected to Tally, but no company is currently open.',
        );
      }

      final matched = expectedCompany.trim().isEmpty ||
          companies.any(
            (c) => c.toLowerCase() == expectedCompany.trim().toLowerCase(),
          );

      return TallyConnectionResult(
        connected: matched,
        activeCompany: companies.first,
        message: matched
            ? 'Connected! Company "${companies.first}" is open and matched.'
            : 'Wrong Tally company open (${companies.join(", ")}); expected "${expectedCompany.trim()}".',
      );
    } on TimeoutException {
      return const TallyConnectionResult(
        connected: false,
        message: 'Connection timed out. Ensure Tally is open with XML Server enabled on port 9000.',
      );
    } catch (e) {
      return TallyConnectionResult(
        connected: false,
        message: 'Could not reach Tally: $e',
      );
    }
  }

  /// Exports all Sundry Debtors ledgers from Tally.
  static Future<List<TallyLedger>> fetchLedgers(
    String host,
    String companyName,
  ) async {
    final safeCompany = escapeXml(companyName);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>SundryDebtorsCollection</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="SundryDebtorsCollection" ISMODIFY="No">
            <TYPE>Ledger</TYPE>
            <CHILDOF>Sundry Debtors</CHILDOF>
            <BELONGSTO>Yes</BELONGSTO>
            <FETCH>NAME, GUID, PARTYGSTIN, LEDGERPHONE</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    return doc.findAllElements('LEDGER').map((el) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      return TallyLedger(
        name: name,
        guid: el.findElements('GUID').firstOrNull?.innerText.trim(),
        gstin: el.findElements('PARTYGSTIN').firstOrNull?.innerText.trim(),
        phone: el.findElements('LEDGERPHONE').firstOrNull?.innerText.trim(),
      );
    }).where((l) => l.name.isNotEmpty).toList();
  }

  /// Exports all Stock Items from Tally.
  static Future<List<TallyStockItem>> fetchStockItems(
    String host,
    String companyName,
  ) async {
    final safeCompany = escapeXml(companyName);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>StockItemsCollection</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="StockItemsCollection" ISMODIFY="No">
            <TYPE>StockItem</TYPE>
            <FETCH>NAME, GUID, BASEUNITS, HSNCODE</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    return doc.findAllElements('STOCKITEM').map((el) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      return TallyStockItem(
        name: name,
        guid: el.findElements('GUID').firstOrNull?.innerText.trim(),
        baseUnits: el.findElements('BASEUNITS').firstOrNull?.innerText.trim(),
        hsnCode: el.findElements('HSNCODE').firstOrNull?.innerText.trim(),
      );
    }).where((s) => s.name.isNotEmpty).toList();
  }

  /// Creates a Sundry Debtors ledger in Tally for [customer].
  static Future<TallyImportResult> upsertCustomerLedger(
    String host,
    String companyName,
    Customer customer,
  ) async {
    final safeCompany = escapeXml(companyName);
    final ledgerName = escapeXml(customer.tallyLedgerName ?? customer.name);
    final gstin = escapeXml(customer.gstin ?? '');
    final phone = escapeXml(customer.phone ?? '');
    final address = escapeXml(customer.address ?? '');

    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Import Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <IMPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>All Masters</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        </STATICVARIABLES>
      </REQUESTDESC>
      <REQUESTDATA>
        <TALLYMESSAGE xmlns:UDF="TallyUDF">
          <LEDGER NAME="$ledgerName" ACTION="Create">
            <NAME.LIST>
              <NAME>$ledgerName</NAME>
            </NAME.LIST>
            <PARENT>Sundry Debtors</PARENT>
            <ISBILLWISEON>Yes</ISBILLWISEON>
            ${gstin.isNotEmpty ? '<PARTYGSTIN>$gstin</PARTYGSTIN>' : ''}
            ${phone.isNotEmpty ? '<LEDGERPHONE>$phone</LEDGERPHONE>' : ''}
            ${address.isNotEmpty ? '<ADDRESS.LIST><ADDRESS>$address</ADDRESS></ADDRESS.LIST>' : ''}
          </LEDGER>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    return parseImportResponse(doc);
  }

  /// Creates a Stock Item in Tally for [variant].
  static Future<TallyImportResult> upsertStockItem(
    String host,
    String companyName,
    Variant variant,
  ) async {
    final safeCompany = escapeXml(companyName);
    final itemName = escapeXml(variant.tallyStockItemName ?? variant.name);
    final unit = escapeXml(variant.tallyUnit);
    final hsn = escapeXml(variant.hsnCode ?? '');

    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Import Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <IMPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>All Masters</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        </STATICVARIABLES>
      </REQUESTDESC>
      <REQUESTDATA>
        <TALLYMESSAGE xmlns:UDF="TallyUDF">
          <STOCKITEM NAME="$itemName" ACTION="Create">
            <NAME.LIST>
              <NAME>$itemName</NAME>
            </NAME.LIST>
            <BASEUNITS>$unit</BASEUNITS>
            <GSTAPPLICABLE>&#4; Applicable</GSTAPPLICABLE>
            ${hsn.isNotEmpty ? '<HSNCODE>$hsn</HSNCODE>' : ''}
          </STOCKITEM>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    return parseImportResponse(doc);
  }

  /// Queries Tally for a voucher's authoritative identity and metadata by its MasterID.
  static Future<({
    String? voucherNumber,
    String? guid,
    String? masterId,
    String? partyName,
    String? reference,
    double? amount,
    String? date,
    String? voucherType,
  })> fetchVoucherByMasterId(
    String host,
    String companyName,
    String masterId,
  ) async {
    final safeCompany = escapeXml(companyName);
    final safeId = escapeXml(masterId);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>VoucherByMasterId</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="VoucherByMasterId" ISMODIFY="No">
            <TYPE>Voucher</TYPE>
            <FETCH>VOUCHERNUMBER, GUID, MASTERID, REFERENCE, PARTYLEDGERNAME, AMOUNT, DATE, VOUCHERTYPENAME</FETCH>
            <FILTER>MasterIdFilter</FILTER>
          </COLLECTION>
          <SYSTEM TYPE="Formulae" NAME="MasterIdFilter">\$MasterID = $safeId</SYSTEM>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    final vouchers = doc.findAllElements('VOUCHER').toList();
    if (vouchers.isEmpty) {
      return (
        voucherNumber: null,
        guid: null,
        masterId: null,
        partyName: null,
        reference: null,
        amount: null,
        date: null,
        voucherType: null,
      );
    }
    if (vouchers.length > 1) {
      throw TallyValidationException(
        'Ambiguous MasterID "$masterId": ${vouchers.length} vouchers returned.',
      );
    }

    final voucher = vouchers.first;
    final vchNum = voucher.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim();
    final guid = voucher.findElements('GUID').firstOrNull?.innerText.trim();
    final retMasterId = voucher.findElements('MASTERID').firstOrNull?.innerText.trim();
    final partyName = voucher.findElements('PARTYLEDGERNAME').firstOrNull?.innerText.trim();
    final reference = voucher.findElements('REFERENCE').firstOrNull?.innerText.trim();
    final vchDate = voucher.findElements('DATE').firstOrNull?.innerText.trim();
    final vchType = voucher.findElements('VOUCHERTYPENAME').firstOrNull?.innerText.trim();
    final rawAmt = voucher.findElements('AMOUNT').firstOrNull?.innerText.trim();
    final amount = (rawAmt != null && rawAmt.isNotEmpty) ? _parseStrictMoney(rawAmt) : null;
    return (
      voucherNumber: vchNum,
      guid: guid,
      masterId: retMasterId,
      partyName: partyName,
      reference: reference,
      amount: amount,
      date: vchDate,
      voucherType: vchType,
    );
  }

  /// Checks if a Sales Voucher with [reference] (e.g. `ORD-12345678`) already exists
  /// in Tally so retries after timeouts never create duplicate invoices.
  static Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String host,
    String companyName,
    String reference,
  ) async {
    final safeCompany = escapeXml(companyName);
    final safeRef = escapeXml(reference);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>VoucherByRef</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="VoucherByRef" ISMODIFY="No">
            <TYPE>Voucher</TYPE>
            <FETCH>VOUCHERNUMBER, GUID, MASTERID, REFERENCE, PARTYLEDGERNAME, AMOUNT, DATE</FETCH>
            <FILTER>RefFilter</FILTER>
          </COLLECTION>
          <SYSTEM TYPE="Formulae" NAME="RefFilter">\$Reference = "$safeRef"</SYSTEM>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    final vouchers = doc.findAllElements('VOUCHER').toList();
    if (vouchers.isEmpty) return null;
    if (vouchers.length > 1) {
      throw TallyValidationException(
        'Ambiguous reference "$reference": ${vouchers.length} vouchers found in Tally.',
      );
    }

    final voucher = vouchers.first;
    final vchNum = voucher.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim();
    final masterId = voucher.findElements('MASTERID').firstOrNull?.innerText.trim();
    final guid = voucher.findElements('GUID').firstOrNull?.innerText.trim();
    final partyName = voucher.findElements('PARTYLEDGERNAME').firstOrNull?.innerText.trim();
    final vchRef = voucher.findElements('REFERENCE').firstOrNull?.innerText.trim();
    final vchDate = voucher.findElements('DATE').firstOrNull?.innerText.trim();
    final rawAmt = voucher.findElements('AMOUNT').firstOrNull?.innerText.trim() ?? '';
    final amount = _parseStrictMoney(rawAmt);
    return (
      voucherNumber: vchNum,
      masterId: masterId,
      guid: guid,
      partyName: partyName,
      amount: amount,
      reference: vchRef,
      date: vchDate,
    );
  }

  /// Ensures required Sales, Tax, and Round Off ledgers exist in Tally.
  /// Returns the list of ledger names that were newly created.
  static Future<List<String>> ensureSystemLedgers(TallyConfig cfg) async {
    final safeCompany = escapeXml(cfg.companyName);
    final listXml = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>AllLedgerNames</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="AllLedgerNames" ISMODIFY="No">
            <TYPE>Ledger</TYPE>
            <FETCH>NAME</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(cfg.host, listXml);
    final existing = <String>{};
    for (final el in doc.findAllElements('LEDGER')) {
      final n = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      if (n.isNotEmpty) existing.add(n.toLowerCase());
    }

    final requiredLedgers = <({String name, String parent})>[
      (name: cfg.salesLedgerName.trim(), parent: 'Sales Accounts'),
      (name: cfg.cgstLedgerName.trim(), parent: 'Duties & Taxes'),
      (name: cfg.sgstLedgerName.trim(), parent: 'Duties & Taxes'),
      (name: cfg.igstLedgerName.trim(), parent: 'Duties & Taxes'),
      if (cfg.roundOffLedgerName.trim().isNotEmpty)
        (name: cfg.roundOffLedgerName.trim(), parent: 'Indirect Expenses'),
    ];

    final created = <String>[];
    for (final req in requiredLedgers) {
      if (req.name.isEmpty || existing.contains(req.name.toLowerCase())) continue;
      final safeName = escapeXml(req.name);
      final safeParent = escapeXml(req.parent);
      final createXml = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Import Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <IMPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>All Masters</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        </STATICVARIABLES>
      </REQUESTDESC>
      <REQUESTDATA>
        <TALLYMESSAGE xmlns:UDF="TallyUDF">
          <LEDGER NAME="$safeName" ACTION="Create">
            <NAME.LIST>
              <NAME>$safeName</NAME>
            </NAME.LIST>
            <PARENT>$safeParent</PARENT>
          </LEDGER>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';
      final resDoc = await _postXml(cfg.host, createXml);
      final res = parseImportResponse(resDoc);
      if (!res.success) {
        throw Exception('Failed to create Tally ledger "${req.name}": ${res.error}');
      }
      created.add(req.name);
    }
    return created;
  }

  /// Posts a Sales Voucher to Tally and returns Tally's official VoucherNumber & GUID.
  /// Idempotent by `ORD-<shortId>` reference and guarded against concurrent sends.
  static Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
  }) async {
    final existingFuture = _inFlightPosts[order.id];
    if (existingFuture != null) {
      return await existingFuture;
    }
    final future = _postSalesVoucherInternal(
      config: config,
      order: order,
      customer: customer,
      lineItems: lineItems,
      variantsById: variantsById,
      sellerGstin: sellerGstin,
    );
    _inFlightPosts[order.id] = future;
    try {
      return await future;
    } finally {
      _inFlightPosts.remove(order.id);
    }
  }

  static Future<TallyVoucherResult> _postSalesVoucherInternal({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
  }) async {
    bool sendAttempted = false;
    try {
      if (lineItems.isEmpty) {
        return const TallyVoucherResult(
          success: false,
          error: 'Cannot post an empty order to Tally.',
        );
      }
      if (config.companyName.trim().isEmpty) {
        return const TallyVoucherResult(
          success: false,
          error: 'Tally company name is not configured.',
        );
      }

      final safeCompany = escapeXml(config.companyName);
      final voucherType = escapeXml(config.salesVoucherType);
      final rawPartyName = (customer.tallyLedgerName ?? customer.name).trim();
      final partyName = escapeXml(rawPartyName);
      final salesLedger = escapeXml(config.salesLedgerName);
      final issuanceDate = order.invoicedAt ?? DateTime.now();
      final tallyDate = DateFormat('yyyyMMdd').format(issuanceDate);
      final refNo = 'ORD-${order.id.substring(0, 8).toUpperCase()}';
      final orderDiscPct = order.orderDiscountPct ?? 0.0;

      // Determine CGST+SGST vs IGST
      final sellerState = RegExp(r'^\d{2}').hasMatch(sellerGstin)
          ? sellerGstin.substring(0, 2)
          : null;
      final buyerGstin = customer.gstin ?? '';
      final buyerState = RegExp(r'^\d{2}').hasMatch(buyerGstin)
          ? buyerGstin.substring(0, 2)
          : null;
      final isInterState =
          sellerState != null && buyerState != null && sellerState != buyerState;

      double taxableTotal = 0;
      double totalTax = 0;
      final inventoryXml = StringBuffer();

      for (final item in lineItems) {
        final variant = variantsById[item.variantId];
        final stockItemName =
            escapeXml(variant?.tallyStockItemName ?? item.variantName ?? 'Item');
        final unit = escapeXml(variant?.tallyUnit ?? 'Nos');
        final gstRate = variant?.gstRatePct ?? 18.0;

        // Effective unit rate after std, additional, and order-level discounts
        final effectiveRate = item.computedUnitPrice * (1 - orderDiscPct / 100);
        final lineAmount = double.parse((effectiveRate * item.qty).toStringAsFixed(2));
        taxableTotal += lineAmount;
        totalTax += lineAmount * (gstRate / 100);

        inventoryXml.writeln('''
            <ALLINVENTORYENTRIES.LIST>
              <STOCKITEMNAME>$stockItemName</STOCKITEMNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <RATE>${effectiveRate.toStringAsFixed(2)}/$unit</RATE>
              <AMOUNT>${lineAmount.toStringAsFixed(2)}</AMOUNT>
              <ACTUALQTY>${item.qty} $unit</ACTUALQTY>
              <BILLEDQTY>${item.qty} $unit</BILLEDQTY>
              <ACCOUNTINGALLOCATIONS.LIST>
                <LEDGERNAME>$salesLedger</LEDGERNAME>
                <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
                <AMOUNT>${lineAmount.toStringAsFixed(2)}</AMOUNT>
              </ACCOUNTINGALLOCATIONS.LIST>
            </ALLINVENTORYENTRIES.LIST>''');
      }

      taxableTotal = double.parse(taxableTotal.toStringAsFixed(2));
      totalTax = double.parse(totalTax.toStringAsFixed(2));

      final taxLedgerXml = StringBuffer();
      double exactTaxSum = 0;
      if (isInterState) {
        exactTaxSum = totalTax;
        final igstLedger = escapeXml(config.igstLedgerName);
        taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$igstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${totalTax.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
      } else {
        final cgst = double.parse((totalTax / 2).toStringAsFixed(2));
        final sgst = double.parse((totalTax - cgst).toStringAsFixed(2));
        exactTaxSum = cgst + sgst;
        final cgstLedger = escapeXml(config.cgstLedgerName);
        final sgstLedger = escapeXml(config.sgstLedgerName);
        taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$cgstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${cgst.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$sgstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${sgst.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
      }

      final rawGrand = double.parse((taxableTotal + exactTaxSum).toStringAsFixed(2));
      final hasRoundOffLedger = config.roundOffLedgerName.trim().isNotEmpty;
      final partyTotal = hasRoundOffLedger ? rawGrand.roundToDouble() : rawGrand;
      final roundOff = double.parse((partyTotal - rawGrand).toStringAsFixed(2));

      if (roundOff != 0 && hasRoundOffLedger) {
        final roLedger = escapeXml(config.roundOffLedgerName.trim());
        taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$roLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>${roundOff < 0 ? 'Yes' : 'No'}</ISDEEMEDPOSITIVE>
              <AMOUNT>${roundOff.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
      }

      // 1. Duplicate-voucher guard: check if this order reference already exists in Tally
      final existingVch = await findVoucherByReference(
        config.host,
        config.companyName,
        refNo,
      );
      if (existingVch != null) {
        final partyMatches = existingVch.partyName != null &&
            existingVch.partyName!.trim().toLowerCase() == rawPartyName.trim().toLowerCase();
        final expectedPaise = (partyTotal * 100).round();
        final existingPaise = existingVch.amount != null ? (existingVch.amount! * 100).round() : null;
        final amountMatches = existingPaise != null && existingPaise == expectedPaise;
        final hasAuthoritativeId = (existingVch.voucherNumber?.isNotEmpty ?? false) &&
            ((existingVch.guid?.isNotEmpty ?? false) || (existingVch.masterId?.isNotEmpty ?? false));
        final refMatches = existingVch.reference != null &&
            existingVch.reference!.trim().toLowerCase() == refNo.toLowerCase();
        final vchFy = _parseTallyDateFy(existingVch.date);
        final fyMatches = vchFy != null && vchFy == _indianFinancialYear(issuanceDate);

        if (!partyMatches || !amountMatches || !hasAuthoritativeId || !refMatches || !fyMatches) {
          return TallyVoucherResult(
            success: false,
            uncertain: true,
            error: 'Check Tally before retrying: existing voucher for $refNo '
                'failed strict identity/amount/period verification.',
          );
        }
        return TallyVoucherResult(
          success: true,
          voucherNumber: existingVch.voucherNumber,
          masterId: existingVch.masterId,
          guid: existingVch.guid,
        );
      }

      // 2. Ensure Sales, CGST, SGST, IGST, Round Off ledgers exist in Tally
      await ensureSystemLedgers(config);

      final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Import Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <IMPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>Vouchers</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        </STATICVARIABLES>
      </REQUESTDESC>
      <REQUESTDATA>
        <TALLYMESSAGE xmlns:UDF="TallyUDF">
          <VOUCHER VCHTYPE="$voucherType" ACTION="Create">
            <DATE>$tallyDate</DATE>
            <VOUCHERTYPENAME>$voucherType</VOUCHERTYPENAME>
            <REFERENCE>$refNo</REFERENCE>
            <PARTYLEDGERNAME>$partyName</PARTYLEDGERNAME>
            <PERSISTEDVIEW>Invoice Voucher View</PERSISTEDVIEW>
            <ISINVOICE>Yes</ISINVOICE>
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$partyName</LEDGERNAME>
              <ISDEEMEDPOSITIVE>Yes</ISDEEMEDPOSITIVE>
              <ISPARTYLEDGER>Yes</ISPARTYLEDGER>
              <AMOUNT>-${partyTotal.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>
$taxLedgerXml
$inventoryXml
          </VOUCHER>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';

      sendAttempted = true;
      final doc = await _postXml(config.host, xmlPayload);
      final importRes = parseImportResponse(doc);
      if (!importRes.success) {
        final hasExplicitTallyRejection =
            doc.findAllElements('LINEERROR').any((e) => e.innerText.trim().isNotEmpty) ||
            doc.findAllElements('EXCEPTION').any((e) => e.innerText.trim().isNotEmpty) ||
            (importRes.created == 0 && importRes.altered == 0 && (importRes.error?.contains('ignored') ?? false));
        return TallyVoucherResult(
          success: false,
          uncertain: !hasExplicitTallyRejection,
          error: !hasExplicitTallyRejection
              ? 'Check Tally before retrying: ${importRes.error ?? 'ambiguous Tally response'}'
              : (importRes.error ?? 'Tally failed to create Sales Voucher.'),
        );
      }

      if (importRes.created != 1 || importRes.altered != 0) {
        return TallyVoucherResult(
          success: false,
          uncertain: true,
          masterId: importRes.masterId,
          error: 'Check Tally before retrying: expected created=1 and altered=0, got created=${importRes.created}, altered=${importRes.altered}.',
        );
      }

      if (importRes.masterId == null || importRes.masterId!.isEmpty) {
        return const TallyVoucherResult(
          success: false,
          uncertain: true,
          error: 'Check Tally before retrying: Tally did not return a voucher MasterID.',
        );
      }

      final details = await fetchVoucherByMasterId(
        config.host,
        config.companyName,
        importRes.masterId!,
      );
      final vchNum = details.voucherNumber;
      final guid = details.guid;

      final masterMatches = details.masterId != null &&
          details.masterId!.isNotEmpty &&
          details.masterId == importRes.masterId;
      final partyOk = details.partyName != null &&
          details.partyName!.isNotEmpty &&
          details.partyName!.trim().toLowerCase() == rawPartyName.trim().toLowerCase();
      final refOk = details.reference != null &&
          details.reference!.isNotEmpty &&
          details.reference!.trim().toLowerCase() == refNo.toLowerCase();
      final amtOk = details.amount != null &&
          (details.amount! * 100).round() == (partyTotal * 100).round();
      final typeOk = details.voucherType != null &&
          details.voucherType!.isNotEmpty &&
          details.voucherType!.trim().toLowerCase() == config.salesVoucherType.trim().toLowerCase();
      final detailsFy = _parseTallyDateFy(details.date);
      final fyOk = detailsFy != null && detailsFy == _indianFinancialYear(issuanceDate);
      final hasId = (vchNum != null && vchNum.isNotEmpty) &&
          (guid != null && guid.isNotEmpty) &&
          importRes.masterId!.isNotEmpty;

      if (!hasId || !masterMatches || !partyOk || !refOk || !amtOk || !typeOk || !fyOk) {
        return TallyVoucherResult(
          success: false,
          uncertain: true,
          masterId: importRes.masterId,
          guid: guid,
          error: 'Check Tally before retrying: MasterID ${importRes.masterId} lookup failed strict verification.',
        );
      }

      return TallyVoucherResult(
        success: true,
        voucherNumber: vchNum,
        masterId: importRes.masterId,
        guid: guid,
      );
    } catch (e) {
      return TallyVoucherResult(
        success: false,
        uncertain: sendAttempted,
        error: sendAttempted
            ? 'Check Tally before retrying: $e'
            : e.toString(),
      );
    }
  }

  /// Exports outstanding Bills Receivable from Tally to reconcile order payments.
  static Future<List<TallyPendingBill>> fetchPendingBills(
    String host,
    String companyName,
  ) async {
    final safeCompany = escapeXml(companyName);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Export Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <EXPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>Bills Receivable</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
          <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
        </STATICVARIABLES>
      </REQUESTDESC>
    </EXPORTDATA>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    final bills = <TallyPendingBill>[];
    final seenRefs = <String>{};

    // Tally's Bills Receivable XML pairs <BILLFIXED> with following <BILLCL>
    final fixedNodes = doc.findAllElements('BILLFIXED').toList();
    final closingNodes = doc.findAllElements('BILLCL').toList();

    if (fixedNodes.length != closingNodes.length) {
      throw TallyValidationException(
        'Incomplete Bills Receivable XML: ${fixedNodes.length} bill headers vs ${closingNodes.length} balances.',
      );
    }

    for (int i = 0; i < fixedNodes.length; i++) {
      final fixed = fixedNodes[i];
      final ref = fixed.findElements('BILLREF').firstOrNull?.innerText.trim() ?? '';
      final party = fixed.findElements('BILLPARTY').firstOrNull?.innerText.trim() ?? '';
      if (ref.isEmpty) {
        throw const TallyValidationException('Bills Receivable contains a row with missing BILLREF.');
      }
      if (!seenRefs.add(ref.toLowerCase())) {
        throw TallyValidationException(
          'Conflicting duplicate bill reference "$ref" in Bills Receivable.',
        );
      }
      final amt = _parseStrictMoney(closingNodes[i].innerText);
      bills.add(TallyPendingBill(
        billRef: ref,
        partyName: party,
        pendingAmount: amt,
      ));
    }

    return bills;
  }

  /// Exports closing stock quantities for all Stock Items from Tally.
  static Future<List<TallyStockBalance>> fetchStockSummary(
    String host,
    String companyName,
  ) async {
    final safeCompany = escapeXml(companyName);
    final xmlPayload = '''<ENVELOPE>
  <HEADER>
    <VERSION>1</VERSION>
    <TALLYREQUEST>Export</TALLYREQUEST>
    <TYPE>Collection</TYPE>
    <ID>StockSummaryCollection</ID>
  </HEADER>
  <BODY>
    <DESC>
      <STATICVARIABLES>
        <SVCURRENTCOMPANY>$safeCompany</SVCURRENTCOMPANY>
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="StockSummaryCollection" ISMODIFY="No">
            <TYPE>StockItem</TYPE>
            <FETCH>NAME, BASEUNITS, CLOSINGBALANCE</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(doc, expectedCompany: companyName);
    return doc.findAllElements('STOCKITEM').map((el) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      final unit = el.findElements('BASEUNITS').firstOrNull?.innerText.trim();
      final rawBal =
          el.findElements('CLOSINGBALANCE').firstOrNull?.innerText.trim() ?? '';
      return TallyStockBalance(
        name: name,
        closingQty: parseStockClosingQty(rawBal),
        unit: unit,
      );
    }).where((s) => s.name.isNotEmpty).toList();
  }
}
