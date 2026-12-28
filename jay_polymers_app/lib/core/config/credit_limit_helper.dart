import '../../shared/models/models.dart';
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

    final int outstandingPaise;
    try {
      final res = await supabase.rpc(
        'compute_dealer_exposure_paise',
        params: {'p_customer_id': customer.id},
      );
      if (res is! int || res < 0) throw const FormatException();
      outstandingPaise = res;
    } catch (_) {
      return 'Credit balance unavailable. Check your connection and try again.';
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
