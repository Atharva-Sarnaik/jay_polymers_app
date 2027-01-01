// Functional read-only company-side Windows Tally worker (Phase 5 — T11).
//
// Security contract:
// - Binds strictly to ONE approved backend relay origin, environment, and company.
// - Restricts local Tally communication to loopback-only HTTP endpoints (127.0.0.1 / localhost)
//   and disables unsafe HTTP redirects.
// - Never embeds Supabase service_role keys or client credentials.
// - Executes ONLY read-only job types in Phase 5; rejects any write/posting job with BLOCKED.
// - Tracks claim_generation fencing tokens to prevent stale delayed completions from overwriting
//   a newer worker claim.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:xml/xml.dart';
import 'package:jay_polymers_app/core/tally/export_context.dart';

const Set<String> kReadOnlyWorkerJobs = {
  'TEST_CONNECTION',
  'FETCH_LEDGERS',
  'FETCH_STOCK_ITEMS',
  'FETCH_STOCK_SUMMARY',
  'FIND_VOUCHER',
  'PREVIEW_PAYMENTS',
};

String _escapeXml(String input) => input
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String _normUnit(String? u) {
  final s = (u ?? '').trim().toLowerCase();
  if (s == 'pcs' || s == 'pc' || s == 'nos' || s == 'no' || s == 'num') return 'nos';
  if (s == 'mtr' || s == 'mtrs' || s == 'm' || s == 'meter' || s == 'meters') return 'mtr';
  if (s == 'box' || s == 'boxes' || s == 'bx') return 'box';
  if (s == 'kg' || s == 'kgs' || s == 'kilogram' || s == 'kilograms') return 'kg';
  return s;
}

class TallyWorkerConfig {
  final String environment;
  final String companyName;
  final String? expectedCompanyGuid;
  final String localTallyUrl;
  final String? relayUrl;
  final bool readOnly;
  final bool dryRun;
  final Duration basePollInterval;
  final Duration maxPollInterval;

  const TallyWorkerConfig({
    required this.environment,
    required this.companyName,
    this.expectedCompanyGuid,
    required this.localTallyUrl,
    this.relayUrl,
    this.readOnly = true,
    this.dryRun = false,
    this.basePollInterval = const Duration(seconds: 2),
    this.maxPollInterval = const Duration(seconds: 30),
  });

  void validate({bool requireRelayUrl = false}) {
    if (environment.trim().isEmpty || companyName.trim().isEmpty) {
      throw StateError('Worker environment and company_name are required.');
    }
    final uri = Uri.tryParse(localTallyUrl);
    if (uri == null ||
        uri.scheme != 'http' ||
        (uri.host != '127.0.0.1' && uri.host != 'localhost')) {
      throw StateError(
        'Company-side worker only permits loopback http:// Tally endpoints (127.0.0.1 / localhost).',
      );
    }
    if (relayUrl != null && relayUrl!.trim().isNotEmpty) {
      final relay = Uri.tryParse(relayUrl!.trim());
      final isLoopbackHttp = relay != null &&
          relay.scheme == 'http' &&
          (relay.host == '127.0.0.1' || relay.host == 'localhost');
      final isHttps = relay != null && relay.scheme == 'https' && relay.host.isNotEmpty;
      if (!isHttps && !isLoopbackHttp) {
        throw StateError('Relay URL must use https:// (or loopback http:// for isolated testing).');
      }
    } else if (requireRelayUrl) {
      throw StateError('JP_WORKER_RELAY_URL is required for functional polling mode.');
    }
    if (!readOnly) {
      throw StateError('Phase 5 worker runs in read-only mode; posting requires Phase 6 activation.');
    }
  }
}

class WorkerJobClaim {
  final String jobId;
  final String jobType;
  final String companyName;
  final String? companyGuid;
  final int claimGeneration;
  final Map<String, dynamic> payload;

  const WorkerJobClaim({
    required this.jobId,
    required this.jobType,
    required this.companyName,
    this.companyGuid,
    required this.claimGeneration,
    this.payload = const {},
  });
}

/// Abstract backend channel for outbound authenticated worker RPCs.
/// Keeps Supabase secrets completely out of Flutter and client builds.
abstract class TallyWorkerBackend {
  Future<bool> heartbeat() async => true;
  Future<WorkerJobClaim?> claimNextJob({String? expectedCompanyGuid});
  Future<bool> renewLease({required String jobId, required int claimGeneration});
  Future<bool> completeJob({
    required String jobId,
    required int claimGeneration,
    required Map<String, dynamic> result,
  });
  Future<bool> failJob({
    required String jobId,
    required int claimGeneration,
    required String error,
    required String finalStatus,
  });
}

/// Concrete authenticated HTTP backend communicating strictly with the approved relay URL.
/// Disables HTTP redirects and never leaks worker bearer tokens into errors or logs.
class HttpTallyWorkerBackend implements TallyWorkerBackend {
  final Uri relayBaseUri;
  final String workerToken;
  final String? expectedCompanyGuid;
  final Duration timeout;

  HttpTallyWorkerBackend({
    required this.relayBaseUri,
    required this.workerToken,
    this.expectedCompanyGuid,
    this.timeout = const Duration(seconds: 15),
  });

  Uri _endpoint(String path) {
    final base = relayBaseUri.toString().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base/$path');
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.postUrl(_endpoint(path)).timeout(timeout);
      req.followRedirects = false;
      req.maxRedirects = 0;
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $workerToken');
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(timeout);
      if (resp.isRedirect || (resp.statusCode >= 300 && resp.statusCode < 400)) {
        throw StateError('Blocked unsafe HTTP redirect from worker relay (${resp.statusCode}).');
      }
      final raw = await resp.transform(utf8.decoder).join().timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final safeBody = TallyWorkerRunner.sanitizeLog(raw);
        throw StateError('Worker relay HTTP ${resp.statusCode}: $safeBody');
      }
      if (raw.trim().isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw StateError('Worker relay returned non-object JSON response.');
    } finally {
      client.close(force: false);
    }
  }

  @override
  Future<bool> heartbeat() async {
    final res = await _post('heartbeat', {
      if (expectedCompanyGuid != null && expectedCompanyGuid!.isNotEmpty)
        'expected_company_guid': expectedCompanyGuid,
    });
    return res['ok'] == true || res['status'] == 'ACTIVE';
  }

  @override
  Future<WorkerJobClaim?> claimNextJob({String? expectedCompanyGuid}) async {
    final guid = expectedCompanyGuid ?? this.expectedCompanyGuid;
    final res = await _post('claim', {
      'lease_seconds': 120,
      if (guid != null && guid.isNotEmpty) 'expected_company_guid': guid,
    });
    if (res['claimed'] != true) return null;
    final jobId = res['job_id'] as String?;
    final jobType = res['job_type'] as String?;
    final company = res['company_name'] as String?;
    final gen = (res['claim_generation'] as num?)?.toInt();
    if (jobId == null || jobType == null || company == null || gen == null) {
      throw StateError('Malformed claim response from worker relay.');
    }
    return WorkerJobClaim(
      jobId: jobId,
      jobType: jobType,
      companyName: company,
      companyGuid: res['company_guid'] as String?,
      claimGeneration: gen,
      payload: res['payload'] is Map
          ? Map<String, dynamic>.from(res['payload'] as Map)
          : const {},
    );
  }

  @override
  Future<bool> renewLease({required String jobId, required int claimGeneration}) async {
    final res = await _post('renew', {
      'job_id': jobId,
      'claim_generation': claimGeneration,
      'lease_seconds': 120,
    });
    return res['renewed'] == true;
  }

  @override
  Future<bool> completeJob({
    required String jobId,
    required int claimGeneration,
    required Map<String, dynamic> result,
  }) async {
    final res = await _post('complete', {
      'job_id': jobId,
      'claim_generation': claimGeneration,
      'result': result,
    });
    return res['completed'] == true;
  }

  @override
  Future<bool> failJob({
    required String jobId,
    required int claimGeneration,
    required String error,
    required String finalStatus,
  }) async {
    final res = await _post('fail', {
      'job_id': jobId,
      'claim_generation': claimGeneration,
      'error': TallyWorkerRunner.sanitizeLog(error),
      'final_status': finalStatus,
    });
    return res['updated'] == true;
  }
}

typedef ReadOnlyTallyExecutor = Future<Map<String, dynamic>> Function(WorkerJobClaim claim);

/// Executes one read-only XML request against loopback Tally with redirects disabled.
Future<String> postLoopbackTallyXml({
  required Uri localUri,
  required String xmlBody,
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (localUri.scheme != 'http' ||
      (localUri.host != '127.0.0.1' && localUri.host != 'localhost')) {
    throw StateError('Refusing non-loopback Tally endpoint: $localUri');
  }
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.postUrl(localUri).timeout(timeout);
    req.followRedirects = false;
    req.maxRedirects = 0;
    req.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
    final bytes = utf8.encode(xmlBody);
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(timeout);
    if (resp.isRedirect || (resp.statusCode >= 300 && resp.statusCode < 400)) {
      throw StateError('Blocked unsafe HTTP redirect from Tally endpoint (${resp.statusCode}).');
    }
    final body = await resp.transform(utf8.decoder).join().timeout(timeout);
    if (resp.statusCode != 200) {
      throw StateError('Tally endpoint returned HTTP ${resp.statusCode}.');
    }
    return body;
  } finally {
    client.close(force: false);
  }
}

void _validateWorkerEnvelope(
  XmlDocument doc,
  String expectedCompany, {
  String? expectedCompanyGuid,
}) {
  final errs = doc
      .findAllElements('LINEERROR')
      .map((e) => e.innerText.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (errs.isNotEmpty) {
    throw StateError('Tally LINEERROR: ${errs.join('; ')}');
  }
  final exceptions = doc
      .findAllElements('EXCEPTION')
      .map((e) => e.innerText.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (exceptions.isNotEmpty) {
    throw StateError('Tally EXCEPTION: ${exceptions.join('; ')}');
  }
  for (final errEl in doc.findAllElements('ERRORS')) {
    final parsed = int.tryParse(errEl.innerText.trim());
    if (parsed == null || parsed < 0) {
      throw StateError('Malformed Tally ERRORS counter: "${errEl.innerText.trim()}".');
    }
    if (parsed > 0) {
      throw StateError('Tally reported $parsed error(s).');
    }
  }

  // R05 & R06: Require present, unambiguous, exact matching company identity for single-company responses.
  final companies = [
    ...doc.findAllElements('SVCURRENTCOMPANY'),
    ...doc.findAllElements('COMPANYNAME'),
  ].map((e) => e.innerText.trim()).where((s) => s.isNotEmpty).toList();
  final distinctCompanies = companies.map((c) => c.toLowerCase()).toSet();
  if (distinctCompanies.isEmpty) {
    throw StateError(
      'Missing Tally company identity in response; refusing to accept unverified data for "$expectedCompany".',
    );
  }
  if (distinctCompanies.length > 1) {
    throw StateError(
      'Ambiguous Tally company identity in response: conflicting names (${companies.join(', ')}).',
    );
  }
  if (distinctCompanies.single != expectedCompany.trim().toLowerCase()) {
    throw StateError(
      'Wrong Tally company in response: expected "$expectedCompany", got "${companies.first}".',
    );
  }

  final respGuids = [
    ...doc.findAllElements('SVCURRENTCOMPANYGUID'),
    ...doc.findAllElements('COMPANYGUID'),
  ].map((e) => e.innerText.trim()).where((s) => s.isNotEmpty).toList();
  final distinctGuids = respGuids.map((g) => g.toLowerCase()).toSet();
  if (distinctGuids.length > 1) {
    throw StateError('Ambiguous Tally company GUID in response: ${respGuids.join(', ')}.');
  }
  if (expectedCompanyGuid != null &&
      expectedCompanyGuid.trim().isNotEmpty &&
      (distinctGuids.isEmpty || distinctGuids.single != expectedCompanyGuid.trim().toLowerCase())) {
    throw StateError(
      'Tally company GUID mismatch: expected "$expectedCompanyGuid", got "${respGuids.firstOrNull}".',
    );
  }
}

/// Real loopback XML executor implementing ALL 6 approved read-only job types.
/// Never sends any voucher create or master mutation XML.
Future<Map<String, dynamic>> executeReadOnlyTallyJob(
  WorkerJobClaim claim,
  TallyWorkerConfig cfg,
) async {
  final localUri = Uri.parse(cfg.localTallyUrl);
  final safeCo = _escapeXml(cfg.companyName);

  if (cfg.companyName.trim().isEmpty) throw StateError('Missing configured company');
  Future<XmlDocument> identify() async => parseTallyExport(
    await postLoopbackTallyXml(localUri: localUri, xmlBody: openCompaniesXml));
  Future<XmlDocument> export(String xml) async {
    final doc = parseTallyExport(await postLoopbackTallyXml(localUri: localUri, xmlBody: xml));
    await bindNativeExport(doc, identify);
    _validateWorkerEnvelope(doc, cfg.companyName, expectedCompanyGuid: cfg.expectedCompanyGuid);
    return doc;
  }

  switch (claim.jobType) {
    case 'TEST_CONNECTION':
      final identities = openCompanies(await identify());
      final names = identities.map((e) => e.name).toList();
      if ((cfg.expectedCompanyGuid ?? '').trim().isNotEmpty &&
          !identities.any((e) => e.name.toLowerCase() == cfg.companyName.trim().toLowerCase() &&
            e.guid.toLowerCase() == cfg.expectedCompanyGuid!.trim().toLowerCase())) {
        throw StateError('Tally company GUID could not be verified');
      }
      final matches = names.where((n) => n.toLowerCase() == cfg.companyName.trim().toLowerCase()).toList();
      return {
        'reachable': true,
        'connected': matches.length == 1,
        'active_company': matches.length == 1 ? matches.single : (names.isNotEmpty ? names.first : null),
        'message': matches.length == 1
            ? 'Connected! Company "${matches.single}" verified via worker.'
            : (names.isEmpty
                ? 'Reachable, but no Tally company is open.'
                : 'Wrong or ambiguous company open: ${names.join(', ')}.'),
      };

    case 'FETCH_LEDGERS':
      final xml = '''<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>SundryDebtorsCollection</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVCURRENTCOMPANY>$safeCo</SVCURRENTCOMPANY><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
<TDL><TDLMESSAGE><COLLECTION NAME="SundryDebtorsCollection" ISMODIFY="No"><TYPE>Ledger</TYPE><CHILDOF>Sundry Debtors</CHILDOF><BELONGSTO>Yes</BELONGSTO><FETCH>NAME, GUID, PARTYGSTIN, LEDGERPHONE, ISBILLWISEON</FETCH></COLLECTION></TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';
      final doc = await export(xml);
      final ledgers = doc.findAllElements('LEDGER').map((el) {
        final name = el.getAttribute('NAME')?.trim() ?? el.findElements('NAME').firstOrNull?.innerText.trim() ?? '';
        final rawBw = el.findElements('ISBILLWISEON').firstOrNull?.innerText.trim().toLowerCase();
        final bool? billWise = switch (rawBw) {
          'yes' => true,
          'no' => false,
          _ => null,
        };
        return {
          'name': name,
          'guid': el.findElements('GUID').firstOrNull?.innerText.trim(),
          'gstin': el.findElements('PARTYGSTIN').firstOrNull?.innerText.trim(),
          'phone': el.findElements('LEDGERPHONE').firstOrNull?.innerText.trim(),
          'bill_wise': billWise,
        };
      }).where((m) => ((m['name'] as String?) ?? '').isNotEmpty).toList();
      return {'ledgers': ledgers, 'count': ledgers.length};

    case 'FETCH_STOCK_ITEMS':
      final xml = '''<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>StockItemsCollection</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVCURRENTCOMPANY>$safeCo</SVCURRENTCOMPANY><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
<TDL><TDLMESSAGE><COLLECTION NAME="StockItemsCollection" ISMODIFY="No"><TYPE>StockItem</TYPE><FETCH>NAME, GUID, BASEUNITS, HSNCODE</FETCH></COLLECTION></TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';
      final doc = await export(xml);
      final items = doc.findAllElements('STOCKITEM').map((el) {
        final name = el.getAttribute('NAME')?.trim() ?? el.findElements('NAME').firstOrNull?.innerText.trim() ?? '';
        return {
          'name': name,
          'guid': el.findElements('GUID').firstOrNull?.innerText.trim(),
          'base_units': el.findElements('BASEUNITS').firstOrNull?.innerText.trim(),
          'hsn_code': el.findElements('HSNCODE').firstOrNull?.innerText.trim(),
        };
      }).where((m) => (m['name'] ?? '').isNotEmpty).toList();
      return {'items': items, 'count': items.length};

    case 'FETCH_STOCK_SUMMARY':
      final xml = '''<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>StockSummaryCollection</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVCURRENTCOMPANY>$safeCo</SVCURRENTCOMPANY><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
<TDL><TDLMESSAGE><COLLECTION NAME="StockSummaryCollection" ISMODIFY="No"><TYPE>StockItem</TYPE><FETCH>NAME, GUID, BASEUNITS, CLOSINGBALANCE</FETCH></COLLECTION></TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';
      final doc = await export(xml);
      final valid = <Map<String, dynamic>>[];
      final quarantined = <Map<String, dynamic>>[];
      final plainNum = RegExp(r'^-?\d+(?:\.\d+)?$');
      final westernGrouped = RegExp(r'^-?\d{1,3}(?:,\d{3})+(?:\.\d+)?$');
      final indianGrouped = RegExp(r'^-?\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d+)?$');
      for (final el in doc.findAllElements('STOCKITEM')) {
        final name = el.getAttribute('NAME')?.trim() ?? el.findElements('NAME').firstOrNull?.innerText.trim() ?? '';
        if (name.isEmpty) continue;
        final guid = el.findElements('GUID').firstOrNull?.innerText.trim();
        final baseUnits = el.findElements('BASEUNITS').firstOrNull?.innerText.trim();
        final rawBal = el.findElements('CLOSINGBALANCE').firstOrNull?.innerText.trim() ?? '';
        final parts = rawBal.isEmpty ? const <String>[] : rawBal.split(RegExp(r'\s+'));
        if (parts.isEmpty || parts.length > 2) {
          quarantined.add({'name': name, 'guid': guid, 'base_units': baseUnits, 'raw_balance': rawBal, 'reason': 'Missing or compound balance.'});
          continue;
        }
        final tok = parts[0];
        final balUnit = parts.length == 2 ? parts[1].trim() : null;
        if (!plainNum.hasMatch(tok) && !westernGrouped.hasMatch(tok) && !indianGrouped.hasMatch(tok)) {
          quarantined.add({'name': name, 'guid': guid, 'base_units': baseUnits, 'raw_balance': rawBal, 'reason': 'Malformed numeric balance.'});
          continue;
        }
        final qty = double.tryParse(tok.replaceAll(',', ''));
        if (qty == null || !qty.isFinite) {
          quarantined.add({'name': name, 'guid': guid, 'base_units': baseUnits, 'raw_balance': rawBal, 'reason': 'Non-finite balance.'});
          continue;
        }
        final nb = _normUnit(baseUnits);
        final nu = _normUnit(balUnit);
        if (nb.isEmpty && nu.isEmpty) {
          quarantined.add({'name': name, 'guid': guid, 'base_units': baseUnits, 'raw_balance': rawBal, 'reason': 'Missing stock unit.'});
          continue;
        }
        if (nb.isNotEmpty && nu.isNotEmpty && nb != nu) {
          quarantined.add({'name': name, 'guid': guid, 'base_units': baseUnits, 'raw_balance': rawBal, 'reason': 'Unit mismatch against BASEUNITS.'});
          continue;
        }
        valid.add({
          'name': name,
          'guid': guid?.isNotEmpty == true ? guid : null,
          'closing_qty': qty,
          if (el.findElements('SOURCEOBSERVEDAT').length == 1)
            'source_observed_at': el.findElements('SOURCEOBSERVEDAT').single.innerText.trim(),
          'unit': balUnit?.isNotEmpty == true ? balUnit : baseUnits,
          'base_units': baseUnits?.isNotEmpty == true ? baseUnits : null,
          'raw_balance': rawBal,
        });
      }
      return {'valid_items': valid, 'quarantined_items': quarantined};

    case 'FIND_VOUCHER':
      final ref = (claim.payload['reference'] as String?)?.trim() ?? '';
      if (ref.isEmpty) throw StateError('FIND_VOUCHER requires payload.reference.');
      final safeRef = _escapeXml(ref);
      final xml = '''<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>VoucherByRef</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVCURRENTCOMPANY>$safeCo</SVCURRENTCOMPANY><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
<TDL><TDLMESSAGE><COLLECTION NAME="VoucherByRef" ISMODIFY="No"><TYPE>Voucher</TYPE><FETCH>VOUCHERNUMBER, GUID, MASTERID, REFERENCE, PARTYLEDGERNAME, AMOUNT, DATE</FETCH><FILTER>RefFilter</FILTER></COLLECTION><SYSTEM TYPE="Formulae" NAME="RefFilter">\$Reference = "$safeRef"</SYSTEM></TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';
      final doc = await export(xml);
      final vchs = doc.findAllElements('VOUCHER').toList();
      if (vchs.isEmpty) {
        return {
          'found': false,
          'status': 'ABSENT',
          'company_name': cfg.companyName,
          'requested_reference': ref,
        };
      }
      if (vchs.length > 1) {
        return {
          'found': false,
          'status': 'AMBIGUOUS',
          'company_name': cfg.companyName,
          'requested_reference': ref,
          'error': 'Ambiguous reference "$ref": ${vchs.length} vouchers returned.',
        };
      }
      final v = vchs.single;
      final vchRef = v.findElements('REFERENCE').firstOrNull?.innerText.trim() ?? '';
      final vchNum = v.findElements('VOUCHERNUMBER').firstOrNull?.innerText.trim() ?? '';
      if (vchRef.isEmpty) {
        return {
          'found': false,
          'status': 'INCOMPLETE_IDENTITY',
          'company_name': cfg.companyName,
          'requested_reference': ref,
          'error': 'Returned voucher is missing REFERENCE.',
        };
      }
      // R07: Exact full-string reference verification (rejects unrelated, truncated, or prefix-only matches)
      if (vchRef.toLowerCase() != ref.toLowerCase()) {
        return {
          'found': false,
          'status': 'IDENTITY_MISMATCH',
          'company_name': cfg.companyName,
          'requested_reference': ref,
          'returned_reference': vchRef,
          'error': 'Returned voucher reference "$vchRef" does not match requested "$ref".',
        };
      }
      if (vchNum.isEmpty) {
        return {
          'found': false,
          'status': 'INCOMPLETE_IDENTITY',
          'company_name': cfg.companyName,
          'requested_reference': ref,
          'returned_reference': vchRef,
          'error': 'Returned voucher is missing VOUCHERNUMBER.',
        };
      }
      final rawAmt = v.findElements('AMOUNT').firstOrNull?.innerText.trim() ?? '';
      double? amt;
      if (rawAmt.isNotEmpty) {
        final cleanedAmt = rawAmt
            .replaceAll(RegExp(r'\s*(Dr|Cr)\s*$', caseSensitive: false), '')
            .replaceAll(',', '')
            .trim();
        final parsedAmt = double.tryParse(cleanedAmt);
        if (parsedAmt == null || !parsedAmt.isFinite) {
          throw StateError('Malformed voucher amount "$rawAmt" for reference "$ref".');
        }
        amt = parsedAmt.abs();
      }
      return {
        'found': true,
        'status': 'VERIFIED_MATCH',
        'company_name': cfg.companyName,
        'voucher_number': vchNum,
        'master_id': v.findElements('MASTERID').firstOrNull?.innerText.trim(),
        'guid': v.findElements('GUID').firstOrNull?.innerText.trim(),
        'party_name': v.findElements('PARTYLEDGERNAME').firstOrNull?.innerText.trim(),
        'reference': vchRef,
        'date': v.findElements('DATE').firstOrNull?.innerText.trim(),
        'amount': amt,
      };

    case 'PREVIEW_PAYMENTS':
      final xml = '''<ENVELOPE><HEADER><TALLYREQUEST>Export Data</TALLYREQUEST></HEADER>
<BODY><EXPORTDATA><REQUESTDESC><REPORTNAME>Bills Receivable</REPORTNAME>
<STATICVARIABLES><SVCURRENTCOMPANY>$safeCo</SVCURRENTCOMPANY><SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT></STATICVARIABLES>
</REQUESTDESC></EXPORTDATA></BODY></ENVELOPE>''';
      final doc = await export(xml);
      final fixed = doc.findAllElements('BILLFIXED').toList();
      final closing = doc.findAllElements('BILLCL').toList();
      if (fixed.length != closing.length) {
        throw StateError('Incomplete Bills Receivable XML: ${fixed.length} headers vs ${closing.length} balances.');
      }
      final bills = <Map<String, dynamic>>[];
      for (int i = 0; i < fixed.length; i++) {
        final ref = fixed[i].findElements('BILLREF').firstOrNull?.innerText.trim() ?? '';
        final party = fixed[i].findElements('BILLPARTY').firstOrNull?.innerText.trim() ?? '';
        final cleaned = closing[i].innerText.trim().replaceAll(RegExp(r'\s*(Dr|Cr)\s*$', caseSensitive: false), '').replaceAll(',', '');
        final amt = double.tryParse(cleaned);
        if (ref.isEmpty || amt == null || !amt.isFinite) {
          throw StateError('Malformed Bills Receivable row at index $i.');
        }
        bills.add({'bill_ref': ref, 'party_name': party, 'pending_amount': amt.abs()});
      }
      return {'bills': bills, 'count': bills.length};

    default:
      throw StateError('Unsupported read-only job type: ${claim.jobType}');
  }
}

/// Functional read-only worker loop with bounded backoff, claim-generation fencing,
/// sanitized logging, and controlled shutdown.
class TallyWorkerRunner {
  final TallyWorkerConfig config;
  final TallyWorkerBackend backend;
  final ReadOnlyTallyExecutor executor;
  final void Function(String line) logger;

  bool _stopping = false;
  int _consecutiveEmptyOrError = 0;

  TallyWorkerRunner({
    required this.config,
    required this.backend,
    required this.executor,
    void Function(String line)? logger,
  }) : logger = logger ?? ((_) {});

  void stop() {
    _stopping = true;
  }

  static String sanitizeLog(String raw) {
    return raw
        .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*'), 'Bearer [REDACTED]')
        .replaceAll(RegExp(r'token["\s:=]+[A-Za-z0-9\-._~+/]{8,}', caseSensitive: false), 'token=[REDACTED]');
  }

  Duration _nextDelay() {
    final exp = min(_consecutiveEmptyOrError, 5);
    final ms = min(
      config.basePollInterval.inMilliseconds * (1 << exp),
      config.maxPollInterval.inMilliseconds,
    );
    return Duration(milliseconds: ms);
  }

  /// Claims and processes at most one job. Returns true if a job was processed.
  Future<bool> runOnce() async {
    config.validate();
    final claim = await backend.claimNextJob(expectedCompanyGuid: config.expectedCompanyGuid);
    if (claim == null) {
      _consecutiveEmptyOrError++;
      return false;
    }
    _consecutiveEmptyOrError = 0;

    if (claim.companyName.trim().toLowerCase() != config.companyName.trim().toLowerCase()) {
      await backend.failJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        error: 'WORKER_COMPANY_MISMATCH: job targeted "${claim.companyName}".',
        finalStatus: 'BLOCKED',
      );
      logger(sanitizeLog('BLOCKED job=${claim.jobId} company mismatch'));
      return true;
    }

    if (config.expectedCompanyGuid != null &&
        config.expectedCompanyGuid!.trim().isNotEmpty &&
        claim.companyGuid != null &&
        claim.companyGuid!.trim().isNotEmpty &&
        claim.companyGuid!.trim().toLowerCase() != config.expectedCompanyGuid!.trim().toLowerCase()) {
      await backend.failJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        error: 'WORKER_COMPANY_GUID_MISMATCH: job targeted different company GUID.',
        finalStatus: 'BLOCKED',
      );
      logger(sanitizeLog('BLOCKED job=${claim.jobId} company GUID mismatch'));
      return true;
    }

    if (!kReadOnlyWorkerJobs.contains(claim.jobType)) {
      await backend.failJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        error: 'READ_ONLY_MODE: job type ${claim.jobType} is disabled in Phase 5.',
        finalStatus: 'BLOCKED',
      );
      logger(sanitizeLog('BLOCKED job=${claim.jobId} disallowed write type=${claim.jobType}'));
      return true;
    }

    if (config.dryRun) {
      await backend.completeJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        result: {'dry_run': true, 'job_type': claim.jobType},
      );
      logger(sanitizeLog('DRY_RUN job=${claim.jobId} type=${claim.jobType}'));
      return true;
    }

    try {
      final result = await executor(claim);
      final accepted = await backend.completeJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        result: result,
      );
      if (!accepted) {
        logger(sanitizeLog('STALE_CLAIM_IGNORED job=${claim.jobId} gen=${claim.claimGeneration}'));
      } else {
        logger(sanitizeLog('COMPLETED job=${claim.jobId} type=${claim.jobType}'));
      }
    } catch (e) {
      await backend.failJob(
        jobId: claim.jobId,
        claimGeneration: claim.claimGeneration,
        error: sanitizeLog(e.toString()),
        finalStatus: 'FAILED',
      );
      logger(sanitizeLog('FAILED job=${claim.jobId} err=$e'));
    }
    return true;
  }

  Future<void> runLoop({int? maxIterations}) async {
    config.validate();
    int iter = 0;
    while (!_stopping && (maxIterations == null || iter < maxIterations)) {
      iter++;
      try {
        final worked = await runOnce();
        if (!worked && !_stopping && (maxIterations == null || iter < maxIterations)) {
          await Future<void>.delayed(_nextDelay());
        }
      } catch (e) {
        _consecutiveEmptyOrError++;
        logger(sanitizeLog('POLL_ERROR err=$e'));
        if (!_stopping && (maxIterations == null || iter < maxIterations)) {
          await Future<void>.delayed(_nextDelay());
        }
      }
    }
  }
}

Future<void> main(List<String> args) async {
  final dryRun = args.contains('--dry-run');
  final runOnceOnly = args.contains('--once');
  final env = Platform.environment['JP_WORKER_ENV'] ?? '';
  final company = Platform.environment['JP_WORKER_COMPANY'] ?? '';
  final companyGuid = Platform.environment['JP_WORKER_COMPANY_GUID'];
  final endpoint = Platform.environment['JP_TALLY_LOCAL_URL'] ?? 'http://127.0.0.1:9000';
  final relayUrl = Platform.environment['JP_WORKER_RELAY_URL'] ?? '';
  final token = Platform.environment['JP_WORKER_TOKEN'] ?? '';

  if (token.isEmpty) {
    stderr.writeln('BLOCKED: JP_WORKER_TOKEN must be supplied via OS-protected storage.');
    exitCode = 2;
    return;
  }

  final cfg = TallyWorkerConfig(
    environment: env,
    companyName: company,
    expectedCompanyGuid: companyGuid,
    localTallyUrl: endpoint,
    relayUrl: relayUrl.isEmpty ? null : relayUrl,
    readOnly: true,
    dryRun: dryRun,
    basePollInterval: const Duration(milliseconds: 500),
  );
  try {
    cfg.validate(requireRelayUrl: !dryRun);
  } catch (e) {
    stderr.writeln('BLOCKED: $e');
    exitCode = 2;
    return;
  }

  if (dryRun && relayUrl.trim().isEmpty) {
    stdout.writeln(
      'DRY_RUN: Jay Polymers Tally Worker validated (env=${cfg.environment}, company=${cfg.companyName}, readOnly=true, dryRun=true).',
    );
    return;
  }

  final backend = HttpTallyWorkerBackend(
    relayBaseUri: Uri.parse(relayUrl.trim()),
    workerToken: token,
    expectedCompanyGuid: companyGuid,
  );
  final runner = TallyWorkerRunner(
    config: cfg,
    backend: backend,
    executor: (claim) => executeReadOnlyTallyJob(claim, cfg),
    logger: (line) => stdout.writeln('[worker] $line'),
  );

  StreamSubscription<ProcessSignal>? sigIntSub;
  StreamSubscription<ProcessSignal>? sigTermSub;
  try {
    sigIntSub = ProcessSignal.sigint.watch().listen((_) {
      stdout.writeln('[worker] SIGINT received; shutting down gracefully.');
      runner.stop();
    });
    if (!Platform.isWindows) {
      sigTermSub = ProcessSignal.sigterm.watch().listen((_) {
        stdout.writeln('[worker] SIGTERM received; shutting down gracefully.');
        runner.stop();
      });
    }
  } catch (_) {}

  try {
    final alive = await backend.heartbeat();
    if (!alive) {
      stderr.writeln('BLOCKED: Worker relay rejected startup heartbeat.');
      exitCode = 2;
      return;
    }
    stdout.writeln(
      '[worker] Started read-only polling (env=${cfg.environment}, company=${cfg.companyName}, dryRun=${cfg.dryRun}).',
    );
    if (runOnceOnly) {
      await runner.runOnce();
    } else {
      await runner.runLoop();
    }
  } catch (e) {
    stderr.writeln('BLOCKED: ${TallyWorkerRunner.sanitizeLog(e.toString())}');
    exitCode = 1;
  } finally {
    await sigIntSub?.cancel();
    await sigTermSub?.cancel();
  }
}
