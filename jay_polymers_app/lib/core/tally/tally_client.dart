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

class TallyVoucherResult {
  final bool success;
  final String? voucherNumber;
  final String? masterId;
  final String? guid;
  final String? error;

  const TallyVoucherResult({
    required this.success,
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

  /// Parses Tally stock balance strings like "120.00 Nos" or "-5.00 Pcs" into a double.
  static double parseStockClosingQty(String raw) {
    final match = RegExp(r'-?[\d,]+(?:\.\d+)?').firstMatch(raw);
    if (match == null) return 0.0;
    return double.tryParse(match.group(0)!.replaceAll(',', '')) ?? 0.0;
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
    final lineErrors = doc
        .findAllElements('LINEERROR')
        .map((e) => e.innerText.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (lineErrors.isNotEmpty) {
      return TallyImportResult(success: false, error: lineErrors.join('; '));
    }

    final created = int.tryParse(
          doc.findAllElements('CREATED').firstOrNull?.innerText.trim() ?? '0',
        ) ??
        0;
    final altered = int.tryParse(
          doc.findAllElements('ALTERED').firstOrNull?.innerText.trim() ?? '0',
        ) ??
        0;
    final masterId =
        doc.findAllElements('LASTVCHID').firstOrNull?.innerText.trim();

    return TallyImportResult(
      success: created > 0 || altered > 0,
      created: created,
      altered: altered,
      masterId: masterId,
      error: (created == 0 && altered == 0)
          ? 'Tally did not create or alter any record.'
          : null,
    );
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
      final companies = doc
          .findAllElements('COMPANYNAME')
          .map((e) => e.innerText.trim())
          .where((name) => name.isNotEmpty)
          .toList();

      if (companies.isEmpty) {
        return const TallyConnectionResult(
          connected: true,
          message: 'Connected to Tally, but no company is currently open.',
        );
      }

      final matched = companies.any(
        (c) => c.toLowerCase() == expectedCompany.trim().toLowerCase(),
      );

      return TallyConnectionResult(
        connected: true,
        activeCompany: companies.first,
        message: matched
            ? 'Connected! Company "${companies.first}" is open and matched.'
            : 'Connected to Tally (open: ${companies.join(", ")}), but "${expectedCompany.trim()}" was not matched.',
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

  /// Queries Tally for a voucher's VoucherNumber and GUID by its MasterID.
  static Future<({String? voucherNumber, String? guid})> fetchVoucherByMasterId(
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
            <FETCH>VOUCHERNUMBER, GUID, MASTERID</FETCH>
            <FILTER>MasterIdFilter</FILTER>
          </COLLECTION>
          <SYSTEM TYPE="Formulae" NAME="MasterIdFilter">\$MasterID = $safeId</SYSTEM>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    final voucher = doc.findAllElements('VOUCHER').firstOrNull;
    if (voucher == null) return (voucherNumber: null, guid: null);

    final vchNum = voucher.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim();
    final guid = voucher.findElements('GUID').firstOrNull?.innerText.trim();
    return (voucherNumber: vchNum, guid: guid);
  }

  /// Checks if a Sales Voucher with [reference] (e.g. `ORD-12345678`) already exists
  /// in Tally so retries after timeouts never create duplicate invoices.
  static Future<({String? voucherNumber, String? masterId, String? guid})?> findVoucherByReference(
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
            <FETCH>VOUCHERNUMBER, GUID, MASTERID, REFERENCE</FETCH>
            <FILTER>RefFilter</FILTER>
          </COLLECTION>
          <SYSTEM TYPE="Formulae" NAME="RefFilter">\$Reference = "$safeRef"</SYSTEM>
        </TDLMESSAGE>
      </TDL>
    </DESC>
  </BODY>
</ENVELOPE>''';

    final doc = await _postXml(host, xmlPayload);
    final voucher = doc.findAllElements('VOUCHER').firstOrNull;
    if (voucher == null) return null;

    final vchNum = voucher.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim();
    final masterId = voucher.findElements('MASTERID').firstOrNull?.innerText.trim();
    final guid = voucher.findElements('GUID').firstOrNull?.innerText.trim();
    return (voucherNumber: vchNum, masterId: masterId, guid: guid);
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
  /// Idempotent by `ORD-<shortId>` reference to prevent duplicate vouchers on retry.
  static Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
  }) async {
    try {
      final safeCompany = escapeXml(config.companyName);
      final voucherType = escapeXml(config.salesVoucherType);
      final partyName = escapeXml(customer.tallyLedgerName ?? customer.name);
      final salesLedger = escapeXml(config.salesLedgerName);
      final tallyDate = DateFormat('yyyyMMdd').format(DateTime.now());
      final refNo = 'ORD-${order.id.substring(0, 8).toUpperCase()}';
      final orderDiscPct = order.orderDiscountPct ?? 0.0;

      // 1. Duplicate-voucher guard: check if this order reference already exists in Tally
      final existingVch = await findVoucherByReference(
        config.host,
        config.companyName,
        refNo,
      );
      if (existingVch != null && (existingVch.voucherNumber?.isNotEmpty ?? false)) {
        return TallyVoucherResult(
          success: true,
          voucherNumber: existingVch.voucherNumber,
          masterId: existingVch.masterId,
          guid: existingVch.guid,
        );
      }

      // 2. Ensure Sales, CGST, SGST, IGST, Round Off ledgers exist in Tally
      await ensureSystemLedgers(config);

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
      final rawGrand = taxableTotal + totalTax;
      final roundedGrand = rawGrand.roundToDouble();
      final roundOff = double.parse((roundedGrand - rawGrand).toStringAsFixed(2));

      final taxLedgerXml = StringBuffer();
      if (isInterState) {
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

      if (roundOff != 0 && config.roundOffLedgerName.isNotEmpty) {
        final roLedger = escapeXml(config.roundOffLedgerName);
        taxLedgerXml.writeln('''
            <LEDGERENTRIES.LIST>
              <LEDGERNAME>$roLedger</LEDGERNAME>
              <ISDEEMEDPOSITIVE>${roundOff < 0 ? 'Yes' : 'No'}</ISDEEMEDPOSITIVE>
              <AMOUNT>${roundOff.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>''');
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
              <AMOUNT>-${roundedGrand.toStringAsFixed(2)}</AMOUNT>
            </LEDGERENTRIES.LIST>
$taxLedgerXml
$inventoryXml
          </VOUCHER>
        </TALLYMESSAGE>
      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>''';

      final doc = await _postXml(config.host, xmlPayload);
      final importRes = parseImportResponse(doc);
      if (!importRes.success) {
        return TallyVoucherResult(
          success: false,
          error: importRes.error ?? 'Tally failed to create Sales Voucher.',
        );
      }

      String? vchNum;
      String? guid;
      if (importRes.masterId != null && importRes.masterId!.isNotEmpty) {
        final details = await fetchVoucherByMasterId(
          config.host,
          config.companyName,
          importRes.masterId!,
        );
        vchNum = details.voucherNumber;
        guid = details.guid;
      }

      return TallyVoucherResult(
        success: true,
        voucherNumber: (vchNum != null && vchNum.isNotEmpty)
            ? vchNum
            : 'TALLY-${importRes.masterId ?? refNo}',
        masterId: importRes.masterId,
        guid: guid,
      );
    } catch (e) {
      return TallyVoucherResult(success: false, error: e.toString());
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
    final bills = <TallyPendingBill>[];

    // Tally's Bills Receivable XML pairs <BILLFIXED> with following <BILLCL>
    final fixedNodes = doc.findAllElements('BILLFIXED').toList();
    final closingNodes = doc.findAllElements('BILLCL').toList();

    for (int i = 0; i < fixedNodes.length; i++) {
      final fixed = fixedNodes[i];
      final ref = fixed.findElements('BILLREF').firstOrNull?.innerText.trim() ?? '';
      final party = fixed.findElements('BILLPARTY').firstOrNull?.innerText.trim() ?? '';
      final rawAmt = i < closingNodes.length ? closingNodes[i].innerText.trim() : '0';
      // Tally formats amounts like "-1,250.00" or "1,250.00 Dr"
      final cleaned = rawAmt.replaceAll(RegExp(r'[^0-9.\-]'), '');
      final amt = (double.tryParse(cleaned) ?? 0.0).abs();

      if (ref.isNotEmpty) {
        bills.add(TallyPendingBill(
          billRef: ref,
          partyName: party,
          pendingAmount: amt,
        ));
      }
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
    return doc.findAllElements('STOCKITEM').map((el) {
      final name = el.getAttribute('NAME')?.trim() ??
          el.findElements('NAME').firstOrNull?.innerText.trim() ??
          '';
      final unit = el.findElements('BASEUNITS').firstOrNull?.innerText.trim();
      final rawBal =
          el.findElements('CLOSINGBALANCE').firstOrNull?.innerText.trim() ?? '0';
      return TallyStockBalance(
        name: name,
        closingQty: parseStockClosingQty(rawBal),
        unit: unit,
      );
    }).where((s) => s.name.isNotEmpty).toList();
  }
}
