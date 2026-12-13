// ─────────────────────────────────────────────────────────────
// order_queue_screen.dart — Accountant: the order inbox
// Each card shows ONE clear primary action button and 3px status stripe.
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/status_badge.dart';

final orderQueueProvider = StreamProvider.autoDispose<List<Order>>((ref) {
  return supabase
      .from('orders')
      .stream(primaryKey: ['id'])
      .order('created_at', ascending: false)
      .map((data) => data.map((j) {
            return Order(
              id: j['id'] as String,
              customerId: j['customer_id'] as String,
              employeeId: j['employee_id'] as String?,
              status: j['status'] as String,
              orderDiscountPct: (j['order_discount_pct'] as num?)?.toDouble(),
              chitPdfUrl: j['chit_pdf_url'] as String?,
              invoicePdfUrl: j['invoice_pdf_url'] as String?,
              invoiceNumber: j['invoice_number'] as String?,
              createdAt: DateTime.parse(j['created_at'] as String),
              updatedAt: DateTime.parse(j['updated_at'] as String),
              customerName: null,
            );
          }).toList());
});

final customerNameProvider = FutureProvider.autoDispose.family<String, String>((ref, customerId) async {
  final data = await supabase.from('customers').select('name').eq('id', customerId).single();
  return data['name'] as String;
});

final repNameProvider = FutureProvider.autoDispose.family<String, String?>((ref, String? employeeId) async {
  if (employeeId == null) return 'Customer Direct';
  try {
    final data = await supabase.from('profiles').select('full_name, id, role').eq('id', employeeId).maybeSingle();
    if (data == null) return 'Sales Rep';
    return data['full_name'] as String? ?? 'Sales Rep';
  } catch (e) {
    return 'Sales Rep';
  }
});

final orderQueueFilterProvider = StateProvider.autoDispose<String>((ref) => 'All');

class OrderQueueScreen extends ConsumerWidget {
  const OrderQueueScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queueAsync = ref.watch(orderQueueProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: const Column(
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

          // Filter chips
          const _StatusFilterChips(),

          Expanded(
            child: queueAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (orders) {
                final currentFilter = ref.watch(orderQueueFilterProvider);

                var actionable = orders.where((o) => o.status != 'DRAFT').toList();

                if (currentFilter == 'New') {
                  actionable = actionable.where((o) => o.status == 'SUBMITTED').toList();
                } else if (currentFilter == 'Chit Sent') {
                  actionable = actionable.where((o) => o.status == 'CHIT_GENERATED').toList();
                } else if (currentFilter == 'Ready to Invoice') {
                  actionable = actionable.where((o) => o.status == 'DISCOUNTED').toList();
                } else if (currentFilter == 'Complete') {
                  actionable = actionable.where((o) => o.status == 'INVOICED').toList();
                }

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
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final pad = Responsive.pagePadding(context);
                    final cols = Responsive.gridColumns(
                      constraints.maxWidth,
                      mobile: 1,
                      tablet: 2,
                      desktop: 2,
                      wideDesktop: 3,
                    );
                    if (cols == 1) {
                      return ListView.builder(
                        padding: pad,
                        itemCount: actionable.length,
                        itemBuilder: (_, i) => _OrderQueueCard(order: actionable[i]),
                      );
                    }
                    const spacing = 12.0;
                    final cardWidth = (constraints.maxWidth - pad.horizontal - spacing * (cols - 1)) / cols;
                    return SingleChildScrollView(
                      padding: pad,
                      child: Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: actionable
                            .map((o) => SizedBox(width: cardWidth, child: _OrderQueueCard(order: o)))
                            .toList(),
                      ),
                    );
                  },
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

class _OrderQueueCard extends ConsumerWidget {
  final Order order;
  const _OrderQueueCard({required this.order});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customerNameAsync = ref.watch(customerNameProvider(order.customerId));
    final repNameAsync = ref.watch(repNameProvider(order.employeeId));
    final dateFmt = DateFormat('dd MMM yyyy, hh:mm a');

    final (actionLabel, actionIcon, actionRoute) = _nextAction(order);

    return AppCard(
      margin: const EdgeInsets.only(bottom: 10),
      statusColor: AppTheme.statusColor(order.status),
      padding: const EdgeInsets.all(16),
      onTap: () => context.push(AppRoutes.accountantOrderDetail.replaceFirst(':orderId', order.id)),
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
                    customerNameAsync.when(
                      loading: () => const Text('Loading...', style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
                      error: (_, _) => Text(order.customerId.substring(0, 8), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textPrimary)),
                      data: (name) => Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textPrimary)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Order #${order.id.substring(0, 8)}',
                      style: AppTheme.monoCodeSmall,
                    ),
                    const SizedBox(height: 3),
                    repNameAsync.when(
                      loading: () => const SizedBox.shrink(),
                      error: (_, _) => const SizedBox.shrink(),
                      data: (name) => Text(
                        'Placed by: $name',
                        style: const TextStyle(fontSize: 12, color: AppTheme.accentPrimary, fontWeight: FontWeight.w500),
                      ),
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
                  onPressed: () => context.push(AppRoutes.accountantOrderDetail.replaceFirst(':orderId', order.id)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  (String?, IconData?, String?) _nextAction(Order order) {
    switch (order.status) {
      case 'SUBMITTED':
        return ('Generate Chit', Icons.print_outlined, AppRoutes.accountantOrderDetail);
      case 'CHIT_GENERATED':
        return ('Apply Discount', Icons.discount_outlined, AppRoutes.accountantDiscount);
      case 'DISCOUNTED':
        return ('Generate Invoice', Icons.receipt_long_outlined, AppRoutes.accountantInvoice);
      case 'INVOICED':
        return ('View & Print Invoice', Icons.picture_as_pdf_outlined, AppRoutes.accountantOrderDetail);
      default:
        return (null, null, null);
    }
  }
}
