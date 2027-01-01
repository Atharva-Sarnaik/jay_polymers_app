import 'dart:async';

import '../../shared/models/models.dart';
import '../config/app_config.dart';
import '../supabase/supabase_client.dart';
import 'tally_client.dart';
import 'invoice_readback.dart';

/// Narrow typed Tally integration boundary (`T09`, `T11`).
/// Exposes ONLY approved accounting operations — no generic XML execution or arbitrary URL calls.
abstract class TallyGateway {
  Future<TallyConnectionResult> testConnection(String expectedCompany);
  Future<List<TallyLedger>> fetchLedgers(String companyName);
  Future<List<TallyStockItem>> fetchStockItems(String companyName);
  Future<List<TallyStockBalance>> fetchStockSummary(String companyName);
  Future<TallyStockBatchResult> fetchStockSummaryBatch(String companyName);
  Future<List<TallyPendingBill>> fetchPendingBills(String companyName);
  Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String companyName,
    String reference,
  );
  Future<TallyImportResult> upsertCustomerLedger(String companyName, Customer customer);
  Future<TallyImportResult> upsertStockItem(String companyName, Variant variant);
  Future<List<String>> ensureSystemLedgers(TallyConfig config);
  Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  });

  /// Routes ALL 4 combinations of server-controlled switches cleanly:
  /// - `workerModeEnabled = true` (regardless of `directClientTallyDisabled`):
  ///   uses [WorkerTallyGateway] for approved read-only operations and blocks writes.
  ///   NEVER silently falls back to direct HTTP on worker failure.
  /// - `workerModeEnabled = false, directClientTallyDisabled = true`:
  ///   uses [BlockedTallyGateway] (zero HTTP requests).
  /// - `workerModeEnabled = false, directClientTallyDisabled = false`:
  ///   uses [DirectTallyGateway] (authorized legacy integration).
  static TallyGateway forConfig(TallyConfig config) {
    if (config.workerModeEnabled) {
      return WorkerTallyGateway(config: config);
    }
    if (config.directClientTallyDisabled) {
      return const BlockedTallyGateway(
        reason: 'Direct Tally HTTP access is disabled by administrator and worker mode is not enabled.',
      );
    }
    return DirectTallyGateway(
      host: config.host,
      boundCompany: config.companyName,
      directDisabled: false,
      expectedCompanyGuid: config.companyGuid,
    );
  }
}

/// Fail-closed gateway used when direct client access is disabled and worker mode is off.
/// Guarantees zero direct Tally HTTP requests.
class BlockedTallyGateway implements TallyGateway {
  final String reason;
  const BlockedTallyGateway({required this.reason});

  Never _blocked() => throw StateError(reason);

  @override
  Future<TallyConnectionResult> testConnection(String expectedCompany) async => _blocked();

  @override
  Future<List<TallyLedger>> fetchLedgers(String companyName) async => _blocked();

  @override
  Future<List<TallyStockItem>> fetchStockItems(String companyName) async => _blocked();

  @override
  Future<List<TallyStockBalance>> fetchStockSummary(String companyName) async => _blocked();

  @override
  Future<TallyStockBatchResult> fetchStockSummaryBatch(String companyName) async => _blocked();

  @override
  Future<List<TallyPendingBill>> fetchPendingBills(String companyName) async => _blocked();

  @override
  Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String companyName,
    String reference,
  ) async =>
      _blocked();

  @override
  Future<TallyImportResult> upsertCustomerLedger(String companyName, Customer customer) async =>
      _blocked();

  @override
  Future<TallyImportResult> upsertStockItem(String companyName, Variant variant) async =>
      _blocked();

  @override
  Future<List<String>> ensureSystemLedgers(TallyConfig config) async => _blocked();

  @override
  Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  }) async =>
      _blocked();
}

/// Authorized backend-queued read-only worker gateway (`T11`).
/// Enqueues allowlisted read-only jobs into `tally_worker_jobs` via `enqueue_tally_worker_job`,
/// polls for completion with bounded timeout, and blocks write operations in Phase 5.
/// Never falls back silently to direct HTTP.
class WorkerTallyGateway implements TallyGateway {
  final TallyConfig config;
  final Duration pollInterval;
  final Duration timeout;
  final Future<String> Function({
    required String environment,
    required String companyName,
    required String? companyGuid,
    required String jobType,
    required Map<String, dynamic> payload,
  }) _enqueueFn;
  final Future<Map<String, dynamic>?> Function(String jobId) _pollFn;

  WorkerTallyGateway({
    required this.config,
    this.pollInterval = const Duration(milliseconds: 500),
    this.timeout = const Duration(seconds: 30),
    Future<String> Function({
      required String environment,
      required String companyName,
      required String? companyGuid,
      required String jobType,
      required Map<String, dynamic> payload,
    })? enqueueFn,
    Future<Map<String, dynamic>?> Function(String jobId)? pollFn,
  })  : _enqueueFn = enqueueFn ?? _defaultEnqueue,
        _pollFn = pollFn ?? _defaultPoll;

  static Future<String> _defaultEnqueue({
    required String environment,
    required String companyName,
    required String? companyGuid,
    required String jobType,
    required Map<String, dynamic> payload,
  }) async {
    final res = await supabase.rpc('enqueue_tally_worker_job', params: {
      'p_environment': environment,
      'p_company_name': companyName,
      'p_company_guid': companyGuid,
      'p_job_type': jobType,
      'p_payload': payload,
    }) as Map<String, dynamic>;
    final jobId = res['job_id'] as String?;
    if (jobId == null || jobId.isEmpty) {
      throw StateError('enqueue_tally_worker_job did not return a valid job_id.');
    }
    return jobId;
  }

  static Future<Map<String, dynamic>?> _defaultPoll(String jobId) async {
    final row = await supabase
        .from('tally_worker_jobs')
        .select('id, status, result, last_error')
        .eq('id', jobId)
        .maybeSingle();
    return row;
  }

  Future<Map<String, dynamic>> _runReadOnlyJob(
    String jobType,
    String companyName, {
    Map<String, dynamic> payload = const {},
  }) async {
    if (companyName.trim().toLowerCase() != config.companyName.trim().toLowerCase()) {
      throw StateError(
        'Worker company mismatch: requested "$companyName", configured "${config.companyName}".',
      );
    }
    final jobId = await _enqueueFn(
      environment: AppConfig.target.environment,
      companyName: config.companyName,
      companyGuid: config.companyGuid,
      jobType: jobType,
      payload: payload,
    );
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final row = await _pollFn(jobId);
      if (row != null) {
        final status = (row['status'] as String?)?.toUpperCase() ?? '';
        if (status == 'COMPLETED') {
          final result = row['result'];
          if (result is Map) return Map<String, dynamic>.from(result);
          throw StateError('Worker job $jobId completed with invalid result payload.');
        }
        if (status == 'FAILED' || status == 'BLOCKED' || status == 'CANCELLED' || status == 'UNCERTAIN') {
          throw StateError(
            'Worker job $jobId ended with $status: ${row['last_error'] ?? 'no detail'}.',
          );
        }
      }
      await Future<void>.delayed(pollInterval);
    }
    throw TimeoutException('Timed out waiting for company-side worker job $jobId ($jobType).');
  }

  @override
  Future<TallyConnectionResult> testConnection(String expectedCompany) async {
    final res = await _runReadOnlyJob('TEST_CONNECTION', expectedCompany);
    return TallyConnectionResult(
      connected: res['connected'] as bool? ?? false,
      reachable: res['reachable'] as bool? ?? false,
      activeCompany: res['active_company'] as String?,
      message: (res['message'] as String?) ?? 'Worker completed TEST_CONNECTION.',
    );
  }

  @override
  Future<List<TallyLedger>> fetchLedgers(String companyName) async {
    final res = await _runReadOnlyJob('FETCH_LEDGERS', companyName);
    final raw = res['ledgers'] as List? ?? const [];
    return raw.whereType<Map>().map((m) {
      final rawBw = m['bill_wise'];
      // Preserve explicit boolean only; missing/non-boolean stays null (unverified).
      final bool? billWiseStatus = rawBw is bool ? rawBw : null;
      return TallyLedger(
        name: (m['name'] as String?) ?? '',
        guid: m['guid'] as String?,
        gstin: m['gstin'] as String?,
        billWiseStatus: billWiseStatus,
        phone: m['phone'] as String?,
      );
    }).where((l) => l.name.isNotEmpty).toList();
  }

  @override
  Future<List<TallyStockItem>> fetchStockItems(String companyName) async {
    final res = await _runReadOnlyJob('FETCH_STOCK_ITEMS', companyName);
    final raw = res['items'] as List? ?? const [];
    return raw.whereType<Map>().map((m) => TallyStockItem(
          name: (m['name'] as String?) ?? '',
          guid: m['guid'] as String?,
          baseUnits: m['base_units'] as String?,
          hsnCode: m['hsn_code'] as String?,
        )).where((i) => i.name.isNotEmpty).toList();
  }

  @override
  Future<TallyStockBatchResult> fetchStockSummaryBatch(String companyName) async {
    final res = await _runReadOnlyJob('FETCH_STOCK_SUMMARY', companyName);
    final rawValid = res['valid_items'] as List? ?? const [];
    final rawQuarantined = res['quarantined_items'] as List? ?? const [];
    return TallyStockBatchResult(
      validItems: rawValid.whereType<Map>().map((m) => TallyStockBalance(
            name: (m['name'] as String?) ?? '',
            guid: m['guid'] as String?,
            sourceObservedAt: TallyStockBalance.parseSourceTime(m['source_observed_at'] as String?),
            closingQty: (m['closing_qty'] as num).toDouble(),
            unit: m['unit'] as String?,
            baseUnits: m['base_units'] as String?,
            rawBalance: (m['raw_balance'] as String?) ?? '',
          )).where((i) => i.name.isNotEmpty).toList(),
      quarantinedItems: rawQuarantined.whereType<Map>().map((m) => TallyStockBatchQuarantine(
            name: (m['name'] as String?) ?? '',
            guid: m['guid'] as String?,
            baseUnits: m['base_units'] as String?,
            rawBalance: (m['raw_balance'] as String?) ?? '',
            reason: (m['reason'] as String?) ?? 'Quarantined by worker',
          )).toList(),
    );
  }

  @override
  Future<List<TallyStockBalance>> fetchStockSummary(String companyName) async {
    final batch = await fetchStockSummaryBatch(companyName);
    return batch.validItems;
  }

  @override
  Future<List<TallyPendingBill>> fetchPendingBills(String companyName) async {
    final res = await _runReadOnlyJob('PREVIEW_PAYMENTS', companyName);
    final raw = res['bills'] as List? ?? const [];
    return raw.whereType<Map>().map((m) => TallyPendingBill(
          billRef: (m['bill_ref'] as String?) ?? '',
          partyName: (m['party_name'] as String?) ?? '',
          pendingAmount: (m['pending_amount'] as num).toDouble(),
        )).where((b) => b.billRef.isNotEmpty).toList();
  }

  @override
  Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String companyName,
    String reference,
  ) async {
    final cleanRef = reference.trim();
    if (cleanRef.isEmpty) {
      throw const TallyValidationException('Voucher reference is required for lookup.');
    }
    final res = await _runReadOnlyJob('FIND_VOUCHER', companyName, payload: {'reference': cleanRef});
    final status = (res['status'] as String?)?.trim().toUpperCase() ?? '';
    final respCompany = (res['company_name'] as String?)?.trim();
    if (respCompany != null &&
        respCompany.isNotEmpty &&
        respCompany.toLowerCase() != companyName.trim().toLowerCase()) {
      throw TallyValidationException(
        'Voucher lookup company mismatch: expected "$companyName", got "$respCompany".',
      );
    }
    if (status == 'AMBIGUOUS' ||
        status == 'IDENTITY_MISMATCH' ||
        status == 'INCOMPLETE_IDENTITY' ||
        status == 'COMPANY_MISMATCH') {
      throw TallyValidationException(
        (res['error'] as String?) ?? 'Unresolved voucher lookup ($status) for reference "$cleanRef".',
      );
    }
    if (res['found'] != true) {
      if (status.isNotEmpty && status != 'ABSENT') {
        throw TallyValidationException(
          'Unexpected voucher lookup status "$status" for reference "$cleanRef".',
        );
      }
      return null;
    }
    final returnedRef = (res['reference'] as String?)?.trim() ?? '';
    final vchNum = (res['voucher_number'] as String?)?.trim() ?? '';
    if (returnedRef.isEmpty || returnedRef.toLowerCase() != cleanRef.toLowerCase()) {
      throw TallyValidationException(
        'Worker returned mismatched voucher reference "$returnedRef" for requested "$cleanRef".',
      );
    }
    if (vchNum.isEmpty) {
      throw TallyValidationException(
        'Worker returned voucher for "$cleanRef" without a valid VOUCHERNUMBER.',
      );
    }
    return (
      voucherNumber: vchNum,
      masterId: res['master_id'] as String?,
      guid: res['guid'] as String?,
      partyName: res['party_name'] as String?,
      amount: (res['amount'] as num?)?.toDouble(),
      reference: returnedRef,
      date: res['date'] as String?,
    );
  }

  @override
  Future<TallyImportResult> upsertCustomerLedger(String companyName, Customer customer) async {
    throw StateError(
      'Worker mode is read-only in Phase 5. Master creation requires supervised setup (Phase 6+).',
    );
  }

  @override
  Future<TallyImportResult> upsertStockItem(String companyName, Variant variant) async {
    throw StateError(
      'Worker mode is read-only in Phase 5. Stock item creation requires supervised setup (Phase 6+).',
    );
  }

  @override
  Future<List<String>> ensureSystemLedgers(TallyConfig config) async {
    throw StateError(
      'Worker mode is read-only in Phase 5. System ledger creation requires supervised setup.',
    );
  }

  @override
  Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  }) async {
    throw StateError(
      'Worker mode is read-only in Phase 5. Sales voucher posting is disabled until Phase 6 activation.',
    );
  }
}

/// Authorized legacy direct adapter wrapping the tested `TallyClient`.
/// Gated by server-controlled `direct_client_tally_disabled` switch.
class DirectTallyGateway implements TallyGateway {
  final String host;
  final String? boundCompany;
  final bool directDisabled;
  final String? expectedCompanyGuid;

  const DirectTallyGateway({
    required this.host,
    this.boundCompany,
    this.directDisabled = false,
    this.expectedCompanyGuid,
  });

  Future<Map<String, dynamic>> readLedgerDay(String company, String ledgerGuid,
      Map<String, dynamic> evidence) {
    _requireAllowed(company);
    return TallyClient.readLedgerDay(host, company, expectedCompanyGuid, ledgerGuid, evidence);
  }

  Future<Map<String, dynamic>> readInvoice(String company, Order order) async {
    _requireAllowed(company);
    Map<String, dynamic>? result;
    await TallyClient.findVoucherByReference(
      host, company, 'ORD-${order.id.toUpperCase()}',
      expectedCompanyGuid: expectedCompanyGuid,
      date: order.invoicedAt,
      inspect: (doc) { result = invoiceEvidence(doc); },
    );
    return result!;
  }

  void _requireConfig(TallyConfig config) {
    _requireAllowed(config.companyName);
    if (config.host != host || (expectedCompanyGuid != null && expectedCompanyGuid != config.companyGuid)) {
      throw const TallyValidationException('Tally configuration changed. Reload before continuing.');
    }
  }

  void _requireAllowed(String company) {
    if (company.trim().isEmpty || (boundCompany != null &&
        company.trim().toLowerCase() != boundCompany!.trim().toLowerCase())) {
      throw const TallyValidationException('Expected the configured Tally company.');
    }
    if (directDisabled) {
      throw StateError(
        'Direct Tally HTTP access is disabled by administrator. Use the company-side Windows worker.',
      );
    }
  }

  @override
  Future<TallyConnectionResult> testConnection(String expectedCompany) {
    _requireAllowed(expectedCompany);
    return TallyClient.testConnection(host, expectedCompany, expectedCompanyGuid: expectedCompanyGuid);
  }

  @override
  Future<List<TallyLedger>> fetchLedgers(String companyName) {
    _requireAllowed(companyName);
    return TallyClient.fetchLedgers(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<List<TallyStockItem>> fetchStockItems(String companyName) {
    _requireAllowed(companyName);
    return TallyClient.fetchStockItems(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<List<TallyStockBalance>> fetchStockSummary(String companyName) {
    _requireAllowed(companyName);
    return TallyClient.fetchStockSummary(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<TallyStockBatchResult> fetchStockSummaryBatch(String companyName) {
    _requireAllowed(companyName);
    return TallyClient.fetchStockSummaryBatch(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<List<TallyPendingBill>> fetchPendingBills(String companyName) {
    _requireAllowed(companyName);
    return TallyClient.fetchPendingBills(
      host,
      companyName,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String companyName,
    String reference,
  ) {
    _requireAllowed(companyName);
    return TallyClient.findVoucherByReference(
      host,
      companyName,
      reference,
      expectedCompanyGuid: expectedCompanyGuid,
    );
  }

  @override
  Future<TallyImportResult> upsertCustomerLedger(String companyName, Customer customer) {
    _requireAllowed(companyName);
    return TallyClient.upsertCustomerLedger(host, companyName, customer);
  }

  @override
  Future<TallyImportResult> upsertStockItem(String companyName, Variant variant) {
    _requireAllowed(companyName);
    return TallyClient.upsertStockItem(host, companyName, variant);
  }

  @override
  Future<List<String>> ensureSystemLedgers(TallyConfig config) {
    _requireConfig(config);
    return TallyClient.ensureSystemLedgers(config);
  }

  @override
  Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  }) {
    _requireConfig(config);
    return TallyClient.postSalesVoucher(
      config: config,
      order: order,
      customer: customer,
      lineItems: lineItems,
      variantsById: variantsById,
      sellerGstin: sellerGstin,
      authorizeSend: authorizeSend,
    );
  }
}
