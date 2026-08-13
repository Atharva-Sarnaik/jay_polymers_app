// ─────────────────────────────────────────────────────────────
// order_queue_screen.dart — Accountant: the order inbox
// Each card shows ONE clear next action button.
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/status_badge.dart';

final orderQueueProvider = StreamProvider.autoDispose<List<Order>>((ref) {
  return supabase
      .from('orders')
      .stream(primaryKey: ['id'])
      .order('created_at', ascending: false)
      .map((data) => data.map((j) {
            // stream doesn't support joins so we get basic fields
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
              customerName: null, // loaded in detail view
            );
          }).toList());
});

final customerNameProvider = FutureProvider.autoDispose.family<String, String>((ref, customerId) async {
  final data = await supabase.from('customers').select('name').eq('id', customerId).single();
  return data['name'] as String;
});

final repNameProvider = FutureProvider.autoDispose.family<String, String?>((ref, String? employeeId) async {
  if (employeeId == null) return 'Customer Self-Order';
  print('repNameProvider: Fetching for employee_id = $employeeId');
  try {
    final data = await supabase.from('profiles').select('full_name, id, role').eq('id', employeeId).maybeSingle();
    print('repNameProvider: Got data = $data');
    if (data == null) return 'Unknown Rep';
    return data['full_name'] as String? ?? 'No Name';
  } catch (e) {
    print('repNameProvider: ERROR = $e');
    return 'Unknown Rep';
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
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Order Queue', style: Theme.of(context).textTheme.displayMedium),
              Text('Orders awaiting action', style: Theme.of(context).textTheme.bodyMedium),
            ]),
          ),

          // Filter tabs
          const _StatusFilterTabs(),

          Expanded(
            child: queueAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (orders) {
                final currentFilter = ref.watch(orderQueueFilterProvider);
                
                var actionable = orders.where((o) => o.status != 'DRAFT').toList();
                
                // Apply filter
                if (currentFilter == 'New') actionable = actionable.where((o) => o.status == 'SUBMITTED').toList();
                else if (currentFilter == 'Chit Sent') actionable = actionable.where((o) => o.status == 'CHIT_GENERATED').toList();
                else if (currentFilter == 'Ready to Invoice') actionable = actionable.where((o) => o.status == 'DISCOUNTED').toList();
                else if (currentFilter == 'Complete') actionable = actionable.where((o) => o.status == 'INVOICED').toList();
                
                if (actionable.isEmpty) {
                  return Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.inbox_outlined, size: 64, color: AppTheme.textMuted),
                    const SizedBox(height: 16),
                    Text('No orders found', style: Theme.of(context).textTheme.titleMedium),
                    Text('Try selecting a different tab.', style: Theme.of(context).textTheme.bodyMedium),
                  ]));
                }
                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: actionable.length,
                  itemBuilder: (_, i) => _OrderCard(order: actionable[i]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusFilterTabs extends ConsumerWidget {
  const _StatusFilterTabs();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedFilter = ref.watch(orderQueueFilterProvider);
    final filters = ['All', 'New', 'Chit Sent', 'Ready to Invoice', 'Complete'];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: filters.map((f) => _FilterChip(
          label: f, 
          selected: f == selectedFilter, 
          onTap: () => ref.read(orderQueueFilterProvider.notifier).state = f,
        )).toList(),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppTheme.accentPrimary.withOpacity(0.15) : AppTheme.surfacePrimary,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? AppTheme.accentPrimary.withOpacity(0.5) : AppTheme.divider),
        ),
        child: Text(label, style: TextStyle(
          color: selected ? AppTheme.accentPrimary : AppTheme.textSecondary,
          fontSize: 13,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        )),
      ),
    );
  }
}

class _OrderCard extends ConsumerWidget {
  final Order order;
  const _OrderCard({required this.order});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customerNameAsync = ref.watch(customerNameProvider(order.customerId));
    final repNameAsync = ref.watch(repNameProvider(order.employeeId));
    final dateFmt = DateFormat('dd MMM, hh:mm a');

    // Determine the single action for this card
    final (actionLabel, actionIcon, actionRoute) = _nextAction(order);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: () => context.push(AppRoutes.accountantOrderDetail.replaceFirst(':orderId', order.id)),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  customerNameAsync.when(
                    loading: () => const Text('Loading...', style: TextStyle(color: AppTheme.textMuted)),
                    error: (_, __) => Text(order.customerId.substring(0, 8), style: Theme.of(context).textTheme.titleMedium),
                    data: (name) => Text(name, style: Theme.of(context).textTheme.titleMedium),
                  ),
                  const SizedBox(height: 2),
                  repNameAsync.when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                    data: (name) => Text('Placed by: $name', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.accentPrimary)),
                  ),
                  const SizedBox(height: 2),
                  Text(dateFmt.format(order.createdAt.toLocal()), style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              StatusBadge(status: order.status),
            ]),

            if (order.invoiceNumber != null) ...[
              const SizedBox(height: 6),
              Text('Invoice: ${order.invoiceNumber}', style: Theme.of(context).textTheme.bodySmall),
            ],

            const SizedBox(height: 14),

            if (actionLabel != null)
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => context.push(actionRoute!.replaceFirst(':orderId', order.id)),
                  icon: Icon(actionIcon, size: 18),
                  label: Text(actionLabel),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                ),
              )
            else
              Center(
                child: Text('✓ Complete', style: const TextStyle(color: AppTheme.successGreen, fontWeight: FontWeight.w600)),
              ),
          ]),
        ),
      ),
    );
  }

  /// Returns (label, icon, route) for the single next action
  (String?, IconData?, String?) _nextAction(Order order) {
    switch (order.status) {
      case 'SUBMITTED':
        return ('Generate Chit', Icons.print_outlined, AppRoutes.accountantOrderDetail);
      case 'CHIT_GENERATED':
        return ('Apply Discount', Icons.discount_outlined, AppRoutes.accountantDiscount);
      case 'DISCOUNTED':
        return ('Generate Invoice', Icons.receipt_long_outlined, AppRoutes.accountantInvoice);
      case 'INVOICED':
        return ('View Invoice', Icons.picture_as_pdf_outlined, AppRoutes.accountantOrderDetail);
      default:
        return (null, null, null);
    }
  }
}
