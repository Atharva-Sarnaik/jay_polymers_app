// ─────────────────────────────────────────────────────────────
// sync_indicator.dart — Scoped sync status indicator & review dialog
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/db/offline_repository.dart';
import '../../core/db/sync_service.dart';
import '../../core/providers/connectivity_provider.dart';
import '../../core/theme/app_theme.dart';

class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  Future<void> _showOutboxDialog(BuildContext context, WidgetRef ref, String userId) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StreamBuilder<List<OfflineOrderBundle>>(
        stream: OfflineRepository.watchPendingOrders(ownerUserId: userId),
        builder: (ctx, snapshot) {
          final bundles = snapshot.data ?? const <OfflineOrderBundle>[];
          final reviewCount = bundles.where((b) => b.order.syncState == OfflineSyncStates.needsReview).length;
          final eligibleCount = bundles.length - reviewCount;
          return AlertDialog(
            title: const Text('Offline Orders & Sync Queue'),
            content: SizedBox(
              width: 440,
              child: !snapshot.hasData
                  ? const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
                  : bundles.isEmpty
                      ? const Text('No pending or review orders for your account.')
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: bundles.length,
                          separatorBuilder: (_, _) => const Divider(height: 12),
                          itemBuilder: (_, idx) {
                            final b = bundles[idx];
                            final qtySum = b.items.fold<int>(0, (s, i) => s + i.qty);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${b.order.customerName} · $qtySum pcs',
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'State: ${b.order.syncState} · Attempts: ${b.order.attemptCount}',
                                  style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                ),
                                if (b.order.lastError != null && b.order.lastError!.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      b.order.lastError!,
                                      style: const TextStyle(fontSize: 11, color: AppTheme.errorRed),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  final json = await OfflineRepository.exportOwnerDraftsJson(ownerUserId: userId);
                  await Clipboard.setData(ClipboardData(text: json));
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(content: Text('Exported pending orders JSON to clipboard.')),
                    );
                  }
                },
                child: const Text('Export JSON'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close'),
              ),
              if (ref.read(isOnlineProvider) && eligibleCount > 0)
                FilledButton(
                  onPressed: () async {
                    final synced = await ref.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true);
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        SnackBar(
                          content: Text(synced > 0
                              ? 'Synced $synced offline order(s)!'
                              : 'No orders synced; check items marked NEEDS_REVIEW.'),
                          backgroundColor: synced > 0 ? AppTheme.statusSuccess : AppTheme.statusPending,
                        ),
                      );
                    }
                  },
                  child: const Text('Retry Eligible'),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOnline = ref.watch(isOnlineProvider);
    final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;
    final userId = ref.watch(authProvider.select((s) => s.user?.id));

    final Color dotColor;
    final Color bgColor;
    final String label;

    if (!isOnline) {
      dotColor = AppTheme.textMuted;
      bgColor = const Color(0xFFF3F4F6);
      label = pendingCount > 0 ? 'Offline ($pendingCount pending)' : 'Offline';
    } else if (pendingCount > 0) {
      dotColor = AppTheme.statusPending;
      bgColor = AppTheme.statusPendingBg;
      label = 'Sync ($pendingCount)';
    } else {
      dotColor = AppTheme.statusSuccess;
      bgColor = AppTheme.statusSuccessBg;
      label = 'Online';
    }

    return InkWell(
      onTap: userId != null && pendingCount > 0
          ? () => _showOutboxDialog(context, ref, userId)
          : null,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: dotColor.withValues(alpha: 0.25), width: 0.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: dotColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
