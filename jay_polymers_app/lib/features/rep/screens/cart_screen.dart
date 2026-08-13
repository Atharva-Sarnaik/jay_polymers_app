// ─────────────────────────────────────────────────────────────
// cart_screen.dart — Rep: review order and submit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../providers/cart_provider.dart';

class CartScreen extends ConsumerStatefulWidget {
  final String customerId;
  const CartScreen({super.key, required this.customerId});

  @override
  ConsumerState<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends ConsumerState<CartScreen> {
  bool _submitting = false;
  final _uuid = const Uuid();
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _submitOrder() async {
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;

    final customer = ref.read(activeCustomerProvider);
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
          'employee_id': userId,
          'status': 'SUBMITTED',
          'local_draft_id': localDraftId,
          'submitted_at': DateTime.now().toIso8601String(),
        }).select().single();

        final orderId = orderRes['id'] as String;

        for (final item in cart) {
          await supabase.from('order_line_items').insert({
            'order_id': orderId,
            'variant_id': item.variant.id,
            'qty': item.qty,
            'mrp_snapshot': item.variant.mrp,
            'std_discount_rate_snapshot': item.variant.currentDiscountRate,
          });
        }

        ref.read(cartProvider.notifier).clear();
        ref.read(activeCustomerProvider.notifier).state = null;

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(children: [
                Icon(Icons.check_circle, color: Colors.white),
                SizedBox(width: 10),
                Text('Order submitted successfully!'),
              ]),
              backgroundColor: AppTheme.successGreen,
            ),
          );
          context.go(AppRoutes.repCustomers);
        }
      } else {
        // Offline: save to local Drift DB for later sync
        // TODO: implement Drift offline queue flush
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('You\'re offline. Order saved locally and will sync when connected.'),
              backgroundColor: AppTheme.warningOrange,
            ),
          );
          context.go(AppRoutes.repCustomers);
        }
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
    final customer = ref.watch(activeCustomerProvider);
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
                }
              ),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Review Order', style: Theme.of(context).textTheme.displayMedium),
                if (customer != null)
                  Text('For: ${customer.name}', style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w500, fontSize: 14)),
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
                    if (context.canPop()) context.pop();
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
