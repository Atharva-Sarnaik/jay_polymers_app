import '../../shared/models/models.dart';
import '../pricing/money_engine.dart';
import '../supabase/supabase_client.dart';

class CreditLimitHelper {
  CreditLimitHelper._();

  /// Returns `null` if checkout is allowed, or a user-facing error message
  /// if [enforceCreditLimit] is true and the customer's credit limit is exceeded.
  /// Uses the authoritative server `compute_dealer_exposure_paise` aggregate
  /// and fixed-precision paise arithmetic (`F06`).
  static Future<String?> checkLimit({
    required Customer customer,
    required double cartTotal,
    required bool enforceCreditLimit,
    int? cartPayablePaise,
  }) async {
    if (!enforceCreditLimit || customer.isUnlimitedCredit) return null;

    int outstandingPaise = 0;
    try {
      final res = await supabase.rpc(
        'compute_dealer_exposure_paise',
        params: {'p_customer_id': customer.id},
      );
      if (res is num) {
        outstandingPaise = res.toInt();
      }
    } catch (_) {
      // Fallback to direct query using authoritative `payable_paise` or MoneyEngine
      final unpaidOrders = await supabase
          .from('orders')
          .select(
            'payable_paise, paid_amount, credit_paise, order_discount_pct, '
            'order_line_items(variant_id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate, gst_rate_pct_snapshot, variants(gst_rate_pct))',
          )
          .eq('customer_id', customer.id)
          .inFilter('status', ['SUBMITTED','CHIT_GENERATED','DISCOUNTED','INVOICED','SENT_TO_CUSTOMER']);

      for (final row in (unpaidOrders as List)) {
        final paidPaise = (((row['paid_amount'] as num?)?.toDouble() ?? 0) * 100).round();
        final storedPayable = (row['payable_paise'] as num?)?.toInt();
        final int totalPaise;
        if (storedPayable != null) {
          totalPaise = storedPayable;
        } else {
          final items = (row['order_line_items'] as List? ?? []);
          final orderDisc = (row['order_discount_pct'] as num?)?.toDouble() ?? 0;
          final quote = MoneyEngine.computeQuote(
            orderDiscountPct: orderDisc,
            lines: items.map((item) {
              final v = item['variants'] as Map<String, dynamic>?;
              return MoneyLineInput(
                variantId: (item['variant_id'] as String?) ?? '',
                qty: (item['qty'] as int?) ?? 0,
                mrp: (item['mrp_snapshot'] as num).toDouble(),
                stdDiscountPct: (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0,
                additionalDiscountPct: (item['additional_discount_rate'] as num?)?.toDouble() ?? 0,
                gstRatePct: (item['gst_rate_pct_snapshot'] as num?)?.toDouble() ??
                    (v?['gst_rate_pct'] as num?)?.toDouble() ??
                    18.0,
              );
            }).toList(),
          );
          totalPaise = quote.payablePaise;
        }
        final rem = totalPaise - paidPaise - ((row['credit_paise'] as num?)?.toInt() ?? 0);
        if (rem > 0) outstandingPaise += rem;
      }
    }

    final thisOrderPaise = cartPayablePaise ?? (cartTotal * 100).round();
    final limitPaise = (customer.creditLimit * 100).round();
    if (outstandingPaise + thisOrderPaise > limitPaise) {
      return 'Credit limit exceeded for ${customer.name}. '
          'Limit: ₹${(limitPaise / 100.0).toStringAsFixed(2)}, '
          'Outstanding: ₹${(outstandingPaise / 100.0).toStringAsFixed(2)}, '
          'This Order: ₹${(thisOrderPaise / 100.0).toStringAsFixed(2)}.';
    }
    return null;
  }
}
