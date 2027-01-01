import '../../shared/models/models.dart';
import '../pricing/money_engine.dart';
import 'order_submission_service.dart';
import 'supabase_client.dart';

/// Server-backed stock availability snapshot (`051_counter_copy_hardening.sql`).
class CounterStockAvailability {
  final String variantId;
  final String? stockItemName;
  final String? guid;
  final String unit;
  final String status; // VERIFIED | ZERO | NEGATIVE | UNMAPPED | STALE | MISSING | UNRECONCILED
  final double? observedQty;
  final double committedQty;
  final double? availableQty;
  final bool uncertainCommitted;
  final DateTime? sourceObservedAt;

  const CounterStockAvailability({
    required this.variantId,
    this.stockItemName,
    this.guid,
    required this.unit,
    required this.status,
    this.observedQty,
    this.committedQty = 0,
    this.availableQty,
    this.uncertainCommitted = false,
    this.sourceObservedAt,
  });

  bool get isMapped =>
      (stockItemName ?? '').trim().isNotEmpty && (guid ?? '').trim().isNotEmpty;

  factory CounterStockAvailability.fromJson(Map<String, dynamic> j) =>
      CounterStockAvailability(
        variantId: j['variant_id'] as String,
        stockItemName: (j['tally_stock_item_name'] as String?)?.trim(),
        guid: (j['tally_guid'] as String?)?.trim(),
        unit: j['tally_unit'] as String? ?? 'Nos',
        status: j['status'] as String? ?? 'MISSING',
        observedQty: (j['observed_qty'] as num?)?.toDouble(),
        committedQty: (j['committed_qty'] as num?)?.toDouble() ?? 0,
        availableQty: (j['available_qty'] as num?)?.toDouble(),
        uncertainCommitted: j['uncertain_committed'] as bool? ?? false,
        sourceObservedAt: j['source_observed_at'] != null
            ? DateTime.tryParse(j['source_observed_at'] as String)
            : null,
      );
}

/// Exact server-backed lookup result for a Tally customer identity (`Fix 2`).
class TallyIdentityLookupResult {
  final List<Customer> guidMatches;
  final List<Customer> nameMatches;

  const TallyIdentityLookupResult({
    required this.guidMatches,
    required this.nameMatches,
  });
}

/// Typed command layer for Accountant Counter Billing (`049` + `051`).
/// Feature widgets never issue direct table writes or bypass claim/approval guards.
abstract final class CounterCommands {
  static Future<List<Customer>> searchCustomers(
    String query, {
    int limit = 30,
  }) async {
    final rows = await supabase.rpc(
      'search_counter_customers',
      params: {'p_query': query.trim(), 'p_limit': limit},
    );
    return (rows as List<dynamic>)
        .map((r) => Customer.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
  }

  /// Exact server-backed Tally debtor identity lookup independent of display paging (`Fix 2`).
  static Future<TallyIdentityLookupResult> findCustomerByTallyIdentity({
    required String companyName,
    required String guid,
    String? ledgerName,
  }) async {
    final res = await supabase.rpc(
      'find_customer_by_tally_identity',
      params: {
        'p_company_name': companyName.trim(),
        'p_guid': guid.trim(),
        'p_ledger_name':
            ledgerName?.trim().isEmpty ?? true ? null : ledgerName!.trim(),
      },
    ) as Map;
    List<Customer> parseList(Object? raw) => (raw as List<dynamic>? ?? const [])
        .map((e) => Customer.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return TallyIdentityLookupResult(
      guidMatches: parseList(res['guid_matches']),
      nameMatches: parseList(res['name_matches']),
    );
  }

  static Future<List<Map<String, dynamic>>> checkDuplicates({
    required String name,
    String? phone,
    String? gstin,
  }) async {
    final rows = await supabase.rpc(
      'check_counter_customer_duplicates',
      params: {
        'p_name': name.trim(),
        'p_phone': phone?.trim().isEmpty ?? true ? null : phone!.trim(),
        'p_gstin': gstin?.trim().isEmpty ?? true ? null : gstin!.trim(),
      },
    );
    return (rows as List<dynamic>)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
  }

  static Future<Customer> createCounterCustomer({
    required String operationId,
    required String name,
    required String gstRegistrationType,
    String? gstin,
    String? stateCode,
    String? phone,
    String? email,
    String? address,
    String? tallyLedgerName,
    String? tallyGuid,
    int? expectedConfigVersion,
    String? expectedCompanyName,
    bool confirmDuplicateAck = false,
  }) async {
    final res = await supabase.rpc(
      'create_counter_customer',
      params: {
        'p_operation_id': operationId,
        'p_name': name.trim(),
        'p_gst_registration_type': gstRegistrationType,
        'p_gstin': gstin?.trim().isEmpty ?? true ? null : gstin!.trim(),
        'p_state_code':
            stateCode?.trim().isEmpty ?? true ? null : stateCode!.trim(),
        'p_phone': phone?.trim().isEmpty ?? true ? null : phone!.trim(),
        'p_email': email?.trim().isEmpty ?? true ? null : email!.trim(),
        'p_address': address?.trim().isEmpty ?? true ? null : address!.trim(),
        'p_tally_ledger_name': tallyLedgerName?.trim().isEmpty ?? true
            ? null
            : tallyLedgerName!.trim(),
        'p_tally_guid':
            tallyGuid?.trim().isEmpty ?? true ? null : tallyGuid!.trim(),
        'p_expected_config_version': expectedConfigVersion,
        'p_expected_company_name': expectedCompanyName?.trim().isEmpty ?? true
            ? null
            : expectedCompanyName!.trim(),
        'p_confirm_duplicate_ack': confirmDuplicateAck,
      },
    );
    return Customer.fromJson(Map<String, dynamic>.from(res as Map));
  }

  // ── Fix 3: Exclusive Ledger Creation Claim State Machine ──

  static Future<Map<String, dynamic>> claimLedgerCreate({
    required String customerId,
    required String operationId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) async {
    final res = await supabase.rpc(
      'claim_counter_ledger_create',
      params: {
        'p_customer_id': customerId,
        'p_operation_id': operationId,
        'p_ledger_name': ledgerName.trim(),
        'p_expected_config_version': expectedConfigVersion,
        'p_expected_company_name': expectedCompanyName.trim(),
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<String> authorizeLedgerSend({
    required String claimId,
    required String claimToken,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) async {
    final res = await supabase.rpc(
      'authorize_counter_ledger_send',
      params: {
        'p_claim_id': claimId,
        'p_claim_token': claimToken,
        'p_expected_config_version': expectedConfigVersion,
        'p_expected_company_name': expectedCompanyName.trim(),
      },
    );
    return res as String;
  }

  static Future<String> markLedgerUncertain({
    required String claimId,
    String? detail,
  }) async {
    final res = await supabase.rpc(
      'mark_counter_ledger_uncertain',
      params: {'p_claim_id': claimId, 'p_detail': detail},
    );
    return res as String;
  }

  static Future<String> failLedgerUnsent({
    required String claimId,
    required String claimToken,
    String? detail,
  }) async {
    final res = await supabase.rpc(
      'fail_counter_ledger_unsent',
      params: {
        'p_claim_id': claimId,
        'p_claim_token': claimToken,
        'p_detail': detail,
      },
    );
    return res as String;
  }

  static Future<Map<String, dynamic>> completeLedgerFromReadback({
    required String claimId,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String ledgerName,
    required String guid,
    required bool isBillwise,
    String? companyGuid,
  }) async {
    final res = await supabase.rpc(
      'complete_counter_ledger_from_readback',
      params: {
        'p_claim_id': claimId,
        'p_expected_config_version': expectedConfigVersion,
        'p_expected_company_name': expectedCompanyName.trim(),
        'p_ledger_name': ledgerName.trim(),
        'p_guid': guid.trim(),
        'p_is_billwise': isBillwise,
        'p_company_guid': companyGuid?.trim().isEmpty ?? true
            ? null
            : companyGuid!.trim(),
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>?> getLedgerProgress(
    String customerId,
  ) async {
    final res = await supabase.rpc(
      'get_counter_ledger_progress',
      params: {'p_customer_id': customerId},
    );
    if (res == null) return null;
    return Map<String, dynamic>.from(res as Map);
  }

  /// Authoritative active/latest claim lookup (`052`). Never returns `claim_token`.
  static Future<Map<String, dynamic>?> getActiveLedgerClaim({
    required String customerId,
    String? expectedCompanyName,
  }) async {
    final res = await supabase.rpc(
      'get_active_counter_ledger_claim',
      params: {
        'p_customer_id': customerId,
        'p_expected_company_name': expectedCompanyName?.trim().isEmpty ?? true
            ? null
            : expectedCompanyName!.trim(),
      },
    );
    if (res == null) return null;
    return Map<String, dynamic>.from(res as Map);
  }

  /// Safely releases a strictly unsent `CLAIMED` operation owned by the current
  /// actor (or admin) after restart (`052`). Refuses `SEND_AUTHORIZED`/`UNCERTAIN`/`REVIEW`.
  static Future<String> releaseUnsentLedgerClaim({
    required String claimId,
    String? detail,
  }) async {
    final res = await supabase.rpc(
      'release_unsent_counter_ledger_claim',
      params: {
        'p_claim_id': claimId,
        'p_detail': detail,
      },
    );
    return res as String;
  }

  /// Transitions an ambiguous or conflicting `SEND_AUTHORIZED`/`UNCERTAIN`
  /// readback into `REVIEW` (`052`). Never resets to `FAILED`.
  static Future<String> markLedgerReview({
    required String claimId,
    String? detail,
  }) async {
    final res = await supabase.rpc(
      'mark_counter_ledger_review',
      params: {
        'p_claim_id': claimId,
        'p_detail': detail,
      },
    );
    return res as String;
  }

  static Future<void> linkCustomerTallyLedger({
    required String customerId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String guid,
  }) async {
    final res = await supabase.rpc(
      'map_customer_tally_ledger',
      params: {
        'p_customer_id': customerId,
        'p_ledger_name': ledgerName,
        'p_expected_config_version': expectedConfigVersion,
        'p_expected_company_name': expectedCompanyName,
        'p_guid': guid,
      },
    ) as Map;
    if ((res['updated_count'] as num?)?.toInt() != 1) {
      throw StateError('Ledger link did not update exactly one customer.');
    }
  }

  static Future<Map<String, dynamic>> previewQuoteRaw({
    required String customerId,
    required List<OrderLinePayload> items,
  }) async {
    final res = await supabase.rpc(
      'preview_order_quote',
      params: {
        'p_customer_id': customerId,
        'p_items': OrderSubmissionService.encodeItems(items),
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<void> approveCheckout({
    required String customerId,
    required String draftId,
    required List<OrderLinePayload> items,
    required String quoteVersion,
  }) async {
    await supabase.rpc(
      'approve_checkout',
      params: {
        'p_customer_id': customerId,
        'p_draft': draftId,
        'p_items': OrderSubmissionService.encodeItems(items),
        'p_version': quoteVersion,
      },
    );
  }

  static Future<bool> cancelDraftApproval(String draftId) async {
    final res = await supabase.rpc(
      'cancel_counter_draft_approval',
      params: {'p_draft_id': draftId},
    );
    return res == true;
  }

  static Future<OrderSubmissionResult> submitCounterOrder({
    required String customerId,
    required String localDraftId,
    required List<OrderLinePayload> items,
    MoneyQuote? expectedQuote,
    String? notes,
  }) async {
    final res = await supabase.rpc(
      'submit_counter_order',
      params: {
        'p_customer_id': customerId,
        'p_items': OrderSubmissionService.encodeItems(items),
        'p_local_draft_id': localDraftId,
        'p_notes': notes?.trim().isEmpty ?? true ? null : notes!.trim(),
        'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
        if (expectedQuote != null) ...{
          'p_expected_payable_paise': expectedQuote.payablePaise,
          'p_expected_taxable_paise': expectedQuote.taxablePaise,
          'p_expected_total_tax_paise': expectedQuote.totalTaxPaise,
          'p_expected_round_off_paise': expectedQuote.roundOffPaise,
          'p_expected_tax_regime': expectedQuote.taxRegime,
        },
      },
    );
    return OrderSubmissionResult.fromRpc(
      Map<String, dynamic>.from(res as Map),
    );
  }

  static Future<OrderReceiptLookupResult> lookupOrderReceipt({
    required String customerId,
    required String localDraftId,
  }) =>
      OrderSubmissionService.lookupReceipt(
        customerId: customerId,
        localDraftId: localDraftId,
      );

  static Future<List<Variant>> searchProducts(String query, int page) async {
    if (query.trim().isEmpty) return const [];
    final data = await supabase.rpc(
      'search_catalog',
      params: {'p_query': query.trim(), 'p_page': page},
    );
    return (data as List<dynamic>)
        .map((j) => Variant.fromJson(Map<String, dynamic>.from(j as Map)))
        .toList();
  }

  /// Truthful server-backed stock availability (`Fix 7`).
  static Future<Map<String, CounterStockAvailability>> fetchStockAvailability(
    List<String> variantIds,
  ) async {
    if (variantIds.isEmpty) return const {};
    final rows = await supabase.rpc(
      'get_counter_stock_availability',
      params: {'p_variant_ids': variantIds},
    );
    return {
      for (final raw in rows as List<dynamic>)
        (raw as Map)['variant_id'] as String:
            CounterStockAvailability.fromJson(Map<String, dynamic>.from(raw)),
    };
  }
}

/// Safe user-facing message mapper for counter billing errors (never exposes SQL/XML/stack traces).
String describeCounterError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('checkout_approval_required') ||
      lower.contains('checkout_approval_mismatch')) {
    return 'Review and confirm the current quote before submitting this counter order.';
  }
  if (lower.contains('conflicting checkout dealer')) {
    return 'An unsubmitted approval existed for the previous buyer. Re-confirm the quote for the new buyer before submitting.';
  }
  if (lower.contains('quote_changed')) {
    return 'Price or tax changed since the last quote. Refresh and confirm the updated total.';
  }
  if (lower.contains('duplicate_gstin')) {
    return 'A customer with this GSTIN already exists. Search and select that existing customer instead.';
  }
  if (lower.contains('duplicate_tally_ledger_identity') ||
      lower.contains('duplicate_tally_guid') ||
      lower.contains('duplicate_tally_ledger')) {
    return 'This Tally ledger is already owned by another customer. Search and select that customer instead.';
  }
  if (lower.contains('ledger_claim_active') ||
      lower.contains('ledger_claim_conflict')) {
    return 'A ledger creation is already in progress or needs review in Tally. Check readback before retrying.';
  }
  if (lower.contains('duplicate_review')) {
    return 'Possible duplicate customer found by name or phone. Review the matches before confirming creation.';
  }
  if (lower.contains('ambiguous_supply_state')) {
    if (lower.contains('seller')) {
      return 'Seller GSTIN / state code is missing or conflicting. Update Admin → Business Settings.';
    }
    return 'Buyer GSTIN or place-of-supply state is missing or conflicting. Update customer details.';
  }
  if (lower.contains('credit limit exceeded')) {
    return 'This order exceeds the buyer’s configured credit limit. Ask an administrator to review credit policy before billing.';
  }
  if (lower.contains('order_acceptance_paused')) {
    return 'Order acceptance is temporarily paused by administrator.';
  }
  if (lower.contains('forbidden') || lower.contains('42501')) {
    return 'Only active Accountant or Admin accounts can perform counter billing.';
  }
  if (lower.contains('cannot release claim in state')) {
    return 'This ledger operation may already have been sent to Tally. Use Check Ledger to verify it instead of retrying creation.';
  }
  if (lower.contains('bill-wise')) {
    return 'The Tally debtor ledger must have bill-wise details enabled (ISBILLWISEON = Yes) and verified before creating a counter order.';
  }
  if (lower.contains('pgrst202') || lower.contains('could not find the function')) {
    return 'Counter billing database functions are unavailable. Apply migrations 049–052 first.';
  }
  if (lower.contains('tally configuration changed') ||
      lower.contains('wrong company')) {
    return 'Tally company or settings changed. Reload Tally configuration and try again.';
  }
  if (lower.contains('package') || lower.contains('multiple')) {
    return 'Quantity does not match the required standard package multiple.';
  }
  return 'Could not complete counter operation. Check your connection and refresh before retrying.';
}
