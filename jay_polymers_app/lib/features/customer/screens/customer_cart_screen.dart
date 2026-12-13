// ─────────────────────────────────────────────────────────────
// customer_cart_screen.dart — Customer: review order and submit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart';

import '../../../core/config/app_settings_provider.dart';
import '../../../core/config/credit_limit_helper.dart';
import '../../../core/db/offline_repository.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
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

    final settings = ref.read(appSettingsProvider).valueOrNull;
    if (!(settings?.customerSelfOrderEnabled ?? true)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Self-service ordering is currently disabled by administrator.'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
      return;
    }

    setState(() => _submitting = true);

    try {
      final isOnline = ref.read(isOnlineProvider);
      final localDraftId = _uuid.v4();

      if (isOnline) {
        final cartTotal = ref.read(cartProvider.notifier).totalAfterDiscount;
        final creditError = await CreditLimitHelper.checkLimit(
          customer: customer,
          cartTotal: cartTotal,
          enforceCreditLimit: settings?.enforceCreditLimit ?? false,
        );
        if (creditError != null) {
          throw Exception(creditError);
        }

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
        await OfflineRepository.saveOfflineOrder(
          localId: localDraftId,
          customerId: customer.id,
          customerName: customer.name,
          items: cart,
        );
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
                icon: const Icon(Icons.arrow_back, color: AppTheme.textPrimary), 
                onPressed: () {
                  if (context.canPop()) {
                    context.pop();
                  } else {
                    context.go(AppRoutes.customerCatalog);
                  }
                }
              ),
              const SizedBox(width: 8),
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
                const SizedBox(height: 16),
                AppPrimaryButton(
                  label: 'Browse Catalog',
                  icon: Icons.storefront_outlined,
                  onPressed: () => context.go(AppRoutes.customerCatalog),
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
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppCard(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final details = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.variant.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 4),
                              RichText(
                                text: TextSpan(
                                  style: Theme.of(context).textTheme.bodySmall,
                                  children: [
                                    const TextSpan(text: 'MRP: '),
                                    TextSpan(
                                      text: _currencyFmt.format(item.variant.mrp),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    TextSpan(text: ' × ${item.qty}'),
                                  ],
                                ),
                              ),
                              if (item.variant.currentDiscountRate > 0)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2.0),
                                  child: Text(
                                    'After ${item.variant.currentDiscountRate.toStringAsFixed(0)}% std discount: ${_currencyFmt.format(item.variant.discountedMrp * item.qty)}',
                                    style: const TextStyle(
                                      color: AppTheme.accentPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          );
                          final controls = Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AppQtyStepper(
                                value: item.qty,
                                onChanged: (val) {
                                  if (val <= 0) {
                                    ref
                                        .read(cartProvider.notifier)
                                        .removeItem(item.variant.id);
                                  } else {
                                    ref
                                        .read(cartProvider.notifier)
                                        .setQty(item.variant.id, val);
                                  }
                                },
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                  color: AppTheme.errorRed,
                                ),
                                onPressed: () => ref
                                    .read(cartProvider.notifier)
                                    .removeItem(item.variant.id),
                              ),
                            ],
                          );
                          if (constraints.maxWidth < 440) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                details,
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: controls,
                                ),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: details),
                              const SizedBox(width: 8),
                              controls,
                            ],
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),

            // Order summary card
            Padding(
              padding: const EdgeInsets.all(16),
              child: AppCard(
                child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Total MRP', style: Theme.of(context).textTheme.bodyMedium),
                    Text(_currencyFmt.format(totalMrp), style: Theme.of(context).textTheme.bodyMedium),
                  ]),
                  if (totalDiscounted < totalMrp) ...[
                    const SizedBox(height: 6),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text('After Std Discount', style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600)),
                      Text(_currencyFmt.format(totalDiscounted), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 18)),
                    ]),
                  ],
                  const Divider(height: 24),
                  const Text('* Final price will be reviewed and finalized by the accountant', style: TextStyle(color: AppTheme.textMuted, fontSize: 11)),
                  const SizedBox(height: 14),
                  AppPrimaryButton(
                    label: 'Submit Order',
                    icon: Icons.send_outlined,
                    isLoading: _submitting,
                    onPressed: _submitting ? null : _submitOrder,
                  ),
                ]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
