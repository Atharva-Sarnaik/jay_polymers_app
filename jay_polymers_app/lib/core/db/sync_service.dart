import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../auth/auth_provider.dart';
import '../providers/connectivity_provider.dart';
import '../supabase/order_submission_service.dart';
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

      for (final bundle in pending) {
        final localOrder = bundle.order;
        if (bundle.items.isEmpty) continue;

        // Recheck authenticated session before each submission
        final preUser = _ref.read(authProvider).user;
        if (preUser == null || preUser.id != user.id) break;

        // Never submit another user's offline draft or an unowned legacy draft
        final ownerId = await OfflineRepository.getDraftOwner(localOrder.id);
        if (ownerId == null || ownerId != preUser.id) {
          continue;
        }

        try {
          final result = await OrderSubmissionService.submitAtomic(
            customerId: localOrder.customerId,
            localDraftId: localOrder.id,
            items: bundle.items
                .map((item) => OrderLinePayload(variantId: item.variantId, qty: item.qty))
                .toList(),
          );

          // Recheck authenticated session before clearing local pending state
          final postUser = _ref.read(authProvider).user;
          if (postUser == null || postUser.id != preUser.id) break;

          await OfflineRepository.markOrderSynced(localOrder.id, result.orderId);
          syncedCount++;
        } catch (_) {
          // Preserve conflicting or failed drafts locally for review; never clear pendingSync
          continue;
        }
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
