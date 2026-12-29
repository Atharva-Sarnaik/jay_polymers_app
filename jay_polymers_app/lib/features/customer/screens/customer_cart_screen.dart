import '../../../core/db/checkout_review.dart';
// ─────────────────────────────────────────────────────────────
// customer_cart_screen.dart — Customer: review order and submit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/config/credit_limit_helper.dart';
import '../../../core/config/gst_states.dart';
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
import '../../rep/providers/cart_provider.dart';
import '../providers/customer_provider.dart';

/// Injectable online order submission function (typed receipt, enables controlled Completer tests).
final customerOnlineSubmitProvider = Provider<TypedOnlineSubmitFn>((ref) {
  return ({required customerId, required localDraftId, required items}) =>
      OrderSubmissionService.submitAtomic(
        customerId: customerId,
        localDraftId: localDraftId,
        items: items,
      );
});

/// Injectable receipt-lookup function for uncertain customer foreground retries (`R03`, `R04`).
final customerLookupReceiptProvider = Provider<TypedLookupReceiptFn>((ref) {
  return ({required customerId, required localDraftId}) =>
      OrderSubmissionService.lookupReceipt(
        customerId: customerId,
        localDraftId: localDraftId,
      );
});

/// Injectable offline order save function (allows controlled Completer tests).
final customerOfflineSaveProvider = Provider<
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

class CustomerCartScreen extends ConsumerStatefulWidget {
  const CustomerCartScreen({super.key});

  @override
  ConsumerState<CustomerCartScreen> createState() => _CustomerCartScreenState();
}

class _CustomerCartScreenState extends ConsumerState<CustomerCartScreen> {
  bool _submitting = false;
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _submitOrder() async {
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;

    final customer = ref.read(currentCustomerProvider).value;
    if (customer == null) return;

    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return;

    final settingsState = ref.read(appSettingsProvider);
    final settings = settingsState.valueOrNull;
    if (settings == null || settings.id.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Business settings are still loading or unavailable. Please retry.'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
      return;
    }
    if (!settings.customerSelfOrderEnabled) {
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
    final submittedDealerId = customer.id;
    if (_submitting) return;
    // Capture ONE immutable CheckoutOperation synchronously BEFORE the first async boundary
    // so edits, replacements, disposals, or scope switches during persistence never alter
    // submitted items or corrupt cleanup.
    final cartNotifier = ref.read(cartProvider.notifier);
    final checkoutOp = cartNotifier.beginCheckoutOperation();
    final cartTotal = cartNotifier.totalAfterDiscount;
    final onlineSubmit = ref.read(customerOnlineSubmitProvider);
    final lookupReceipt = ref.read(customerLookupReceiptProvider);
    final offlineSave = ref.read(customerOfflineSaveProvider);
    final isOnline = ref.read(isOnlineProvider);
    final container = ProviderScope.containerOf(context, listen: false);

    setState(() => _submitting = true);

    try {
      final review = ref.read(checkoutReviewProvider);
      bool valid() => mounted && container.read(authProvider).user?.id == submittedUserId &&
            container.read(currentCustomerProvider).valueOrNull?.id == submittedDealerId;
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
            container.read(authProvider).user?.id == submittedUserId &&
            container.read(currentCustomerProvider).valueOrNull?.id == submittedDealerId,
      );

      if (mounted) {
        final stillSameScope = ref.read(authProvider).user?.id == submittedUserId &&
            ref.read(currentCustomerProvider).valueOrNull?.id == submittedDealerId;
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
          context.go(AppRoutes.customerOrders);
        }
      }
    } catch (e) {
      if (mounted) {
        final info = describeCheckoutError(e);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(info.message),
            backgroundColor: AppTheme.errorRed,
            action: info.openBusinessDetails
                ? SnackBarAction(
                    label: 'Business Details',
                    textColor: Colors.white,
                    onPressed: () {
                      if (mounted) context.push(AppRoutes.customerBusinessDetails);
                    },
                  )
                : null,
          ),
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
    final recoveryError = ref.watch(lastCartRecoveryErrorProvider);
    final settingsAsync = ref.watch(appSettingsProvider);
    final currentCustomer = ref.watch(currentCustomerProvider).valueOrNull;
    final needsTaxDetails =
        currentCustomer != null && GstStates.needsDealerTaxDetails(currentCustomer);
    final settingsReady = settingsAsync is AsyncData<AppSettings> && settingsAsync.value.id.isNotEmpty;
    final totalMrp = cartNotifier.totalMrp;
    final showDiscounts = settingsReady && settingsAsync.value.customerShowDiscounts;
    final totalDiscounted = showDiscounts ? cartNotifier.totalAfterDiscount : totalMrp;

    final totalQty = cart.fold<int>(0, (s, i) => s + i.qty);

    final summaryCard = AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Order Statement (${cart.length} SKUs · $totalQty pcs)',
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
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
          const Divider(height: 22),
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
                ? '* Final price & taxes will be confirmed by the server on submit.'
                : '* Offline provisional estimate. Final price, tax & credit are verified on sync.',
            style: const TextStyle(color: AppTheme.textMuted, fontSize: 11),
          ),
          const SizedBox(height: 14),
          if (recoveryError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                recoveryError,
                style: const TextStyle(color: AppTheme.warningOrange, fontSize: 12, fontWeight: FontWeight.w500),
              ),
            ),
          if (needsTaxDetails)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.statusPendingBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppTheme.warningOrange.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Add your GSTIN (or select Unregistered + state) in Business Details before submitting orders.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () =>
                          context.push(AppRoutes.customerBusinessDetails),
                      icon: const Icon(Icons.business_outlined, size: 16),
                      label: const Text('Open Business Details'),
                    ),
                  ),
                ],
              ),
            ),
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
            icon: Icons.send_outlined,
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
                  icon: const Icon(Icons.arrow_back_rounded, size: 20, color: AppTheme.textPrimary),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(AppRoutes.customerCatalog);
                    }
                  },
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Cart',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                      letterSpacing: -0.3,
                    ),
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
                    const Icon(Icons.shopping_cart_outlined, size: 64, color: AppTheme.textMuted),
                    const SizedBox(height: 16),
                    Text('Your cart is empty', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 16),
                    AppPrimaryButton(
                      label: 'Browse Catalog',
                      icon: Icons.storefront_outlined,
                      onPressed: () => context.go(AppRoutes.customerCatalog),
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
                          showDiscounts: showDiscounts,
                          item: item,
                          currencyFmt: _currencyFmt,
                          useStdStep: false,
                          onQtyChanged: (val) {
                            if (val <= 0) {
                              ref.read(cartProvider.notifier).removeItem(item.variant.id);
                            } else {
                              ref.read(cartProvider.notifier).setQty(item.variant.id, val);
                            }
                          },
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
