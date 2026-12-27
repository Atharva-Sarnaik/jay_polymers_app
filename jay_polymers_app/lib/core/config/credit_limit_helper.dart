import '../../shared/models/models.dart';
import '../supabase/supabase_client.dart';
import '../tally/tally_payment_sync.dart';

class CreditLimitHelper {
  CreditLimitHelper._();

  /// Returns `null` if checkout is allowed, or a user-facing error message
  /// if [enforceCreditLimit] is true and the customer's credit limit is exceeded.
  static Future<String?> checkLimit({
    required Customer customer,
    required double cartTotal,
    required bool enforceCreditLimit,
  }) async {
    if (!enforceCreditLimit || customer.isUnlimitedCredit) return null;

    final unpaidOrders = await supabase
        .from('orders')
        .select(
          'paid_amount, order_discount_pct, '
          'order_line_items(qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate, variants(gst_rate_pct))',
        )
        .eq('customer_id', customer.id)
        .neq('status', 'DRAFT')
        .neq('payment_status', 'PAID');

    double outstanding = 0;
    for (final row in (unpaidOrders as List)) {
      final items = (row['order_line_items'] as List? ?? []);
      final orderDisc = (row['order_discount_pct'] as num?)?.toDouble() ?? 0;
      final paidAmt = (row['paid_amount'] as num?)?.toDouble() ?? 0;
      final total = TallyPaymentSyncService.computeOrderGrandTotal(
        lineItems: items,
        orderDiscountPct: orderDisc,
      );
      final remaining = total - paidAmt;
      if (remaining > 0) outstanding += remaining;
    }

    if (outstanding + cartTotal > customer.creditLimit) {
      return 'Credit limit exceeded for ${customer.name}. '
          'Limit: ₹${customer.creditLimit.toStringAsFixed(2)}, '
          'Outstanding: ₹${outstanding.toStringAsFixed(2)}, '
          'This Order: ₹${cartTotal.toStringAsFixed(2)}.';
    }
    return null;
  }
}
