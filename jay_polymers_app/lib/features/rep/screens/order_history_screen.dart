// ─────────────────────────────────────────────────────────────
// order_history_screen.dart — Rep: past orders with status
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/status_badge.dart';
import '../../customer/providers/customer_provider.dart';
import '../../../core/router/app_router.dart';
import 'package:go_router/go_router.dart';

final myOrdersProvider = FutureProvider.autoDispose<List<Order>>((ref) async {
  final userId = supabase.auth.currentUser?.id;
  if (userId == null) return [];
  
  final role = ref.read(roleProvider);
  final isCustomer = role == AppRole.customer;
  
  String? customerId;
  if (isCustomer) {
    final customer = await ref.read(currentCustomerProvider.future);
    customerId = customer?.id;
    if (customerId == null) return []; // Unlinked customer
  }

  var query = supabase
      .from('orders')
      .select('*, customers(name)')
      .neq('status', 'DRAFT');
      
  if (isCustomer) {
    query = query.eq('customer_id', customerId!);
  } else {
    query = query.eq('employee_id', userId);
  }
      
  final data = await query.order('created_at', ascending: false);
  return (data as List).map((j) => Order.fromJson(j)).toList();
});

class OrderHistoryScreen extends ConsumerWidget {
  const OrderHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ordersAsync = ref.watch(myOrdersProvider);
    final dateFmt = DateFormat('dd MMM yyyy');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('My Orders', style: Theme.of(context).textTheme.displayMedium),
              Text('Your order history', style: Theme.of(context).textTheme.bodyMedium),
            ]),
          ),
          Expanded(
            child: ordersAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (orders) => orders.isEmpty
                  ? Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.receipt_long_outlined, size: 64, color: AppTheme.textMuted),
                      const SizedBox(height: 16),
                      Text('No orders yet.', style: Theme.of(context).textTheme.titleMedium),
                    ]))
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: orders.length,
                      itemBuilder: (_, i) {
                        final o = orders[i];
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          margin: const EdgeInsets.only(bottom: 10),
                          child: InkWell(
                            onTap: () {
                              final role = ref.read(authProvider).role;
                              if (role == AppRole.customer) {
                                context.push(AppRoutes.customerOrderDetail.replaceFirst(':orderId', o.id));
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(children: [
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(o.customerName ?? 'Customer', style: Theme.of(context).textTheme.titleMedium),
                                    const SizedBox(height: 4),
                                    Text(dateFmt.format(o.createdAt.toLocal()), style: Theme.of(context).textTheme.bodySmall),
                                    if (o.invoiceNumber != null)
                                      Text('Invoice: ${o.invoiceNumber}', style: Theme.of(context).textTheme.bodySmall),
                                  ]),
                                ),
                                StatusBadge(status: o.status),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
