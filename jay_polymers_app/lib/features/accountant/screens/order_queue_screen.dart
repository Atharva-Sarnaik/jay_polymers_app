// ─────────────────────────────────────────────────────────────
// order_queue_screen.dart — Accountant: paginated order inbox
// Single-query joins + debounced Realtime + server-side filters
// to sustain 1,000+ concurrent order bursts without N+1 storms.
// ─────────────────────────────────────────────────────────────
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/status_badge.dart';

final customerNameProvider = FutureProvider.autoDispose.family<String, String>((ref, customerId) async {
  final data = await supabase.from('customers').select('name').eq('id', customerId).single();
  return data['name'] as String;
});

final repNameProvider = FutureProvider.autoDispose.family<String, String?>((ref, String? employeeId) async {
  if (employeeId == null) return 'Customer Direct';
  final res = await supabase.rpc('get_authorized_rep_names', params: {
    'p_rep_ids': [employeeId],
  });
  final list = res as List<dynamic>;
  if (list.isEmpty) return 'Unknown Representative';
  final row = list.first as Map<String, dynamic>;
  return (row['full_name'] as String?) ?? 'Unknown Representative';
});

final pendingApprovalCountsProvider = FutureProvider.autoDispose<Map<String, int>>((ref) async {
  final res = await supabase.rpc('get_pending_approval_counts');
  final map = Map<String, dynamic>.from(res as Map);
  return {
    'pending_customers': (map['pending_customers'] as num?)?.toInt() ?? 0,
    'pending_staff': (map['pending_staff'] as num?)?.toInt() ?? 0,
    'total_pending': (map['total_pending'] as num?)?.toInt() ?? 0,
  };
});

final orderQueueFilterProvider = StateProvider<String>((ref) => 'All');

class OrderQueueState {
  final List<Order> orders;
  final bool hasMore;
  final bool pageFailed;
  final bool loadingMore;

  const OrderQueueState({
    required this.orders,
    this.hasMore = false,
    this.pageFailed = false,
    this.loadingMore = false,
  });

  OrderQueueState copyWith({
    List<Order>? orders,
    bool? hasMore,
    bool pageFailed = false,
    bool? loadingMore,
  }) =>
      OrderQueueState(
        pageFailed: pageFailed,
        orders: orders ?? this.orders,
        hasMore: hasMore ?? this.hasMore,
        loadingMore: loadingMore ?? this.loadingMore,
      );
}

class OrderQueueController extends AutoDisposeAsyncNotifier<OrderQueueState> {
  static const int pageSize = 50;
  RealtimeChannel? _channel;
  Timer? _debounce;
  int _generation = 0;

  String? _statusForFilter(String filter) {
    switch (filter) {
      case 'New':
        return 'SUBMITTED';
      case 'Chit Sent':
        return 'CHIT_GENERATED';
      case 'Ready to Invoice':
        return 'DISCOUNTED';
      case 'Complete':
        return 'INVOICED';
      default:
        return null;
    }
  }

  Future<List<Order>> _fetchPage(String filter, Order? last) async {
    final status = _statusForFilter(filter);
    final result = await supabase.rpc('accounting_queue_page', params: {
      'p_status': status,
      'p_before': last?.createdAt.toUtc().toIso8601String(),
      'p_id': last?.id,
      'p_limit': pageSize,
    });
    return (result as List).cast<Map<String, dynamic>>().map(Order.fromJson).toList();
  }

  void _ensureRealtimeListener() {
    if (_channel != null) return;
    final lifecycle = AppLifecycleListener(onResume: refresh);
    var disposed = false;
    void scheduleRefresh() {
      if (disposed) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 650), refresh);
    }
    _channel = supabase.channel('order-queue-changes')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'orders',
        callback: (_) => scheduleRefresh(),
      )
      ..subscribe((status, _) {
        if (status == RealtimeSubscribeStatus.subscribed) scheduleRefresh();
      });

    ref.onDispose(() {
      disposed = true;
      ++_generation;
      lifecycle.dispose();
      _debounce?.cancel();
      if (_channel != null) {
        supabase.removeChannel(_channel!);
        _channel = null;
      }
    });
  }

  @override
  Future<OrderQueueState> build() async {
    ++_generation;
    _ensureRealtimeListener();
    final filter = ref.watch(orderQueueFilterProvider);
    final firstPage = await _fetchPage(filter, null);
    return OrderQueueState(
      orders: firstPage,
      hasMore: firstPage.length >= pageSize,
    );
  }

  Future<void> refresh() async {
    final request = ++_generation;
    final filter = ref.read(orderQueueFilterProvider);
    ref.invalidate(pendingApprovalCountsProvider);
    try {
      final firstPage = await _fetchPage(filter, null);
      if (request != _generation) return;
      state = AsyncData(
        OrderQueueState(
          orders: firstPage,
          hasMore: firstPage.length >= pageSize,
        ),
      );
    } catch (e, st) {
      if (request == _generation) state = AsyncError(e, st);
    }
  }

  Future<void> loadMore() async {
    final current = state.valueOrNull;
    if (current == null || current.loadingMore || !current.hasMore) return;

    final request = _generation;
    state = AsyncData(current.copyWith(loadingMore: true));
    final filter = ref.read(orderQueueFilterProvider);
    try {
      final next = await _fetchPage(filter, current.orders.last);
      if (request != _generation || state.valueOrNull?.loadingMore != true) return;
      state = AsyncData(
        OrderQueueState(
          orders: [...current.orders, ...next],
          hasMore: next.length >= pageSize,
          loadingMore: false,
        ),
      );
    } catch (_) {
      if (request != _generation || state.valueOrNull?.loadingMore != true) return;
      state = AsyncData(current.copyWith(loadingMore: false, pageFailed: true));
    }
  }
}

final orderQueueControllerProvider =
    AutoDisposeAsyncNotifierProvider<OrderQueueController, OrderQueueState>(
  OrderQueueController.new,
);

class OrderQueueScreen extends ConsumerWidget {
  const OrderQueueScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queueAsync = ref.watch(orderQueueControllerProvider);
    final compact = MediaQuery.sizeOf(context).width < 760;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
            ),
            child: Flex(
              direction: compact ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!compact) const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Order Queue',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Actionable orders awaiting chit generation, discounting, or invoicing',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Consumer(builder: (context, ref, _) {
                      final countsAsync = ref.watch(pendingApprovalCountsProvider);
                      return countsAsync.when(
                        loading: () => const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        error: (_, _) => const Chip(
                          label: Text('Approvals unavailable', style: TextStyle(fontSize: 11, color: AppTheme.errorRed)),
                        ),
                        data: (c) => Chip(
                          label: Text(
                            'Pending Approvals: ${c['total_pending'] ?? 0}',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      );
                    }),
                    const SizedBox(width: 8),
                    AppPrimaryButton(
                      label: 'New Bill',
                      icon: Icons.point_of_sale_outlined,
                      height: 36,
                      onPressed: () => context.go(BillingPaths.of(context).newBill),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.refresh_rounded),
                      tooltip: 'Refresh Queue',
                      onPressed: () {
                        ref.invalidate(pendingApprovalCountsProvider);
                        ref.read(orderQueueControllerProvider.notifier).refresh();
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          const _StatusFilterChips(),

          Expanded(
            child: queueAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Queue unavailable. Check your connection and retry.', style: const TextStyle(color: AppTheme.errorRed)),
                      const SizedBox(height: 12),
                      AppSecondaryButton(
                        label: 'Retry',
                        onPressed: () => ref.read(orderQueueControllerProvider.notifier).refresh(),
                      ),
                    ],
                  ),
                ),
              ),
              data: (queueState) {
                final actionable = queueState.orders;
                if (actionable.isEmpty) {
                  return const Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.inbox_outlined, size: 56, color: AppTheme.textMuted),
                        SizedBox(height: 14),
                        Text('No orders in this view', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                        SizedBox(height: 4),
                        Text('Try selecting a different status filter above.', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                      ],
                    ),
                  );
                }

                return RefreshIndicator(
                  color: AppTheme.accentPrimary,
                  onRefresh: () => ref.read(orderQueueControllerProvider.notifier).refresh(),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final pad = Responsive.pagePadding(context);
                      final cols = Responsive.gridColumns(
                        constraints.maxWidth,
                        mobile: 1,
                        tablet: 2,
                        desktop: 2,
                        wideDesktop: 3,
                      );

                      final footer = queueState.hasMore
                          ? Padding(
                              padding: const EdgeInsets.only(top: 12, bottom: 20),
                              child: Center(
                                child: AppSecondaryButton(
                                  label: queueState.loadingMore ? 'Loading...' : queueState.pageFailed ? 'Retry loading orders' : 'Load More Orders',
                                  isLoading: queueState.loadingMore,
                                  onPressed: queueState.loadingMore
                                      ? null
                                      : () => ref.read(orderQueueControllerProvider.notifier).loadMore(),
                                ),
                              ),
                            )
                          : const SizedBox(height: 12);

                      if (cols == 1) {
                        return ListView.builder(
                          padding: pad,
                          itemCount: actionable.length + 1,
                          itemBuilder: (_, i) => i < actionable.length
                              ? _OrderQueueCard(order: actionable[i])
                              : footer,
                        );
                      }

                      const spacing = 12.0;
                      final cardWidth = (constraints.maxWidth - pad.horizontal - spacing * (cols - 1)) / cols;
                      return SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: pad,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: spacing,
                              runSpacing: spacing,
                              children: actionable
                                  .map((o) => SizedBox(width: cardWidth, child: _OrderQueueCard(order: o)))
                                  .toList(),
                            ),
                            footer,
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusFilterChips extends ConsumerWidget {
  const _StatusFilterChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedFilter = ref.watch(orderQueueFilterProvider);
    final filters = ['All', 'New', 'Chit Sent', 'Ready to Invoice', 'Complete'];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Row(
        children: filters.map((f) {
          final isSelected = f == selectedFilter;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: Text(f),
              selected: isSelected,
              backgroundColor: AppTheme.surfacePrimary,
              selectedColor: AppTheme.accentTint,
              labelStyle: TextStyle(
                color: isSelected ? AppTheme.accentPrimary : AppTheme.textSecondary,
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
              ),
              side: BorderSide(
                color: isSelected ? AppTheme.accentPrimary : AppTheme.cardBorder,
                width: isSelected ? 1 : 0.5,
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              showCheckmark: false,
              onSelected: (_) => ref.read(orderQueueFilterProvider.notifier).state = f,
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _OrderQueueCard extends StatelessWidget {
  final Order order;
  const _OrderQueueCard({required this.order});

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat('dd MMM yyyy, hh:mm a');
    final paths = BillingPaths.of(context);
    final (actionLabel, actionIcon, actionRoute) = _nextAction(paths, order);
    final customerName = order.customerName ?? 'Customer #${order.customerId.substring(0, 6)}';
    final placedBy = order.employeeName ?? (order.employeeId == null ? 'Customer Direct' : 'Sales Rep');

    return AppCard(
      margin: const EdgeInsets.only(bottom: 10),
      statusColor: AppTheme.statusColor(order.status),
      padding: const EdgeInsets.all(16),
      onTap: () => context.push(paths.orderDetail.replaceFirst(':orderId', order.id)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      customerName,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textPrimary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Order #${order.id.substring(0, 8)}',
                          style: AppTheme.monoCodeSmall,
                        ),
                        if (order.orderOrigin == 'COUNTER')
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: AppTheme.accentTint,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'Counter',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.accentPrimary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Placed by: $placedBy',
                      style: const TextStyle(fontSize: 12, color: AppTheme.accentPrimary, fontWeight: FontWeight.w500),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      dateFmt.format(order.createdAt.toLocal()),
                      style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
              StatusBadge(status: order.status),
            ],
          ),

          if(order.dispatchedAt!=null) const Text('Dispatched'),
          if(order.creditPaise>0) Text('Credit note ₹${(order.creditPaise/100).toStringAsFixed(2)}'),
          if (order.invoiceNumber != null) ...[
            const SizedBox(height: 6),
            Text(
              'Invoice: ${order.invoiceNumber}',
              style: AppTheme.monoCodeSmall.copyWith(color: AppTheme.statusSuccess, fontWeight: FontWeight.w600),
            ),
          ],

          const SizedBox(height: 14),

          // Exactly ONE primary action per card
          if (actionLabel != null)
            AppPrimaryButton(
              label: actionLabel,
              icon: actionIcon,
              width: double.infinity,
              height: 40,
              onPressed: () => context.push(actionRoute!.replaceFirst(':orderId', order.id)),
            )
          else
            Row(
              children: [
                const Icon(Icons.check_circle_rounded, size: 16, color: AppTheme.statusSuccess),
                const SizedBox(width: 6),
                const Text('Complete', style: TextStyle(color: AppTheme.statusSuccess, fontWeight: FontWeight.w600, fontSize: 13)),
                const Spacer(),
                AppSecondaryButton(
                  label: 'View Order',
                  height: 36,
                  onPressed: () => context.push(paths.orderDetail.replaceFirst(':orderId', order.id)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  (String?, IconData?, String?) _nextAction(BillingPaths paths, Order order) {
    if(order.invoiceStage!=null && order.invoiceStage!='READY'){
      return (switch(order.invoiceStage){
        'PDF_PENDING'=>order.tallySyncStatus=='POSTED'?'Voucher confirmed, PDF pending':'Complete invoice PDF',
        'REVIEW'=>'Review voucher discrepancy',
        _=>'Check invoice progress',
      },Icons.sync,paths.invoice);
    }
    if(const ['CANCELLED','REJECTED','SENT_TO_CUSTOMER'].contains(order.status)){
      return ('View history',Icons.history,paths.orderDetail);
    }
    switch (order.status) {
      case 'SUBMITTED':
        return ('Generate Chit', Icons.print_outlined, paths.orderDetail);
      case 'CHIT_GENERATED':
        return ('Apply Discount', Icons.discount_outlined, paths.discount);
      case 'DISCOUNTED':
        return ('Generate Invoice', Icons.receipt_long_outlined, paths.invoice);
      case 'INVOICED':
        return ('View & Print Invoice', Icons.picture_as_pdf_outlined, paths.orderDetail);
      default:
        return (null, null, null);
    }
  }
}
