// ─────────────────────────────────────────────────────────────
// sync_indicator.dart — Live sync status indicator with pending count
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/sync_service.dart';
import '../../core/providers/connectivity_provider.dart';
import '../../core/theme/app_theme.dart';

class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOnline = ref.watch(isOnlineProvider);
    final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;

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
      onTap: isOnline && pendingCount > 0
          ? () async {
              final synced = await ref.read(syncServiceProvider).syncPendingOrders();
              if (context.mounted && synced > 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Synced $synced offline order(s)!'),
                    backgroundColor: AppTheme.statusSuccess,
                  ),
                );
              }
            }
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
