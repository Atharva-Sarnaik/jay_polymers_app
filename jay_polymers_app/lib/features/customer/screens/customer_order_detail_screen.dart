import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/status_badge.dart';

final customerOrderDetailProvider = FutureProvider.autoDispose.family<Order?, String>((ref, orderId) async {
  final data = await supabase
      .from('orders')
      .select('*, order_line_items(*, variants(*))')
      .eq('id', orderId)
      .maybeSingle();
      
  if (data == null) return null;
  return Order.fromJson(data);
});

class CustomerOrderDetailScreen extends ConsumerWidget {
  final String orderId;
  const CustomerOrderDetailScreen({super.key, required this.orderId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orderAsync = ref.watch(customerOrderDetailProvider(orderId));
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
    final dateFmt = DateFormat('dd MMM yyyy, hh:mm a');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () {
                    if (context.canPop()) context.pop();
                  },
                ),
                Expanded(
                  child: Text('Order Details', style: Theme.of(context).textTheme.displayMedium),
                ),
              ],
            ),
          ),
          Expanded(
            child: orderAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (order) {
                if (order == null) return const Center(child: Text('Order not found'));

                return ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('Order Info', style: Theme.of(context).textTheme.titleMedium),
                                StatusBadge(status: order.status),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text('Date: ${dateFmt.format(order.createdAt.toLocal())}', style: Theme.of(context).textTheme.bodyMedium),
                            if (order.invoiceNumber != null) ...[
                              const SizedBox(height: 4),
                              Text('Invoice: ${order.invoiceNumber}', style: Theme.of(context).textTheme.bodyMedium),
                            ]
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text('Items Ordered', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 12),
                    ...order.lineItems.map((item) {
                      final variantName = item.variantName ?? 'Unknown Item';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(variantName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 4),
                                    Text('Qty: ${item.qty}', style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                              ),
                              Text(currencyFmt.format(item.mrpSnapshot * item.qty), style: const TextStyle(fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
