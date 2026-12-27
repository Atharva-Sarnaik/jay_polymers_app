import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../shared/models/models.dart';

/// Explicit dealer selection scoped by authenticated user ID (cleared on user change/logout).
final selectedDealerIdByUserProvider = StateProvider<({String userId, String? dealerId})?>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  if (userId == null) return null;
  return (userId: userId, dealerId: null);
});

/// Lists all ACTIVE dealer memberships for the logged-in user (no legacy ID fallback).
final activeDealerMembershipsProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  final user = ref.watch(authProvider.select((s) => s.user));
  if (user == null) return const [];

  final rows = await supabase
      .from('dealer_memberships')
      .select('customer_id, is_primary, customers!inner(*)')
      .eq('user_id', user.id)
      .eq('lifecycle_state', 'ACTIVE')
      .order('is_primary', ascending: false);

  final list = rows as List;
  final result = <Customer>[];
  for (final raw in list) {
    final map = raw as Map<String, dynamic>;
    final custJson = map['customers'] as Map<String, dynamic>?;
    if (custJson != null && (custJson['lifecycle_state'] as String? ?? '').toUpperCase() == 'ACTIVE') {
      result.add(Customer.fromJson(custJson));
    }
  }
  return result;
});

/// Fetches the [Customer] dealer record linked to the logged-in user via verified membership.
/// - 1 active membership: auto-selects it.
/// - >1 active memberships: requires explicit selection via [selectedDealerIdByUserProvider].
final currentCustomerProvider = FutureProvider.autoDispose<Customer?>((ref) async {
  final user = ref.watch(authProvider.select((s) => s.user));
  if (user == null) return null;

  final dealers = await ref.watch(activeDealerMembershipsProvider.future);
  if (dealers.isEmpty) return null;
  if (dealers.length == 1) return dealers.first;

  final sel = ref.watch(selectedDealerIdByUserProvider);
  if (sel == null || sel.userId != user.id || sel.dealerId == null) {
    return null;
  }
  for (final d in dealers) {
    if (d.id == sel.dealerId) return d;
  }
  return null;
});
