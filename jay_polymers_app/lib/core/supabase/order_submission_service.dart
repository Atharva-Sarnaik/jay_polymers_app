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

class OrderSubmissionResult {
  final String orderId;
  final bool deduplicated;

  const OrderSubmissionResult({
    required this.orderId,
    required this.deduplicated,
  });

  factory OrderSubmissionResult.fromRpc(dynamic data) {
    if (data is Map<String, dynamic>) {
      return OrderSubmissionResult(
        orderId: data['order_id'] as String,
        deduplicated: data['deduplicated'] as bool? ?? false,
      );
    }
    throw StateError('Unexpected submit_order_atomic response: $data');
  }
}

/// Shared order submission service backed by PostgreSQL `submit_order_atomic`
/// RPC so prices, discounts, package multiples, credit limits, and idempotent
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
  }) async {
    final res = await supabase.rpc(
      'submit_order_atomic',
      params: {
        'p_customer_id': customerId,
        'p_items': encodeItems(items),
        'p_local_draft_id': localDraftId,
        'p_notes': notes,
      },
    );
    return OrderSubmissionResult.fromRpc(res);
  }
}
