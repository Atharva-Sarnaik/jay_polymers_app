import '../../../core/db/checkout_review.dart';
// ─────────────────────────────────────────────────────────────
// cart_screen.dart — Rep: review order and submit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/config/credit_limit_helper.dart';
import '../../../core/db/checkout_coordinator.dart';
import '../../../core/db/offline_repository.dart';
import '../../../core/pricing/money_engine.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/order_submission_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/cart_item_card.dart';
import '../providers/cart_provider.dart';

/// Injectable online order submission function for Rep Cart (typed receipt).
final repOnlineSubmitProvider = Provider<TypedOnlineSubmitFn>((ref) {
  return ({required customerId, required localDraftId, required items}) =>
      OrderSubmissionService.submitAtomic(
        customerId: customerId,
        localDraftId: localDraftId,
        items: items,
      );
});

/// Injectable receipt-lookup function for uncertain rep foreground retries (`R03`, `R04`).
final repLookupReceiptProvider = Provider<TypedLookupReceiptFn>((ref) {
  return ({required customerId, required localDraftId}) =>
      OrderSubmissionService.lookupReceipt(
        customerId: customerId,
        localDraftId: localDraftId,
      );
});

/// Injectable offline order save function for Rep Cart (enables controlled Completer tests).
final repOfflineSaveProvider = Provider<
    Future<void> Function({
      required String localId,
      required String customerId,
      required String customerName,
      required List<CartItem> items,
      required String ownerUserId,
    })>((ref) {
  return ({required localId, required customerId, required customerName, required items, required ownerUserId}) =>
      OfflineRepository.saveOfflineOrder(
        localId: localId,
        customerId: customerId,
        customerName: customerName,
        items: items,
        ownerUserId: ownerUserId,
      );
});

class CartScreen extends ConsumerStatefulWidget {
  final String customerId;
  const CartScreen({super.key, required this.customerId});

  @override
  ConsumerState<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends ConsumerState<CartScreen> {
  bool _submitting = false;
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _submitOrder() async {
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;

    final customer = ref.read(activeCustomerProvider);
    if (customer == null) return;

    final userId = ref.read(authProvider).user?.id;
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

    for (final ci in cart) {
      final pkgErr = MoneyEngine.validatePackageQty(
        variant: ci.variant,
        qty: ci.qty,
        enforcePkgMultiples: settings.enforcePkgMultiples,
      );
      if (pkgErr != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(pkgErr), backgroundColor: AppTheme.errorRed),
          );
        }
        return;
      }
    }

    final submittedUserId = userId;
    final submittedCustomerId = customer.id;
    if (_submitting) return;
    final cartNotifier = ref.read(cartProvider.notifier);
    // Capture ONE immutable CheckoutOperation synchronously BEFORE the first async boundary
    final checkoutOp = cartNotifier.beginCheckoutOperation();
    final cartTotal = cartNotifier.totalAfterDiscount;
    final activeCustomerNotifier = ref.read(activeCustomerProvider.notifier);
    final onlineSubmit = ref.read(repOnlineSubmitProvider);
    final lookupReceipt = ref.read(repLookupReceiptProvider);
    final offlineSave = ref.read(repOfflineSaveProvider);
    final isOnline = ref.read(isOnlineProvider);
    final container = ProviderScope.containerOf(context, listen: false);

    setState(() => _submitting = true);

    try {
      final review = ref.read(checkoutReviewProvider);
      bool valid() => mounted && container.read(authProvider).user?.id == submittedUserId && activeCustomerNotifier.state?.id == submittedCustomerId;
      final outcome = await CheckoutCoordinator.execute(
        operation: checkoutOp,
        customer: customer,
        settings: settings,
        isOnline: isOnline,
        cartNotifier: cartNotifier,
        creditCheck: (quote) => CreditLimitHelper.checkLimit(
          customer: customer,
          cartTotal: cartTotal,
          enforceCreditLimit: settings.enforceCreditLimit,
          cartPayablePaise: quote.payablePaise,
        ),
        reviewQuote: review == null ? null : (draft,items) => review(context,customer.id,draft,items,valid),
        onlineSubmit: onlineSubmit,
        lookupReceipt: lookupReceipt,
        offlineSave: offlineSave,
        isSessionStillValid: () =>
            container.read(authProvider).user?.id == submittedUserId,
      );

      if (outcome.shouldClearCart && activeCustomerNotifier.state?.id == submittedCustomerId) {
        activeCustomerNotifier.state = null;
      }

      if (mounted) {
        final stillSameScope = ref.read(authProvider).user?.id == submittedUserId;
        final bgColor = switch (outcome.status) {
          CheckoutOutcomeStatus.confirmed => AppTheme.statusSuccess,
          CheckoutOutcomeStatus.queuedOffline ||
          CheckoutOutcomeStatus.retryable ||
          CheckoutOutcomeStatus.awaitingConfirmation =>
            AppTheme.statusPending,
          CheckoutOutcomeStatus.needsReview => AppTheme.warningOrange,
        };
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(outcome.message),
            backgroundColor: bgColor,
          ),
        );
        if (stillSameScope && outcome.shouldClearCart) {
          context.go(AppRoutes.repCustomers);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().toLowerCase().contains('quote_changed') ? 'Price changed. Submit again to review the new total.' : 'Check history and pending orders before retrying. [ORD-01]'), backgroundColor: AppTheme.errorRed),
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
          Text(
            ref.watch(isOnlineProvider)
                ? '* Final pricing & taxes will be confirmed by the server on submit.'
                : '* Offline provisional estimate. Final price, tax & credit are verified on sync.',
            style: const TextStyle(color: AppTheme.textMuted, fontSize: 11),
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
          const Text('Submitting an order does not guarantee stock. Availability will be checked before dispatch.'),
          const SizedBox(height: 8),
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
