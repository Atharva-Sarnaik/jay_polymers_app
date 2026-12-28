import '../pricing/money_engine.dart';
import '../supabase/supabase_client.dart';

class OrderLinePayload {
  final String variantId;
  final int qty;

  const OrderLinePayload({required this.variantId, required this.qty});

  Map<String, dynamic> toJson() => {
        'variant_id': variantId,
        'qty': qty,
      };
}

/// Strictly parses a non-negative integer value.
/// Rejects null, booleans, strings, NaN, Infinity, negative numbers, and fractional numbers (e.g. `20000.5`).
int? parseStrictNonNegativeInt(Object? raw) {
  if (raw is int) return raw >= 0 ? raw : null;
  if (raw is double) {
    if (!raw.isFinite || raw < 0 || raw != raw.truncateToDouble()) return null;
    return raw.toInt();
  }
  return null;
}

/// Strictly parses a signed integer value (used for legitimately signed `round_off_paise`).
/// Rejects null, booleans, strings, NaN, Infinity, and fractional numbers.
int? parseStrictSignedInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is double) {
    if (!raw.isFinite || raw != raw.truncateToDouble()) return null;
    return raw.toInt();
  }
  return null;
}

/// Strictly parses a positive integer value (`> 0`).
int? parseStrictPositiveInt(Object? raw) {
  final v = parseStrictNonNegativeInt(raw);
  return (v != null && v > 0) ? v : null;
}

/// Validates and parses the complete raw `items` array BEFORE any normalization or filtering.
/// Returns `itemsInvalid = true` if `items` is missing, not a list, empty (when required),
/// or contains ANY non-map element (null, string, int, etc.), missing/blank `variant_id`,
/// malformed/fractional/non-positive `qty`, or duplicate `variant_id`.
({
  List<Map<String, dynamic>> items,
  bool invalid,
  int rawLength,
  String? error,
}) _parseRawReceiptItems(Object? rawItems, {required bool requireNonEmpty}) {
  if (rawItems is! List) {
    if (!requireNonEmpty && rawItems == null) {
      return (items: const <Map<String, dynamic>>[], invalid: false, rawLength: 0, error: null);
    }
    return (
      items: const <Map<String, dynamic>>[],
      invalid: true,
      rawLength: 0,
      error: 'Receipt items field is missing or not a list.',
    );
  }
  if (requireNonEmpty && rawItems.isEmpty) {
    return (
      items: const <Map<String, dynamic>>[],
      invalid: true,
      rawLength: 0,
      error: 'Receipt items array is empty.',
    );
  }

  final parsed = <Map<String, dynamic>>[];
  final seenVariants = <String>{};
  for (int i = 0; i < rawItems.length; i++) {
    final entry = rawItems[i];
    if (entry is! Map) {
      return (
        items: const <Map<String, dynamic>>[],
        invalid: true,
        rawLength: rawItems.length,
        error: 'Receipt item at index $i is not an object (${entry.runtimeType}).',
      );
    }
    final map = Map<String, dynamic>.from(entry);
    final rawVid = map['variant_id'];
    if (rawVid is! String || rawVid.trim().isEmpty) {
      return (
        items: const <Map<String, dynamic>>[],
        invalid: true,
        rawLength: rawItems.length,
        error: 'Receipt item at index $i has missing or blank variant_id.',
      );
    }
    final vid = rawVid.trim();
    final qty = parseStrictPositiveInt(map['qty']);
    if (qty == null) {
      return (
        items: const <Map<String, dynamic>>[],
        invalid: true,
        rawLength: rawItems.length,
        error: 'Receipt item "$vid" at index $i has invalid qty "${map['qty']}".',
      );
    }
    if (!seenVariants.add(vid)) {
      return (
        items: const <Map<String, dynamic>>[],
        invalid: true,
        rawLength: rawItems.length,
        error: 'Receipt contains duplicate variant_id "$vid".',
      );
    }
    map['variant_id'] = vid;
    map['qty'] = qty;
    parsed.add(map);
  }

  return (items: parsed, invalid: false, rawLength: rawItems.length, error: null);
}

({int? value, bool invalid, bool present}) _parseOptionalMoneyField(
  Map<String, dynamic> data,
  String key, {
  bool signed = false,
}) {
  if (!data.containsKey(key)) {
    return (value: null, invalid: false, present: false);
  }
  final raw = data[key];
  if (raw == null) {
    return (value: null, invalid: true, present: true);
  }
  final parsed = signed ? parseStrictSignedInt(raw) : parseStrictNonNegativeInt(raw);
  if (parsed == null) {
    return (value: null, invalid: true, present: true);
  }
  return (value: parsed, invalid: false, present: true);
}

class OrderSubmissionResult {
  final String? stockNotice;
  final String orderId;
  final String? customerId;
  final String? submittedByUserId;
  final String? localDraftId;
  final String? notes;
  final bool deduplicated;
  final String? requestPayloadHash;
  final List<Map<String, dynamic>> items;
  final bool itemsInvalid;
  final int rawItemCount;
  final int? lineCount;
  final bool lineCountInvalid;
  final int currentPriceRevision;
  final int? latestPriceRevision;
  final String? latestStatus;
  final int? payablePaise;
  final bool payablePaiseInvalid;
  final int? taxablePaise;
  final bool taxablePaiseInvalid;
  final int? totalTaxPaise;
  final bool totalTaxPaiseInvalid;
  final int? cgstPaise;
  final bool cgstPaiseInvalid;
  final int? sgstPaise;
  final bool sgstPaiseInvalid;
  final int? igstPaise;
  final bool igstPaiseInvalid;
  final int? roundOffPaise;
  final bool roundOffPaiseInvalid;
  final String? taxRegime;
  final String? businessDate;
  final List<String> validationErrors;

  const OrderSubmissionResult({
    this.stockNotice,
    required this.orderId,
    this.customerId,
    this.submittedByUserId,
    this.localDraftId,
    this.notes,
    required this.deduplicated,
    this.requestPayloadHash,
    this.items = const [],
    this.itemsInvalid = false,
    this.rawItemCount = 0,
    this.lineCount,
    this.lineCountInvalid = false,
    this.currentPriceRevision = 1,
    this.latestPriceRevision,
    this.latestStatus,
    this.payablePaise,
    this.payablePaiseInvalid = false,
    this.taxablePaise,
    this.taxablePaiseInvalid = false,
    this.totalTaxPaise,
    this.totalTaxPaiseInvalid = false,
    this.cgstPaise,
    this.cgstPaiseInvalid = false,
    this.sgstPaise,
    this.sgstPaiseInvalid = false,
    this.igstPaise,
    this.igstPaiseInvalid = false,
    this.roundOffPaise,
    this.roundOffPaiseInvalid = false,
    this.taxRegime,
    this.businessDate,
    this.validationErrors = const [],
  });

  bool get hasFinancialErrors =>
      payablePaiseInvalid ||
      taxablePaiseInvalid ||
      totalTaxPaiseInvalid ||
      cgstPaiseInvalid ||
      sgstPaiseInvalid ||
      igstPaiseInvalid ||
      roundOffPaiseInvalid;

  factory OrderSubmissionResult.fromRpc(dynamic data) {
    if (data is Map<String, dynamic>) {
      final errors = <String>[];
      final itemCheck = _parseRawReceiptItems(data['items'], requireNonEmpty: true);
      if (itemCheck.invalid && itemCheck.error != null) {
        errors.add(itemCheck.error!);
      }

      final hasLineCount = data.containsKey('line_count') && data['line_count'] != null;
      final parsedLineCount = hasLineCount ? parseStrictPositiveInt(data['line_count']) : null;
      final lineCountInvalid = !hasLineCount ||
          parsedLineCount == null ||
          parsedLineCount != itemCheck.rawLength;
      if (!hasLineCount) {
        errors.add('Receipt line_count is missing.');
      } else if (parsedLineCount == null) {
        errors.add('Receipt line_count "${data['line_count']}" is not a valid positive integer.');
      } else if (parsedLineCount != itemCheck.rawLength) {
        errors.add('Receipt line_count ($parsedLineCount) differs from raw items length (${itemCheck.rawLength}).');
      }

      final payable = _parseOptionalMoneyField(data, 'payable_paise');
      final taxable = _parseOptionalMoneyField(data, 'taxable_paise');
      final totalTax = _parseOptionalMoneyField(data, 'total_tax_paise');
      final cgst = _parseOptionalMoneyField(data, 'cgst_paise');
      final sgst = _parseOptionalMoneyField(data, 'sgst_paise');
      final igst = _parseOptionalMoneyField(data, 'igst_paise');
      final roundOff = _parseOptionalMoneyField(data, 'round_off_paise', signed: true);

      if (payable.invalid) errors.add('Invalid payable_paise value: "${data['payable_paise']}".');
      if (taxable.invalid) errors.add('Invalid taxable_paise value: "${data['taxable_paise']}".');
      if (totalTax.invalid) errors.add('Invalid total_tax_paise value: "${data['total_tax_paise']}".');
      if (cgst.invalid) errors.add('Invalid cgst_paise value: "${data['cgst_paise']}".');
      if (sgst.invalid) errors.add('Invalid sgst_paise value: "${data['sgst_paise']}".');
      if (igst.invalid) errors.add('Invalid igst_paise value: "${data['igst_paise']}".');
      if (roundOff.invalid) errors.add('Invalid round_off_paise value: "${data['round_off_paise']}".');

      return OrderSubmissionResult(
        stockNotice: data['stock_notice'] as String?,
        orderId: data['order_id'] is String ? (data['order_id'] as String).trim() : '',
        customerId: data['customer_id'] is String ? (data['customer_id'] as String).trim() : null,
        submittedByUserId:
            data['submitted_by_user_id'] is String ? (data['submitted_by_user_id'] as String).trim() : null,
        localDraftId: data['local_draft_id'] is String ? (data['local_draft_id'] as String).trim() : null,
        notes: data['notes'] is String ? data['notes'] as String : null,
        deduplicated: data['deduplicated'] as bool? ?? false,
        requestPayloadHash:
            data['request_payload_hash'] is String ? data['request_payload_hash'] as String : null,
        items: itemCheck.items,
        itemsInvalid: itemCheck.invalid,
        rawItemCount: itemCheck.rawLength,
        lineCount: parsedLineCount,
        lineCountInvalid: lineCountInvalid,
        currentPriceRevision: parseStrictPositiveInt(data['current_price_revision']) ?? 1,
        latestPriceRevision: data['latest_price_revision'] == null
            ? null
            : parseStrictPositiveInt(data['latest_price_revision']),
        latestStatus: data['latest_status'] is String ? data['latest_status'] as String : null,
        payablePaise: payable.value,
        payablePaiseInvalid: payable.invalid,
        taxablePaise: taxable.value,
        taxablePaiseInvalid: taxable.invalid,
        totalTaxPaise: totalTax.value,
        totalTaxPaiseInvalid: totalTax.invalid,
        cgstPaise: cgst.value,
        cgstPaiseInvalid: cgst.invalid,
        sgstPaise: sgst.value,
        sgstPaiseInvalid: sgst.invalid,
        igstPaise: igst.value,
        igstPaiseInvalid: igst.invalid,
        roundOffPaise: roundOff.value,
        roundOffPaiseInvalid: roundOff.invalid,
        taxRegime: data['tax_regime'] is String ? data['tax_regime'] as String : null,
        businessDate: data['business_date'] is String ? data['business_date'] as String : null,
        validationErrors: List<String>.unmodifiable(errors),
      );
    }
    throw StateError('Unexpected submit_order_atomic response: $data');
  }
}

class OrderReceiptLookupResult {
  final bool found;
  final bool foundInvalid;
  final String? orderId;
  final String? customerId;
  final String? submittedByUserId;
  final String? localDraftId;
  final String? requestPayloadHash;
  final String? notes;
  final List<Map<String, dynamic>> items;
  final bool itemsInvalid;
  final int rawItemCount;
  final int? lineCount;
  final bool lineCountInvalid;
  final int? payablePaise;
  final bool payablePaiseInvalid;
  final int? taxablePaise;
  final bool taxablePaiseInvalid;
  final int? totalTaxPaise;
  final bool totalTaxPaiseInvalid;
  final int? roundOffPaise;
  final bool roundOffPaiseInvalid;
  final String? taxRegime;
  final List<String> validationErrors;

  const OrderReceiptLookupResult({
    required this.found,
    this.foundInvalid = false,
    this.orderId,
    this.customerId,
    this.submittedByUserId,
    this.localDraftId,
    this.requestPayloadHash,
    this.notes,
    this.items = const [],
    this.itemsInvalid = false,
    this.rawItemCount = 0,
    this.lineCount,
    this.lineCountInvalid = false,
    this.payablePaise,
    this.payablePaiseInvalid = false,
    this.taxablePaise,
    this.taxablePaiseInvalid = false,
    this.totalTaxPaise,
    this.totalTaxPaiseInvalid = false,
    this.roundOffPaise,
    this.roundOffPaiseInvalid = false,
    this.taxRegime,
    this.validationErrors = const [],
  });

  /// True ONLY when the server returned an explicit, valid boolean `found: false` (`G01`, `G02`).
  bool get isAuthoritativelyAbsent => !found && !foundInvalid;

  bool get hasFinancialErrors =>
      payablePaiseInvalid ||
      taxablePaiseInvalid ||
      totalTaxPaiseInvalid ||
      roundOffPaiseInvalid;

  factory OrderReceiptLookupResult.fromRpc(dynamic data) {
    if (data is Map) {
      final map = Map<String, dynamic>.from(data);
      final errors = <String>[];
      final hasFound = map.containsKey('found');
      final rawFound = map['found'];
      // The lookup RPC returns exactly {"found": false} on absence.
      final contradictory = rawFound == false && map.length != 1;
      final bool foundInvalid = !hasFound || rawFound is! bool || contradictory;
      final bool found = !foundInvalid && (rawFound == true);
      if (contradictory) {
        errors.add('Receipt absence contains conflicting fields.');
      } else if (!hasFound) {
        errors.add('Receipt lookup response is missing required boolean "found" field.');
      } else if (rawFound is! bool) {
        errors.add('Receipt lookup "found" field must be a boolean (got ${rawFound.runtimeType}).');
      }
      final itemCheck = _parseRawReceiptItems(map['items'], requireNonEmpty: found);
      if (found && itemCheck.invalid && itemCheck.error != null) {
        errors.add(itemCheck.error!);
      }

      final hasLineCount = map.containsKey('line_count') && map['line_count'] != null;
      final parsedLineCount = hasLineCount ? parseStrictPositiveInt(map['line_count']) : null;
      final lineCountInvalid = found &&
          (!hasLineCount || parsedLineCount == null || parsedLineCount != itemCheck.rawLength);
      if (found && lineCountInvalid) {
        errors.add('Receipt lookup line_count invalid or mismatched with raw items length.');
      }

      final payable = _parseOptionalMoneyField(map, 'payable_paise');
      final taxable = _parseOptionalMoneyField(map, 'taxable_paise');
      final totalTax = _parseOptionalMoneyField(map, 'total_tax_paise');
      final roundOff = _parseOptionalMoneyField(map, 'round_off_paise', signed: true);

      if (found) {
        if (payable.invalid) errors.add('Invalid payable_paise value: "${map['payable_paise']}".');
        if (taxable.invalid) errors.add('Invalid taxable_paise value: "${map['taxable_paise']}".');
        if (totalTax.invalid) errors.add('Invalid total_tax_paise value: "${map['total_tax_paise']}".');
        if (roundOff.invalid) errors.add('Invalid round_off_paise value: "${map['round_off_paise']}".');
      }

      return OrderReceiptLookupResult(
        found: found,
        foundInvalid: foundInvalid,
        orderId: map['order_id'] is String ? (map['order_id'] as String).trim() : null,
        customerId: map['customer_id'] is String ? (map['customer_id'] as String).trim() : null,
        submittedByUserId:
            map['submitted_by_user_id'] is String ? (map['submitted_by_user_id'] as String).trim() : null,
        localDraftId: map['local_draft_id'] is String ? (map['local_draft_id'] as String).trim() : null,
        requestPayloadHash:
            map['request_payload_hash'] is String ? map['request_payload_hash'] as String : null,
        notes: map['notes'] is String ? map['notes'] as String : null,
        items: itemCheck.items,
        itemsInvalid: found && itemCheck.invalid,
        rawItemCount: itemCheck.rawLength,
        lineCount: parsedLineCount,
        lineCountInvalid: lineCountInvalid,
        payablePaise: payable.value,
        payablePaiseInvalid: found && payable.invalid,
        taxablePaise: taxable.value,
        taxablePaiseInvalid: found && taxable.invalid,
        totalTaxPaise: totalTax.value,
        totalTaxPaiseInvalid: found && totalTax.invalid,
        roundOffPaise: roundOff.value,
        roundOffPaiseInvalid: found && roundOff.invalid,
        taxRegime: map['tax_regime'] is String ? map['tax_regime'] as String : null,
        validationErrors: List<String>.unmodifiable(errors),
      );
    }
    return OrderReceiptLookupResult(
      found: false,
      foundInvalid: true,
      validationErrors: List<String>.unmodifiable([
        'Unexpected lookup_order_submission_receipt response type: ${data.runtimeType}.',
      ]),
    );
  }
}

/// Shared order submission and quote preview service backed by PostgreSQL RPCs
/// so prices, discounts, package multiples, credit limits, and idempotent
/// deduplication happen atomically on the server.
class OrderSubmissionService {
  OrderSubmissionService._();

  static List<Map<String, dynamic>> encodeItems(List<OrderLinePayload> items) =>
      items.map((e) => e.toJson()).toList();

  static Future<OrderSubmissionResult> submitAtomic({
    required String customerId,
    required List<OrderLinePayload> items,
    String? localDraftId,
    String? notes,
    DateTime? clientCreatedAt,
    int? expectedPayablePaise,
    int? expectedTaxablePaise,
    int? expectedTotalTaxPaise,
    int? expectedRoundOffPaise,
    String? expectedTaxRegime,
  }) async {
    final res = await supabase.rpc(
      'submit_order_atomic',
      params: {
        'p_customer_id': customerId,
        'p_items': encodeItems(items),
        'p_local_draft_id': localDraftId,
        'p_notes': notes,
        if (clientCreatedAt != null)
          'p_client_created_at': clientCreatedAt.toUtc().toIso8601String(),
        'p_expected_payable_paise': ?expectedPayablePaise,
        if (expectedTaxablePaise != null)
          'p_expected_taxable_paise': expectedTaxablePaise,
        if (expectedTotalTaxPaise != null)
          'p_expected_total_tax_paise': expectedTotalTaxPaise,
        if (expectedRoundOffPaise != null)
          'p_expected_round_off_paise': expectedRoundOffPaise,
        if (expectedTaxRegime != null)
          'p_expected_tax_regime': expectedTaxRegime,
      },
    );
    return OrderSubmissionResult.fromRpc(res);
  }

  static Future<OrderReceiptLookupResult> lookupReceipt({
    required String customerId,
    required String localDraftId,
  }) async {
    final res = await supabase.rpc(
      'lookup_order_submission_receipt',
      params: {
        'p_customer_id': customerId,
        'p_local_draft_id': localDraftId,
      },
    );
    return OrderReceiptLookupResult.fromRpc(res);
  }

  static Future<MoneyQuote> previewQuote({
    required String customerId,
    List<OrderLinePayload> items = const [],
    String? orderId,
    bool useOrderFlat = true,
    double orderDiscountPct = 0,
    List<Map<String, dynamic>> lineDiscounts = const [],
    bool clearOrderDiscount = false,
  }) async {
    final res = await supabase.rpc(
      'preview_order_quote',
      params: {
        'p_customer_id': customerId,
        'p_items': encodeItems(items),
        'p_order_id': orderId,
        'p_use_order_flat': useOrderFlat,
        'p_order_discount_pct': orderDiscountPct,
        'p_line_discounts': lineDiscounts,
        'p_clear_order_discount': clearOrderDiscount,
      },
    );
    if (res is Map<String, dynamic>) {
      return MoneyQuote.fromRpc(res);
    }
    throw StateError('Unexpected preview_order_quote response: $res');
  }
}
