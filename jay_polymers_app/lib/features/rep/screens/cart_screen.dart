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
import '../../../core/supabase/order_submission_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/cart_item_card.dart';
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

    final settings = ref.read(appSettingsProvider).valueOrNull;
    if (settings == null || settings.id.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Business settings are not loaded yet. Please retry.'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
      return;
    }

    final localDraftId = _uuid.v4();
    final cartNotifier = ref.read(cartProvider.notifier);
    final checkoutSnapshot = cartNotifier.captureCheckoutSnapshot(operationId: localDraftId);
    final submittedItems = List<CartItem>.from(cart);

    setState(() => _submitting = true);

    try {
      final isOnline = ref.read(isOnlineProvider);

      if (isOnline) {
        final cartTotal = cartNotifier.totalAfterDiscount;
        final creditError = await CreditLimitHelper.checkLimit(
          customer: customer,
          cartTotal: cartTotal,
          enforceCreditLimit: settings.enforceCreditLimit,
        );
        if (creditError != null) {
          throw Exception(creditError);
        }

        await OrderSubmissionService.submitAtomic(
          customerId: customer.id,
          localDraftId: localDraftId,
          items: submittedItems
              .map((item) => OrderLinePayload(variantId: item.variant.id, qty: item.qty))
              .toList(),
        );

        await cartNotifier.clearSubmittedBasketFromSnapshot(checkoutSnapshot);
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
          items: submittedItems,
          ownerUserId: userId,
        );
        await cartNotifier.clearSubmittedBasketFromSnapshot(checkoutSnapshot);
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
    final settingsAsync = ref.watch(appSettingsProvider);
    final settingsReady = settingsAsync is AsyncData<AppSettings> && settingsAsync.value.id.isNotEmpty;
    final totalMrp = cartNotifier.totalMrp;
    final totalDiscounted = cartNotifier.totalAfterDiscount;

    final totalQty = cart.fold<int>(0, (s, i) => s + i.qty);

    final summaryCard = AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Order Statement (${cart.length} SKUs · $totalQty pcs)',
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 12),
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
                const Text('Std Discount', style: TextStyle(fontSize: 13, color: AppTheme.statusSuccess)),
                Text(
                  '- ${_currencyFmt.format(totalMrp - totalDiscounted)}',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.statusSuccess),
                ),
              ],
            ),
          ],
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: AppTheme.cardBorder),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Estimated Total', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppTheme.textPrimary)),
              Text(_currencyFmt.format(totalDiscounted), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 18)),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            '* Final pricing & taxes will be confirmed by Accounts.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
          ),
          const SizedBox(height: 14),
          if (settingsAsync.hasError)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Could not load business rules.',
                      style: TextStyle(color: AppTheme.errorRed, fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(appSettingsProvider),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          AppPrimaryButton(
            label: settingsAsync.isLoading ? 'Loading Settings...' : 'Submit Order',
            icon: Icons.send_rounded,
            width: double.infinity,
            height: 46,
            isLoading: _submitting,
            onPressed: (_submitting || !settingsReady) ? null : _submitOrder,
          ),
        ],
      ),
    );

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
                        'Cart',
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
          else
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 880;
                  final pad = Responsive.pagePadding(context);
                  final listColumn = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          'Product list (${cart.length})',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
                        ),
                      ),
                      ...cart.map(
                        (item) => CartItemCard(
                          item: item,
                          currencyFmt: _currencyFmt,
                          onQtyChanged: (q) => ref.read(cartProvider.notifier).setQty(item.variant.id, q),
                          onRemove: () => ref.read(cartProvider.notifier).removeItem(item.variant.id),
                        ),
                      ),
                    ],
                  );
                  if (wide) {
                    return SingleChildScrollView(
                      padding: pad,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 7, child: listColumn),
                          const SizedBox(width: 20),
                          SizedBox(width: 360, child: summaryCard),
                        ],
                      ),
                    );
                  }
                  return Column(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: pad,
                          child: listColumn,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                        decoration: const BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
                        ),
                        child: SafeArea(top: false, child: summaryCard),
                      ),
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
