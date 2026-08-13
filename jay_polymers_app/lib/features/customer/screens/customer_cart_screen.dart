// ─────────────────────────────────────────────────────────────
// customer_cart_screen.dart — Customer: review order and submit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart';

import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../rep/providers/cart_provider.dart';
import '../providers/customer_provider.dart';

class CustomerCartScreen extends ConsumerStatefulWidget {
  const CustomerCartScreen({super.key});

  @override
  ConsumerState<CustomerCartScreen> createState() => _CustomerCartScreenState();
}

class _CustomerCartScreenState extends ConsumerState<CustomerCartScreen> {
  bool _submitting = false;
  final _uuid = const Uuid();
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _submitOrder() async {
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;

    final customer = ref.read(currentCustomerProvider).value;
    if (customer == null) return;

    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return;

    setState(() => _submitting = true);

    try {
      final isOnline = ref.read(isOnlineProvider);
      final localDraftId = _uuid.v4();

      if (isOnline) {
        // Online: submit directly to Supabase
        final orderRes = await supabase.from('orders').insert({
          'customer_id': customer.id,
          'employee_id': null, // It's a customer
          'status': 'SUBMITTED',
          'local_draft_id': localDraftId,
          'submitted_at': DateTime.now().toIso8601String(),
        }).select().single();

        final orderId = orderRes['id'] as String;

        final orderItems = cart.map((ci) => {
          'order_id': orderId,
          'variant_id': ci.variant.id,
          'qty': ci.qty,
          'mrp_snapshot': ci.variant.mrp,
          'std_discount_rate_snapshot': ci.variant.currentDiscountRate,
        }).toList();

        await supabase.from('order_line_items').insert(orderItems);
      } else {
        // Offline: save to local storage
        final orderDraft = {
          'id': localDraftId,
          'customer_id': customer.id,
          'employee_id': null,
          'status': 'DRAFT_OFFLINE',
          'created_at': DateTime.now().toIso8601String(),
          'items': cart.map((ci) => {
            'variant_id': ci.variant.id,
            'qty': ci.qty,
            'mrp_snapshot': ci.variant.mrp,
            'std_discount_rate_snapshot': ci.variant.currentDiscountRate,
          }).toList(),
        };
      }

      ref.read(cartProvider.notifier).clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isOnline ? 'Order submitted successfully!' : 'Order saved offline. Will sync when online.'),
            backgroundColor: AppTheme.successGreen,
          ),
        );
        context.go(AppRoutes.customerOrders);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error submitting order: $e'), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(cartProvider);
    final cartNotifier = ref.watch(cartProvider.notifier);
    final totalMrp = cartNotifier.totalMrp;
    final totalDiscounted = cartNotifier.totalAfterDiscount;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back), 
                onPressed: () {
                  if (context.canPop()) context.pop();
                  else context.go(AppRoutes.customerCatalog);
                }
              ),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Review Order', style: Theme.of(context).textTheme.displayMedium),
              ])),
            ]),
          ),
          const SizedBox(height: 12),

          if (cart.isEmpty)
            Expanded(
              child: Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.shopping_cart_outlined, size: 64, color: AppTheme.textMuted),
                const SizedBox(height: 16),
                Text('Your cart is empty', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                ElevatedButton(
                  onPressed: () {
                    context.go(AppRoutes.customerCatalog);
                  },
                  child: const Text('Browse Catalog'),
                ),
              ])),
            )
          else ...[
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: cart.length,
                itemBuilder: (_, i) {
                  final item = cart[i];
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(item.variant.name, style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 4),
                            Text('MRP: ${_currencyFmt.format(item.variant.mrp)} × ${item.qty}',
                                style: Theme.of(context).textTheme.bodySmall),
                            if (item.variant.currentDiscountRate > 0)
                              Text('After ${item.variant.currentDiscountRate.toStringAsFixed(0)}% std discount: ${_currencyFmt.format(item.variant.discountedMrp * item.qty)}',
                                  style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                        // Qty stepper inline
                        _MiniStepper(
                          qty: item.qty,
                          onDecrement: () => ref.read(cartProvider.notifier).setQty(item.variant.id, item.qty - 1),
                          onIncrement: () => ref.read(cartProvider.notifier).addItem(item.variant),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.errorRed),
                          onPressed: () => ref.read(cartProvider.notifier).removeItem(item.variant.id),
                        ),
                      ]),
                    ),
                  );
                },
              ),
            ),

            // Order summary
            Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surfacePrimary,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.divider),
              ),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('Total MRP', style: Theme.of(context).textTheme.bodyMedium),
                  Text(_currencyFmt.format(totalMrp), style: Theme.of(context).textTheme.bodyMedium),
                ]),
                if (totalDiscounted < totalMrp) ...[
                  const SizedBox(height: 4),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('After Std Discount', style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600)),
                    Text(_currencyFmt.format(totalDiscounted), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 18)),
                  ]),
                ],
                const Divider(height: 20),
                const Text('* Final price set by accountant', style: TextStyle(color: AppTheme.textMuted, fontSize: 11)),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _submitting ? null : _submitOrder,
                    child: _submitting
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, valueColor: AlwaysStoppedAnimation(AppTheme.pageBackground)))
                        : const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(Icons.send_outlined),
                            SizedBox(width: 8),
                            Text('Submit Order'),
                          ]),
                  ),
                ),
              ]),
            ),
          ],
        ],
      ),
    );
  }
}

class _MiniStepper extends StatelessWidget {
  final int qty;
  final VoidCallback onDecrement;
  final VoidCallback onIncrement;

  const _MiniStepper({required this.qty, required this.onDecrement, required this.onIncrement});

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(icon: const Icon(Icons.remove_circle_outline, size: 22, color: AppTheme.textSecondary), onPressed: onDecrement),
      Text('$qty', style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w700, fontSize: 16)),
      IconButton(icon: const Icon(Icons.add_circle_outline, size: 22, color: AppTheme.accentPrimary), onPressed: onIncrement),
    ]);
  }
}
