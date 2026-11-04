// ─────────────────────────────────────────────────────────────
// order_history_screen.dart — Rep: past orders with status stripe cards
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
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

final myOrdersProvider = FutureProvider.autoDispose<List<Order>>((ref) async {
  final userId = supabase.auth.currentUser?.id;
  if (userId == null) return [];

  final role = ref.read(roleProvider);
  final isCustomer = role == AppRole.customer;

  String? customerId;
  if (isCustomer) {
    final customer = await ref.read(currentCustomerProvider.future);
    customerId = customer?.id;
    if (customerId == null) return [];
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
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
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
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            child: ordersAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (orders) => orders.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.receipt_long_outlined, size: 56, color: AppTheme.textMuted),
                          SizedBox(height: 14),
                          Text('No orders yet', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: orders.length,
                      itemBuilder: (_, i) {
                        final o = orders[i];
                        return AppCard(
                          margin: const EdgeInsets.only(bottom: 8),
                          statusColor: AppTheme.statusColor(o.status),
                          padding: const EdgeInsets.all(14),
                          onTap: () {
                            final role = ref.read(authProvider).role;
                            if (role == AppRole.customer) {
                              context.push(AppRoutes.customerOrderDetail.replaceFirst(':orderId', o.id));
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
                                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Order #${o.id.substring(0, 8)}',
                                      style: AppTheme.monoCodeSmall,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      dateFmt.format(o.createdAt.toLocal()),
                                      style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                    ),
                                    if (o.invoiceNumber != null) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Invoice: ${o.invoiceNumber}',
                                        style: AppTheme.monoCodeSmall.copyWith(color: AppTheme.statusSuccess),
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
        ],
      ),
    );
  }
}
