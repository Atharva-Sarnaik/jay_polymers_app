import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../auth/auth_provider.dart';
import '../providers/connectivity_provider.dart';
import '../supabase/supabase_client.dart';
import 'offline_repository.dart';

final pendingSyncCountProvider = StreamProvider<int>((ref) {
  return OfflineRepository.watchPendingSyncCount();
});

class SyncService {
  final Ref _ref;
  bool _isSyncing = false;

  SyncService(this._ref);

  /// Pushes all pending offline orders to Supabase, deduplicating by `local_draft_id`.
  Future<int> syncPendingOrders() async {
    if (_isSyncing) return 0;

    final authState = _ref.read(authProvider);
    final user = authState.user;
    if (user == null) return 0;

    final isOnline = _ref.read(isOnlineProvider);
    if (!isOnline) return 0;

    _isSyncing = true;
    int syncedCount = 0;

    try {
      final pending = await OfflineRepository.getPendingOrders();
      final isCustomer = authState.role == AppRole.customer;

      for (final bundle in pending) {
        final localOrder = bundle.order;

        // Deduplicate: check if this local_draft_id was already synced
        final existing = await supabase
            .from('orders')
            .select('id')
            .eq('local_draft_id', localOrder.id)
            .maybeSingle();

        String remoteOrderId;
        if (existing != null) {
          remoteOrderId = existing['id'] as String;
        } else {
          final orderRes = await supabase
              .from('orders')
              .insert({
                'customer_id': localOrder.customerId,
                'employee_id': isCustomer ? null : user.id,
                'status': 'SUBMITTED',
                'local_draft_id': localOrder.id,
                'submitted_at': localOrder.createdAt.toIso8601String(),
              })
              .select('id')
              .single();

          remoteOrderId = orderRes['id'] as String;

          if (bundle.items.isNotEmpty) {
            await supabase.from('order_line_items').insert(
                  bundle.items
                      .map((item) => {
                            'order_id': remoteOrderId,
                            'variant_id': item.variantId,
                            'qty': item.qty,
                            'mrp_snapshot': item.mrpSnapshot,
                            'std_discount_rate_snapshot': item.stdDiscountRateSnapshot,
                          })
                      .toList(),
                );
          }
        }

        await OfflineRepository.markOrderSynced(localOrder.id, remoteOrderId);
        syncedCount++;
      }
    } finally {
      _isSyncing = false;
    }

    return syncedCount;
  }
}

final syncServiceProvider = Provider<SyncService>((ref) => SyncService(ref));

/// Watches connectivity and automatically syncs pending offline orders when online.
final syncAutoTriggerProvider = Provider<void>((ref) {
  ref.listen<bool>(isOnlineProvider, (prev, next) {
    if (next == true) {
      ref.read(syncServiceProvider).syncPendingOrders();
    }
  });
});
