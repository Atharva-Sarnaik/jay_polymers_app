// ─────────────────────────────────────────────────────────────
// order_history_screen.dart — Rep: past orders with status stripe cards
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import '../../../core/supabase/queue_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/status_badge.dart';
import '../../customer/providers/customer_provider.dart';
import '../../../core/router/app_router.dart';
import 'package:go_router/go_router.dart';

const _pageSize = 50;
final _historyPages = StateProvider.autoDispose<List<QueueCursor>>((ref) {
  ref.watch(authProvider.select((a) => a.user?.id));
  return const [];
});

final myOrdersProvider = FutureProvider.autoDispose<List<Order>>((ref) async {
  final pages = ref.watch(_historyPages);
  final auth = ref.watch(authProvider);
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  final userId = auth.user?.id;
  if (userId == null) return [];

  final isCustomer = auth.role == AppRole.customer;

  String? customerId;
  if (isCustomer) {
    final customer = await ref.watch(currentCustomerProvider.future);
    customerId = customer?.id;
    if (customerId == null) throw StateError('Dealer unavailable');
  }

  final rows = await readQueuePage(
    size: _pageSize + 1,
    after: pages.isEmpty ? null : pages.last,
    fetch: (cursor, remaining) async {
      var query = supabase
          .from('orders')
          .select('*, customers(name)')
          .neq('status', 'DRAFT')
          .eq(isCustomer ? 'customer_id' : 'employee_id', customerId ?? userId);
      if (cursor != null) query = query.or(olderOrders(cursor));
      return query
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(remaining);
    },
  );
  return rows.map(Order.fromJson).toList();
});

class OrderHistoryScreen extends ConsumerWidget {
  const OrderHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ordersAsync = ref.watch(myOrdersProvider);
    final pages = ref.watch(_historyPages);
    final result = ordersAsync.asData?.value;
    final dateFmt = DateFormat('dd MMM yyyy, hh:mm a');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(
                bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'My Orders',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Track submitted orders and invoice statuses',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh orders',
                  onPressed: () {
                    ref.invalidate(_historyPages);
                    ref.invalidate(myOrdersProvider);
                  },
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          Expanded(
            child: ordersAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: AppTheme.accentPrimary),
              ),
              error: (e, _) => Center(
                child: const Text(
                  'Order history unavailable. Refresh to try again.',
                  style: const TextStyle(color: AppTheme.errorRed),
                ),
              ),
              data: (orders) => orders.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.receipt_long_outlined,
                            size: 56,
                            color: AppTheme.textMuted,
                          ),
                          SizedBox(height: 14),
                          Text(
                            'No orders yet',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      key: ValueKey(pages.length),
                      itemCount: orders.length.clamp(0, _pageSize),
                      itemBuilder: (_, i) {
                        final o = orders[i];
                        return AppCard(
                          margin: const EdgeInsets.only(bottom: 8),
                          statusColor: AppTheme.statusColor(o.status),
                          padding: const EdgeInsets.all(14),
                          onTap: () {
                            final role = ref.read(authProvider).role;
                            if (role == AppRole.customer) {
                              context.push(
                                AppRoutes.customerOrderDetail.replaceFirst(
                                  ':orderId',
                                  o.id,
                                ),
                              );
                            }
                          },
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      o.customerName ?? 'Customer',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Order #${o.id.substring(0, 8)}',
                                      style: AppTheme.monoCodeSmall,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      dateFmt.format(o.createdAt.toLocal()),
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.textMuted,
                                      ),
                                    ),
                                    if (o.invoiceNumber != null) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Invoice: ${o.invoiceNumber}',
                                        style: AppTheme.monoCodeSmall.copyWith(
                                          color: AppTheme.statusSuccess,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              StatusBadge(status: o.status),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
          if (pages.isNotEmpty || (result?.length ?? 0) > _pageSize)
            SafeArea(
              top: false,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Newer orders',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: pages.isEmpty || ordersAsync.isLoading
                        ? null
                        : () {
                            ref.read(_historyPages.notifier).state = pages
                                .sublist(0, pages.length - 1);
                          },
                  ),
                  Text('Page ${pages.length + 1}'),
                  IconButton(
                    tooltip: 'Older orders',
                    icon: const Icon(Icons.chevron_right),
                    onPressed:
                        ordersAsync.isLoading ||
                            result == null ||
                            result.length <= _pageSize
                        ? null
                        : () {
                            final last = result[_pageSize - 1];
                            ref.read(_historyPages.notifier).state = [
                              ...pages,
                              (createdAt: last.createdAt, id: last.id),
                            ];
                          },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
