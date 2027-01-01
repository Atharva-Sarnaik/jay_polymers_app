import 'dart:convert';
import 'export_context.dart';
import 'ledger_day.dart';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:xml/xml.dart';
import '../config/app_config.dart';
import '../pricing/money_engine.dart';
import '../../shared/models/models.dart';

class TallyConnectionResult {
  final bool connected;
  final bool reachable;
  final String? activeCompany;
  final String message;

  const TallyConnectionResult({
    required this.connected,
    this.reachable = false,
    this.activeCompany,
    required this.message,
  });
}

class TallyLedger {
  final String name;
  final String? guid;
  final String? gstin;
  /// Explicit bill-wise evidence from Tally (`true` = Yes, `false` = No,
  /// `null` = missing/unavailable, e.g. from a legacy worker response).
  final bool? billWiseStatus;
  final String? phone;

  bool get billWise => billWiseStatus == true;
  bool get isBillWiseExplicitlyDisabled => billWiseStatus == false;
  bool get isBillWiseUnknown => billWiseStatus == null;

  const TallyLedger({
    required this.name,
    this.guid,
    this.gstin,
    bool? billWiseStatus,
    bool? billWise,
    this.phone,
  }) : billWiseStatus = billWiseStatus ?? billWise;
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
  final String? guid;
  final double closingQty;
  final String? unit;
  final String? baseUnits;
  // Optional export metadata. A fetch timestamp is not the time stock was observed.
  final DateTime? sourceObservedAt;
  static DateTime? parseSourceTime(String? text) {
    if (text == null || !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$').hasMatch(text)) {
      return null;
    }
    return DateTime.tryParse(text)?.toUtc();
  }
  final String rawBalance;

  const TallyStockBalance({
    required this.name,
    this.guid,
    required this.closingQty,
    this.unit,
    this.baseUnits,
    this.sourceObservedAt,
    this.rawBalance = '',
  });
}

class TallyStockBatchQuarantine {
  final String name;
  final String? guid;
  final String? baseUnits;
  final String rawBalance;
  final String reason;

  const TallyStockBatchQuarantine({
    required this.name,
    this.guid,
    this.baseUnits,
    required this.rawBalance,
    required this.reason,
  });
}

class TallyStockBatchResult {
  final List<TallyStockBalance> validItems;
  final List<TallyStockBatchQuarantine> quarantinedItems;

  const TallyStockBatchResult({
    required this.validItems,
    required this.quarantinedItems,
  });

  int get totalCount => validItems.length + quarantinedItems.length;
}

class TallyClient {
  TallyClient._();

  static const Duration _timeout = Duration(seconds: 25);
  static final Map<String, Future<TallyVoucherResult>> _inFlightPosts = {};

  static String normalizeStockUnit(String? u) {
    final s = (u ?? '').trim().toLowerCase();
    if (s == 'pcs' || s == 'pc' || s == 'nos' || s == 'no' || s == 'num') return 'nos';
    if (s == 'mtr' || s == 'mtrs' || s == 'm' || s == 'meter' || s == 'meters') return 'mtr';
    if (s == 'box' || s == 'boxes' || s == 'bx') return 'box';
    if (s == 'kg' || s == 'kgs' || s == 'kilogram' || s == 'kilograms') return 'kg';
    return s;
  }

  /// Strict full-string parser for Tally closing stock balances (e.g. "37.25 Nos", "-5.00 Pcs").
  /// Rejects multiple decimal points ("12.3.4 Nos"), invalid comma grouping ("1,2,3 Nos"),
  /// compound balances ("3 Box 2 Nos"), non-finite numbers, and unit mismatches against [baseUnits]
  /// (e.g. "3 Box" when BASEUNITS is "Nos"). Never coerces invalid inputs to zero (`F07`–`F09`, `T08`).
  static ({double qty, String? unit}) parseStockClosingBalance(
    String raw, {
    String? baseUnits,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const TallyValidationException('Missing stock closing balance.');
    }

    // Split strictly into single numeric token and optional unit token (reject compound balances)
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length > 2) {
      throw TallyValidationException(
        'Unsupported or compound stock closing balance: "$trimmed"',
      );
    }

    final numToken = parts[0];
    final balUnit = parts.length == 2 ? parts[1].trim() : null;

    // Reject multiple decimal points or stray characters
    final plainNum = RegExp(r'^-?\d+(?:\.\d+)?$');
    final westernGrouped = RegExp(r'^-?\d{1,3}(?:,\d{3})+(?:\.\d+)?$');
    final indianGrouped = RegExp(r'^-?\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d+)?$');
    if (!plainNum.hasMatch(numToken) &&
        !westernGrouped.hasMatch(numToken) &&
        !indianGrouped.hasMatch(numToken)) {
      throw TallyValidationException('Invalid stock closing quantity format: "$trimmed"');
    }

    final parsed = double.tryParse(numToken.replaceAll(',', ''));
    if (parsed == null || !parsed.isFinite) {
      throw TallyValidationException('Invalid numeric stock balance: "$trimmed"');
    }

    // Reject unitless stock quantities: neither CLOSINGBALANCE nor BASEUNITS supplied a unit (N07)
    final normBase = normalizeStockUnit(baseUnits);
    final normBal = normalizeStockUnit(balUnit);
    if (normBase.isEmpty && normBal.isEmpty) {
      throw TallyValidationException(
        'Missing stock unit for closing balance "$trimmed" (BASEUNITS is also missing).',
      );
    }

    // Reject unit mismatch between CLOSINGBALANCE unit and BASEUNITS without explicit conversion
    if (normBase.isNotEmpty && normBal.isNotEmpty && normBase != normBal) {
      throw TallyValidationException(
        'Stock balance unit "$balUnit" conflicts with BASEUNITS "$baseUnits" (explicit conversion required).',
      );
    }

    return (qty: parsed, unit: balUnit?.isNotEmpty == true ? balUnit : baseUnits?.trim());
  }

  /// Parses Tally stock balance strings like "120.00 Nos" or "-5.00 Pcs" into a double.
  /// Throws [TallyValidationException] if empty, malformed, grouped improperly, or unit-conflicting.
  static double parseStockClosingQty(String raw, {String? baseUnits}) =>
      parseStockClosingBalance(raw, baseUnits: baseUnits).qty;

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
    String? expectedCompanyGuid,
    bool requireCompanyEvidence = false,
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

    if (requireCompanyEvidence && (expectedCompany == null || expectedCompany.trim().isEmpty)) {
      throw const TallyValidationException('Tally company name is required.');
    }
    if (expectedCompany != null && expectedCompany.trim().isNotEmpty) {
      final respCompanies = [
        ...doc.findAllElements('SVCURRENTCOMPANY'),
        ...doc.findAllElements('COMPANYNAME'),
      ].map((e) => e.innerText.trim()).where((s) => s.isNotEmpty).toList();

      final distinct = respCompanies.map((c) => c.toLowerCase()).toSet();
      if (distinct.isEmpty && requireCompanyEvidence) {
        throw TallyValidationException(
          'Missing Tally company identity in response; refusing to accept unverified data for "$expectedCompany".',
        );
      }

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

      final respGuids = [
        ...doc.findAllElements('SVCURRENTCOMPANYGUID'),
        ...doc.findAllElements('COMPANYGUID'),
      ].map((e) => e.innerText.trim()).where((s) => s.isNotEmpty).toList();
      final distinctGuids = respGuids.map((g) => g.toLowerCase()).toSet();
      if (distinctGuids.length > 1) {
        throw TallyValidationException(
          'Ambiguous Tally company GUID in response: ${respGuids.join(", ")}.',
        );
      }
      if (expectedCompanyGuid != null &&
          expectedCompanyGuid.trim().isNotEmpty &&
          (distinctGuids.isEmpty || distinctGuids.single != expectedCompanyGuid.trim().toLowerCase())) {
        throw TallyValidationException(
          'Tally company GUID mismatch: expected "$expectedCompanyGuid", got "${respGuids.firstOrNull}".',
        );
      }
    }
  }

  static Future<Map<String, dynamic>> readLedgerDay(
    String host, String company, String? expectedGuid, String ledgerGuid,
    Map<String, dynamic> evidence,
  ) async {
    final date = evidence['date'] as String;
    final party = evidence['party'] as String;
    if (company != evidence['company'] || !RegExp(r'^\d{8}$').hasMatch(date)) {
      throw const FormatException('Invoice scope mismatch');
    }
    final co = openCompanies(await _postXml(host, openCompaniesXml)).single;
    if (co.name != company || co.guid.isEmpty ||
        ((expectedGuid ?? '').isNotEmpty && expectedGuid != co.guid)) {
      throw const FormatException('Original company required');
    }
    Future<XmlDocument> exportDay(bool ledger) async {
      const balances = '<TYPE>Ledger</TYPE><CHILDOF>Sundry Debtors</CHILDOF><BELONGSTO>Yes</BELONGSTO>'
          '<FETCH>NAME,GUID,OPENINGBALANCE,CLOSINGBALANCE</FETCH></COLLECTION>';
      const entries = '<TYPE>Voucher</TYPE><FETCH>DATE,GUID,REFERENCE,VOUCHERNUMBER,VOUCHERTYPENAME,'
          'ISCANCELLED,ISOPTIONAL,LEDGERENTRIES.*</FETCH><FILTER>DayFilter</FILTER></COLLECTION>'
          r'<SYSTEM TYPE="Formulae" NAME="DayFilter">$Date = ##SVFromDate</SYSTEM>';
      final doc = await _postXml(host, """
<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>JPDay</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
<SVCURRENTCOMPANY>${escapeXml(company)}</SVCURRENTCOMPANY>
<SVFROMDATE TYPE="Date">$date</SVFROMDATE><SVTODATE TYPE="Date">$date</SVTODATE>
</STATICVARIABLES><TDL><TDLMESSAGE><COLLECTION NAME="JPDay" ISMODIFY="No">
${ledger ? balances : entries}
</TDLMESSAGE></TDL></DESC></BODY></ENVELOPE>""");
      _validateResponseEnvelope(doc, expectedCompany: company,
          expectedCompanyGuid: co.guid, requireCompanyEvidence: true);
      return doc;
    }
    final before = ledgerBalances(await exportDay(true), party, ledgerGuid);
    final vouchers = await exportDay(false);
    if (before != ledgerBalances(await exportDay(true), party, ledgerGuid)) {
      throw const FormatException('Ledger changed during verification');
    }
    return reconcileLedgerDay(vouchers, before, co.guid, ledgerGuid, evidence);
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
    try {
      final doc = parseTallyExport(utf8.decode(response.bodyBytes));
      if (xmlPayload.contains('<TALLYREQUEST>Export') && xmlPayload.contains('<SVCURRENTCOMPANY>')) {
        await bindNativeExport(doc, () => _postXml(host, openCompaniesXml));
      }
      return doc;
    } on FormatException catch (e) {
      throw TallyValidationException(e.message);
    }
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
    String expectedCompany, {
    String? expectedCompanyGuid,
  }) async {
    try {
      final doc = await _postXml(host, openCompaniesXml);
      _validateResponseEnvelope(doc);
      final identities = openCompanies(doc);
      final companies = identities.map((e) => e.name).toList();
      if (expectedCompanyGuid != null && expectedCompanyGuid.trim().isNotEmpty &&
          !identities.any((e) => e.name.toLowerCase() == expectedCompany.trim().toLowerCase() &&
            e.guid.toLowerCase() == expectedCompanyGuid.trim().toLowerCase())) {
        throw const TallyValidationException('Tally company GUID could not be verified.');
      }

      if (companies.isEmpty) {
        return const TallyConnectionResult(
          connected: false,
          reachable: true,
          message: 'Reachable, but no Tally company is currently open.',
        );
      }

      final wanted = expectedCompany.trim();
      if (wanted.isEmpty) {
        return TallyConnectionResult(
          connected: false,
          reachable: true,
          activeCompany: companies.first,
          message: 'Expected company name is required; open companies: ${companies.join(", ")}.',
        );
      }

      final matches = companies
          .where((c) => c.toLowerCase() == wanted.toLowerCase())
          .toList();

      if (matches.isEmpty) {
        return TallyConnectionResult(
          connected: false,
          reachable: true,
          activeCompany: companies.first,
          message: 'Wrong Tally company open (${companies.join(", ")}); expected "$wanted".',
        );
      }

      if (matches.length > 1) {
        return TallyConnectionResult(
          connected: false,
          reachable: true,
          message: 'Ambiguous Tally company identity: ${matches.length} open companies match "$wanted".',
        );
      }

      return TallyConnectionResult(
        connected: true,
        reachable: true,
        activeCompany: matches.single,
        message: 'Connected! Company "${matches.single}" is open and verified.',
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
    String companyName, {
    String? expectedCompanyGuid,
  }) async {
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
            <FETCH>NAME, GUID, PARTYGSTIN, LEDGERPHONE, ISBILLWISEON</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
    return doc.findAllElements('LEDGER').map((el) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      final rawBillWise = el.findElements('ISBILLWISEON').firstOrNull?.innerText.trim().toLowerCase();
      final bool? billWiseStatus = switch (rawBillWise) {
        'yes' => true,
        'no' => false,
        _ => null,
      };
      return TallyLedger(
        name: name,
        guid: el.findElements('GUID').firstOrNull?.innerText.trim(),
        gstin: el.findElements('PARTYGSTIN').firstOrNull?.innerText.trim(),
        billWiseStatus: billWiseStatus,
        phone: el.findElements('LEDGERPHONE').firstOrNull?.innerText.trim(),
      );
    }).where((l) => l.name.isNotEmpty).toList();
  }

  /// Exports all Stock Items from Tally.
  static Future<List<TallyStockItem>> fetchStockItems(
    String host,
    String companyName, {
    String? expectedCompanyGuid,
  }) async {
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
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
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
    String masterId, {
    String? expectedCompanyGuid,
  }) async {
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
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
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

  /// Checks if a Sales Voucher with [reference] (full order ID) already exists
  /// in Tally so retries after timeouts never create duplicate invoices.
  static Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String host,
    String companyName,
    String reference, {
    String? expectedCompanyGuid,
    void Function(XmlDocument)? inspect,
    Future<void> Function()? onAmbiguous,
    DateTime? date,
  }) async {
    final safeCompany = escapeXml(companyName);
    // ALLLEDGERENTRIES repeats the buyer and taxes and includes sales already
    // returned in inventory allocations. Fetch the invoice ledger view only.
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
        ${date == null ? '' : '<SVFROMDATE>${DateFormat("yyyyMMdd").format(date)}</SVFROMDATE><SVTODATE>${DateFormat("yyyyMMdd").format(date)}</SVTODATE>'}
        <SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
      </STATICVARIABLES>
      <TDL>
        <TDLMESSAGE>
          <COLLECTION NAME="VoucherByRef" ISMODIFY="No">
            <TYPE>Voucher</TYPE>
            <FETCH>VOUCHERNUMBER, GUID, MASTERID, REFERENCE, PARTYLEDGERNAME, AMOUNT, DATE, VOUCHERTYPENAME, ISCANCELLED, ALLINVENTORYENTRIES.*, LEDGERENTRIES.*</FETCH>
            <FILTER>RefFilter</FILTER>
          </COLLECTION>
          <SYSTEM TYPE="Formulae" NAME="RefFilter">\$Reference = "$safeRef"</SYSTEM>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
    inspect?.call(doc);
    final vouchers = doc.findAllElements('VOUCHER').toList();
    if (vouchers.isEmpty) return null;
    if (vouchers.length > 1) {
      await onAmbiguous?.call();
      throw TallyValidationException(
        'Ambiguous reference "$reference": ${vouchers.length} vouchers found in Tally.',
      );
    }

    final voucher = vouchers.first;
    final vchNum = voucher.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim() ?? '';
    final masterId = voucher.findElements('MASTERID').firstOrNull?.innerText.trim();
    final guid = voucher.findElements('GUID').firstOrNull?.innerText.trim();
    final partyName = voucher.findElements('PARTYLEDGERNAME').firstOrNull?.innerText.trim();
    final vchRef = voucher.findElements('REFERENCE').firstOrNull?.innerText.trim() ?? '';
    final vchDate = voucher.findElements('DATE').firstOrNull?.innerText.trim();
    if (vchRef.isEmpty) {
      throw TallyValidationException(
        'Voucher returned for reference "$reference" is missing REFERENCE.',
      );
    }
    if (vchRef.toLowerCase() != reference.trim().toLowerCase()) {
      throw TallyValidationException(
        'Voucher reference mismatch: requested "$reference", returned "$vchRef".',
      );
    }
    if (vchNum.isEmpty) {
      throw TallyValidationException(
        'Voucher returned for reference "$reference" is missing VOUCHERNUMBER.',
      );
    }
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
    _validateResponseEnvelope(
      doc,
      expectedCompany: cfg.companyName,
      expectedCompanyGuid: cfg.companyGuid,
      requireCompanyEvidence: true,
    );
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

  /// Validates exact integer-paise balance and required ledger names before sending XML (`T05`).
  /// Returns an error string when unbalanced or missing a required ledger, or null when valid.
  static String? validateBalancedVoucherEntries({
    required TallyConfig config,
    required bool isInterState,
    required int partyPaise,
    required int taxablePaise,
    required int cgstPaise,
    required int sgstPaise,
    required int igstPaise,
    required int roundOffPaise,
  }) {
    if (partyPaise <= 0) {
      return 'Invalid party payable total ($partyPaise paise).';
    }
    if (config.salesLedgerName.trim().isEmpty) {
      return 'Sales ledger name is required before posting to Tally.';
    }
    if (isInterState) {
      if (igstPaise > 0 && config.igstLedgerName.trim().isEmpty) {
        return 'IGST amount is non-zero but IGST ledger name is blank.';
      }
      if (cgstPaise != 0 || sgstPaise != 0) {
        return 'Interstate voucher cannot include CGST/SGST entries.';
      }
    } else {
      if (cgstPaise > 0 && config.cgstLedgerName.trim().isEmpty) {
        return 'CGST amount is non-zero but CGST ledger name is blank.';
      }
      if (sgstPaise > 0 && config.sgstLedgerName.trim().isEmpty) {
        return 'SGST amount is non-zero but SGST ledger name is blank.';
      }
      if (igstPaise != 0) {
        return 'Intrastate voucher cannot include IGST entries.';
      }
    }
    if (roundOffPaise != 0 && config.roundOffLedgerName.trim().isEmpty) {
      return 'Round-off amount ($roundOffPaise paise) is non-zero but Round Off ledger is not configured.';
    }
    final netPaise = -partyPaise + taxablePaise + cgstPaise + sgstPaise + igstPaise + roundOffPaise;
    if (netPaise != 0) {
      return 'Unbalanced Tally voucher: signed entries sum to $netPaise paise (must be 0).';
    }
    return null;
  }

  /// Posts a Sales Voucher to Tally and returns Tally's official VoucherNumber & GUID.
  /// Idempotent by `ORD-<full UUID>` reference and guarded against concurrent sends.
  static Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  }) async {
    if (authorizeSend == null && AppConfig.target.environment != 'local') {
      throw StateError('A durable invoice claim is required before posting.');
    }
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
      authorizeSend: authorizeSend,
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
    Future<void> Function()? authorizeSend,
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
      final refNo = 'ORD-${order.id.toUpperCase()}';
      final orderDiscPct = order.orderDiscountPct ?? 0.0;

      if (order.taxRegime == 'AMBIGUOUS') {
        return const TallyVoucherResult(
          success: false,
          error: 'Supply state / tax regime is AMBIGUOUS. Resolve buyer/seller GST state before posting to Tally.',
        );
      }

      // Determine CGST+SGST vs IGST (prefer immutable order.taxRegime when present)
      final sellerState = RegExp(r'^\d{2}').hasMatch(sellerGstin)
          ? sellerGstin.substring(0, 2)
          : null;
      final buyerGstin = customer.gstin ?? '';
      final buyerState = RegExp(r'^\d{2}').hasMatch(buyerGstin)
          ? buyerGstin.substring(0, 2)
          : (customer.stateCode != null && RegExp(r'^\d{2}$').hasMatch(customer.stateCode!)
              ? customer.stateCode
              : null);
      final isInterState = order.taxRegime != null
          ? order.taxRegime == 'INTERSTATE'
          : (sellerState != null && buyerState != null && sellerState != buyerState);

      final hasAuthoritativeOrder = order.payablePaise != null &&
          order.taxablePaise != null &&
          order.totalTaxPaise != null;

      final quote = MoneyEngine.computeQuote(
        orderDiscountPct: orderDiscPct,
        isInterState: isInterState,
        roundOffEnabled: hasAuthoritativeOrder
            ? (order.roundOffPaise ?? 0) != 0 ||
                ((order.payablePaise! - (order.taxablePaise! + order.totalTaxPaise!)) != 0)
            : config.roundOffLedgerName.trim().isNotEmpty,
        lines: lineItems.map((item) {
          final variant = variantsById[item.variantId];
          // Prefer immutable line snapshot GST rate; never override saved rate with mutable catalog
          final gstRate = item.lineTaxablePaise != null
              ? item.gstRatePct
              : (item.gstRatePct != 18.0 ? item.gstRatePct : (variant?.gstRatePct ?? item.gstRatePct));
          return MoneyLineInput(
            variantId: item.variantId,
            qty: item.qty,
            mrp: item.mrpSnapshot,
            stdDiscountPct: item.stdDiscountRateSnapshot,
            additionalDiscountPct: item.additionalDiscountRate,
            gstRatePct: gstRate,
          );
        }).toList(),
      );

      final inventoryXml = StringBuffer();
      int sumLineTaxablePaise = 0;

      for (int i = 0; i < lineItems.length; i++) {
        final item = lineItems[i];
        final variant = variantsById[item.variantId];
        final stockItemName =
            escapeXml(variant?.tallyStockItemName ?? item.variantName ?? 'Item');
        final unit = escapeXml(item.unitSnapshot ?? variant?.tallyUnit ?? 'Nos');

        final lineTaxableP = item.lineTaxablePaise ?? quote.lines[i].taxablePaise;
        sumLineTaxablePaise += lineTaxableP;
        final lineAmount = lineTaxableP / 100.0;
        final effectiveRate = item.qty > 0 ? (lineAmount / item.qty) : 0.0;

        inventoryXml.writeln('''
            <ALLINVENTORYENTRIES.LIST>
              <STOCKITEMNAME>$stockItemName</STOCKITEMNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <RATE>${effectiveRate.toStringAsFixed(4).replaceFirst(RegExp(r'00$'), '')}/$unit</RATE>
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

      final int taxablePaise = order.taxablePaise ?? sumLineTaxablePaise;
      final int cgstPaise = isInterState ? 0 : (order.cgstPaise ?? quote.cgstPaise);
      final int sgstPaise = isInterState ? 0 : (order.sgstPaise ?? quote.sgstPaise);
      final int igstPaise = isInterState ? (order.igstPaise ?? quote.igstPaise) : 0;
      final int roundOffPaise = order.roundOffPaise ?? quote.roundOffPaise;
      final int partyPaise = order.payablePaise ?? quote.payablePaise;

      if (taxablePaise != sumLineTaxablePaise) {
        return TallyVoucherResult(
          success: false,
          error: 'Order line taxable sum ($sumLineTaxablePaise p) disagrees with header ($taxablePaise p).',
        );
      }
      if (taxablePaise + cgstPaise + sgstPaise + igstPaise + roundOffPaise != partyPaise) {
        return TallyVoucherResult(
          success: false,
          error: 'Unbalanced order snapshot: components do not equal payable ($partyPaise p).',
        );
      }

      final balanceErr = validateBalancedVoucherEntries(
        config: config,
        isInterState: isInterState,
        partyPaise: partyPaise,
        taxablePaise: taxablePaise,
        cgstPaise: cgstPaise,
        sgstPaise: sgstPaise,
        igstPaise: igstPaise,
        roundOffPaise: roundOffPaise,
      );
      if (balanceErr != null) {
        return TallyVoucherResult(success: false, error: balanceErr);
      }

      final taxLedgerXml = StringBuffer();
      if (isInterState) {
        if (igstPaise > 0) {
          final igstLedger = escapeXml(config.igstLedgerName);
          taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$igstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${(igstPaise / 100.0).toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
        }
      } else {
        if (cgstPaise > 0 || sgstPaise > 0) {
          final cgstLedger = escapeXml(config.cgstLedgerName);
          final sgstLedger = escapeXml(config.sgstLedgerName);
          taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$cgstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${(cgstPaise / 100.0).toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$sgstLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>
              <AMOUNT>${(sgstPaise / 100.0).toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
        }
      }

      final hasRoundOffLedger = config.roundOffLedgerName.trim().isNotEmpty;
      if (roundOffPaise != 0) {
        if (!hasRoundOffLedger) {
          return const TallyVoucherResult(
            success: false,
            error: 'Round-off amount is non-zero but Round Off ledger is not configured.',
          );
        }
        final roLedger = escapeXml(config.roundOffLedgerName.trim());
        final roundOff = roundOffPaise / 100.0;
        taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$roLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>${roundOff < 0 ? 'Yes' : 'No'}</ISDEEMEDPOSITIVE>
              <AMOUNT>${roundOff.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
      }
      final partyTotal = partyPaise / 100.0;

      // 1. Duplicate-voucher guard: check if this order reference already exists in Tally
      final ({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})? existingVch;
      try {
        existingVch = await findVoucherByReference(
          config.host,
          config.companyName,
          refNo,
          expectedCompanyGuid: config.companyGuid,
          date: issuanceDate,
          onAmbiguous: authorizeSend,
          inspect: authorizeSend == null
              ? null
              : (doc) {
                  if (doc.findAllElements('VOUCHER').isEmpty &&
                      !verifiedEmptyVoucherSearch(doc)) {
                    throw const TallyValidationException('Incomplete voucher search response.');
                  }
                },
        );
      } on TallyValidationException catch (e) {
        return TallyVoucherResult(
          success: false,
          uncertain: true,
          error: 'Check Tally before retrying: duplicate-voucher lookup failed verification ($e).',
        );
      }
      if (existingVch != null) {
        if (authorizeSend != null) {
          // Consume the lease without a Create. Only full readback may confirm.
          await authorizeSend();
          return const TallyVoucherResult(success:false,uncertain:true,error:'Existing reference requires verification');
        }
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

      // 2. Verify required system ledgers are configured — do NOT implicitly create masters during invoicing (T10)
      if (config.salesLedgerName.trim().isEmpty) {
        return const TallyVoucherResult(
          success: false,
          error: 'Sales ledger name is not configured. Complete Tally Master Setup before issuing invoices.',
        );
      }
      if (isInterState && igstPaise > 0 && config.igstLedgerName.trim().isEmpty) {
        return const TallyVoucherResult(
          success: false,
          error: 'IGST ledger name is not configured. Complete Tally Master Setup before issuing invoices.',
        );
      }
      if (!isInterState && (cgstPaise > 0 || sgstPaise > 0) &&
          (config.cgstLedgerName.trim().isEmpty || config.sgstLedgerName.trim().isEmpty)) {
        return const TallyVoucherResult(
          success: false,
          error: 'CGST/SGST ledger names are not configured. Complete Tally Master Setup before issuing invoices.',
        );
      }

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
              <BILLALLOCATIONS.LIST>
                <NAME>$refNo</NAME><BILLTYPE>New Ref</BILLTYPE>
                <AMOUNT>-${partyTotal.toStringAsFixed(2)}</AMOUNT>
              </BILLALLOCATIONS.LIST>
            </LEDGERENTRIES.LIST>
$taxLedgerXml
$inventoryXml
          </VOUCHER>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';

      if (authorizeSend != null) {
        final parties = (await fetchLedgers(config.host, config.companyName, expectedCompanyGuid: config.companyGuid))
            .where((entry) => entry.name == rawPartyName);
        if (parties.length != 1 || !parties.single.billWise ||
            (customer.tallyGuid != null && parties.single.guid != customer.tallyGuid)) {
          throw StateError('Verify the mapped bill-wise buyer ledger before posting.');
        }
        await authorizeSend();
      }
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
        expectedCompanyGuid: config.companyGuid,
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
    String companyName, {
    String? expectedCompanyGuid,
  }) async {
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
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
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
      final raw=closingNodes[i].innerText.trim();
      if(party.isEmpty || fixed.findElements('BILLPARTY').length!=1 ||
        fixed.findElements('BILLREF').length!=1 ||
        !RegExp(r'^-?(?:\d+|\d{1,3}(?:,\d{2,3})*,\d{3})(?:\.\d{1,2})?(?:\s*(?:Dr|Cr))?$',caseSensitive:false).hasMatch(raw)){
        throw const TallyValidationException('Invalid bill party or pending balance.');
      }
      final amt = _parseStrictMoney(raw);
      bills.add(TallyPendingBill(
        billRef: ref,
        partyName: party,
        pendingAmount: amt,
      ));
    }

    return bills;
  }

  /// Exports closing stock quantities for all Stock Items from Tally with per-item
  /// validation so one malformed or unitless item is quarantined instead of aborting
  /// valid records in the same batch (`N07`, `N08`, `T08`).
  /// Envelope/company errors still fail the entire batch.
  static Future<TallyStockBatchResult> fetchStockSummaryBatch(
    String host,
    String companyName, {
    String? expectedCompanyGuid,
  }) async {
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
            <FETCH>NAME, GUID, BASEUNITS, CLOSINGBALANCE</FETCH>
          </COLLECTION>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    _validateResponseEnvelope(
      doc,
      expectedCompany: companyName,
      expectedCompanyGuid: expectedCompanyGuid,
      requireCompanyEvidence: true,
    );
    final validItems = <TallyStockBalance>[];
    final quarantinedItems = <TallyStockBatchQuarantine>[];

    for (final el in doc.findAllElements('STOCKITEM')) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      if (name.isEmpty) continue;
      final guid = el.findElements('GUID').firstOrNull?.innerText.trim();
      final baseUnits = el.findElements('BASEUNITS').firstOrNull?.innerText.trim();
      final rawBal =
          el.findElements('CLOSINGBALANCE').firstOrNull?.innerText.trim() ?? '';
      try {
        final parsed = parseStockClosingBalance(rawBal, baseUnits: baseUnits);
        validItems.add(TallyStockBalance(
          name: name,
          guid: guid?.isNotEmpty == true ? guid : null,
          closingQty: parsed.qty,
          sourceObservedAt: TallyStockBalance.parseSourceTime(
            el.findElements('SOURCEOBSERVEDAT').length == 1
                ? el.findElements('SOURCEOBSERVEDAT').single.innerText.trim() : null),
          unit: parsed.unit,
          baseUnits: baseUnits?.isNotEmpty == true ? baseUnits : null,
          rawBalance: rawBal,
        ));
      } on TallyValidationException catch (e) {
        quarantinedItems.add(TallyStockBatchQuarantine(
          name: name,
          guid: guid?.isNotEmpty == true ? guid : null,
          baseUnits: baseUnits?.isNotEmpty == true ? baseUnits : null,
          rawBalance: rawBal,
          reason: e.message,
        ));
      }
    }

    return TallyStockBatchResult(
      validItems: validItems,
      quarantinedItems: quarantinedItems,
    );
  }

  /// Exports validated closing stock quantities from Tally (quarantined rows excluded).
  /// Call [fetchStockSummaryBatch] when reporting per-item quarantine reasons.
  static Future<List<TallyStockBalance>> fetchStockSummary(
    String host,
    String companyName, {
    String? expectedCompanyGuid,
  }) async {
    final batch = await fetchStockSummaryBatch(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
    return batch.validItems;
  }
}
