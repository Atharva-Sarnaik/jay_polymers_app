// ─────────────────────────────────────────────────────────────
// cart_screen.dart — Rep: review order and submit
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
        final settings = ref.read(appSettingsProvider).valueOrNull;
        final cartTotal = ref.read(cartProvider.notifier).totalAfterDiscount;
        final creditError = await CreditLimitHelper.checkLimit(
          customer: customer,
          cartTotal: cartTotal,
          enforceCreditLimit: settings?.enforceCreditLimit ?? false,
        );
        if (creditError != null) {
          throw Exception(creditError);
        }

        final orderRes = await supabase.from('orders').insert({
          'customer_id': customer.id,
          'employee_id': userId,
          'status': 'SUBMITTED',
          'local_draft_id': localDraftId,
          'submitted_at': DateTime.now().toIso8601String(),
        }).select().single();

        final orderId = orderRes['id'] as String;

        final orderItems = cart
            .map((item) => {
                  'order_id': orderId,
                  'variant_id': item.variant.id,
                  'qty': item.qty,
                  'mrp_snapshot': item.variant.mrp,
                  'std_discount_rate_snapshot': item.variant.currentDiscountRate,
                })
            .toList();

        await supabase.from('order_line_items').insert(orderItems);

        ref.read(cartProvider.notifier).clear();
        ref.read(activeCustomerProvider.notifier).state = null;

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(children: [
                Icon(Icons.check_circle_rounded, color: Colors.white, size: 18),
                SizedBox(width: 10),
                Text('Order submitted successfully!'),
              ]),
              backgroundColor: AppTheme.statusSuccess,
            ),
          );
          context.go(AppRoutes.repCustomers);
        }
      } else {
        await OfflineRepository.saveOfflineOrder(
          localId: localDraftId,
          customerId: customer.id,
          customerName: customer.name,
          items: cart,
        );
        ref.read(cartProvider.notifier).clear();
        ref.read(activeCustomerProvider.notifier).state = null;

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Offline: Order saved locally and will sync when connected.'),
              backgroundColor: AppTheme.statusPending,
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
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () {
                    if (context.canPop()) context.pop();
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Review Order',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      if (customer != null)
                        Text(
                          'For: ${customer.name}',
                          style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (cart.isEmpty)
            Expanded(
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.shopping_cart_outlined, size: 56, color: AppTheme.textMuted),
                    const SizedBox(height: 14),
                    const Text('Your cart is empty', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                    const SizedBox(height: 14),
                    AppSecondaryButton(
                      label: 'Browse Catalog',
                      onPressed: () {
                        if (context.canPop()) context.pop();
                      },
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                itemCount: cart.length,
                itemBuilder: (_, i) {
                  final item = cart[i];
                  return AppCard(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final details = Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.variant.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'MRP ${_currencyFmt.format(item.variant.mrp)} × ${item.qty} = ${_currencyFmt.format(item.variant.mrp * item.qty)}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                            if (item.variant.currentDiscountRate > 0)
                              Text(
                                'Est. ${_currencyFmt.format(item.variant.discountedMrp * item.qty)} (${item.variant.currentDiscountRate.toStringAsFixed(0)}% off)',
                                style: const TextStyle(
                                  color: AppTheme.accentPrimary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                          ],
                        );
                        final controls = Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AppQtyStepper(
                              value: item.qty,
                              step: item.variant.stdPkgQty > 0
                                  ? item.variant.stdPkgQty
                                  : 1,
                              onChanged: (q) => ref
                                  .read(cartProvider.notifier)
                                  .setQty(item.variant.id, q),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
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
                  );
                },
              ),
            ),
            Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surfacePrimary,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.cardBorder, width: 0.5),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Total MRP', style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
                      Text(_currencyFmt.format(totalMrp), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
                    ],
                  ),
                  if (totalDiscounted < totalMrp) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Est. Total (after std discount)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.accentPrimary)),
                        Text(_currencyFmt.format(totalDiscounted), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 16)),
                      ],
                    ),
                  ],
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Divider(height: 1, color: AppTheme.cardBorder),
                  ),
                  const Text(
                    '* Final pricing and invoice will be approved by Accounts department',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
                  ),
                  const SizedBox(height: 12),
                  AppPrimaryButton(
                    label: 'Submit Order',
                    icon: Icons.send_rounded,
                    width: double.infinity,
                    isLoading: _submitting,
                    onPressed: _submitOrder,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
