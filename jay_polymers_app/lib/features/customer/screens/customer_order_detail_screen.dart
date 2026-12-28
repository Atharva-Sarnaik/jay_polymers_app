// ─────────────────────────────────────────────────────────────
// customer_order_detail_screen.dart — Customer: order detail view
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:printing/printing.dart';

import '../../../core/config/app_settings_provider.dart';
import '../../../core/pricing/reorder_helper.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/storage_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/status_badge.dart';
import '../../rep/providers/cart_provider.dart';
import '../providers/customer_provider.dart';

final customerOrderDetailProvider = FutureProvider.autoDispose.family<Order?, String>((ref, orderId) async {
  final customer = await ref.watch(currentCustomerProvider.future);
  if (customer == null) return null;

  final data = await supabase
      .from('orders')
      .select('*, order_line_items(*, variants(*))')
      .eq('id', orderId)
      .eq('customer_id', customer.id)
      .maybeSingle();

  if (data == null) return null;
  return Order.fromJson(data);
});

class CustomerOrderDetailScreen extends ConsumerWidget {
  final String orderId;
  const CustomerOrderDetailScreen({super.key, required this.orderId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showDiscounts=ref.watch(appSettingsProvider).valueOrNull?.customerShowDiscounts ?? false;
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
                  icon: const Icon(Icons.arrow_back, color: AppTheme.textPrimary),
                  onPressed: () {
                    if (context.canPop()) context.pop();
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Order Details', style: Theme.of(context).textTheme.displayMedium),
                ),
              ],
            ),
          ),
          Expanded(
            child: orderAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Order unavailable. Refresh your order history.', style: const TextStyle(color: AppTheme.errorRed))),
              data: (order) {
                if (order == null) return const Center(child: Text('Order not found'));

                return ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    AppCard(
                      statusColor: AppTheme.statusColor(order.status),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Order Info', style: Theme.of(context).textTheme.titleMedium),
                                  const SizedBox(height: 2),
                                  Text(
                                    '#${order.id.substring(0, 8).toUpperCase()}',
                                    style: AppTheme.monoCodeSmall,
                                  ),
                                ],
                              ),
                              StatusBadge(status: order.status),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text('Placed on: ${dateFmt.format(order.createdAt.toLocal())}', style: Theme.of(context).textTheme.bodyMedium),
                          if(order.dispatchedAt!=null) const Text('Dispatched'),
                          if(order.lineItems.any((l)=>l.stockNotice!=null) && order.dispatchedAt==null &&
                             !const ['CANCELLED','REJECTED'].contains(order.status))
                            const Text('Stock was short or unverified at acceptance. Availability is not guaranteed.'),
                          if(order.creditPaise>0) Text('Credit notes ${currencyFmt.format(order.creditPaise/100)}'),
                          if(order.invoiceStage=='READY' && order.outstandingPaise!=null)
                            Text('Outstanding ${currencyFmt.format(order.outstandingPaise!/100)}'),
                          if(order.invoiceStage!=null && order.invoiceStage!='READY')
                            const Text('Invoice in progress'),
                          if (order.invoiceNumber != null && (order.invoiceStage==null || order.invoiceStage=='READY')) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                const Text('Invoice No: ', style: TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
                                Text(order.invoiceNumber!, style: AppTheme.monoCodeSmall.copyWith(fontSize: 13, fontWeight: FontWeight.w700, color: AppTheme.textPrimary)),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text('Items Ordered', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 12),
                    ...order.lineItems.map((item) {
                      final variantName = item.variantName ?? 'Unknown Item';
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: AppCard(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(variantName, style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textPrimary, fontSize: 14)),
                                    const SizedBox(height: 4),
                                    Text('Qty: ${item.qty}', style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                              ),
                              Text(currencyFmt.format(item.computedLineTotal), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppTheme.textPrimary)),
                            ],
                          ),
                        ),
                      );
                    }),

                    const SizedBox(height: 16),
                    
                    // Totals (prefer authoritative stored paise values when available)
                    Builder(
                      builder: (context) {
                        final subtotal = order.lineItems.fold(0.0, (s, i) => s + i.computedLineTotal);
                        final orderDiscount = order.orderDiscountPct ?? 0;
                        final hasStored = order.taxablePaise != null && order.payablePaise != null;
                        final taxableValue = hasStored
                            ? order.taxablePaise! / 100.0
                            : subtotal * (1 - orderDiscount / 100);
                        final cgst = order.cgstPaise != null ? order.cgstPaise! / 100.0 : taxableValue * 0.09;
                        final sgst = order.sgstPaise != null ? order.sgstPaise! / 100.0 : taxableValue * 0.09;
                        final igst = order.igstPaise != null ? order.igstPaise! / 100.0 : 0.0;
                        final roundOff = (order.roundOffPaise ?? 0) / 100.0;
                        final grandTotal = hasStored ? order.payablePaise! / 100.0 : (taxableValue + cgst + sgst);

                        return AppCard(
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('Subtotal', style: Theme.of(context).textTheme.bodyMedium),
                                  Text(currencyFmt.format(subtotal), style: Theme.of(context).textTheme.titleMedium),
                                ],
                              ),
                              if (showDiscounts && orderDiscount > 0) ...[
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('Order Discount (${orderDiscount.toStringAsFixed(1)}%)', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppTheme.accentPrimary)),
                                    Text('- ${currencyFmt.format(subtotal * orderDiscount / 100)}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppTheme.accentPrimary)),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('Taxable Value', style: Theme.of(context).textTheme.bodyMedium),
                                  Text(currencyFmt.format(taxableValue), style: Theme.of(context).textTheme.bodyMedium),
                                ],
                              ),
                              if (igst > 0) ...[
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('IGST', style: Theme.of(context).textTheme.bodySmall),
                                    Text(currencyFmt.format(igst), style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                              ] else ...[
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('CGST', style: Theme.of(context).textTheme.bodySmall),
                                    Text(currencyFmt.format(cgst), style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('SGST', style: Theme.of(context).textTheme.bodySmall),
                                    Text(currencyFmt.format(sgst), style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                              ],
                              if (roundOff != 0) ...[
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('Round Off', style: Theme.of(context).textTheme.bodySmall),
                                    Text(currencyFmt.format(roundOff), style: Theme.of(context).textTheme.bodySmall),
                                  ],
                                ),
                              ],
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 10.0),
                                child: Divider(height: 1),
                              ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('Grand Total (Incl. GST)', style: Theme.of(context).textTheme.titleMedium),
                                  Text(currencyFmt.format(grandTotal), style: Theme.of(context).textTheme.displayMedium?.copyWith(color: AppTheme.accentPrimary)),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    if (order.invoicePdfUrl != null) ...[
                      AppSecondaryButton(
                        label: 'Download / Print Invoice PDF',
                        icon: Icons.picture_as_pdf_outlined,
                        width: double.infinity,
                        onPressed: () async {
                          try {
                            final pdfBytes = await StorageService.downloadOrderInvoiceBytes(
                              order.id,
                              fallbackPathOrUrl: order.invoicePdfUrl,
                            );
                            await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Reprint unavailable. Check the original document.'), backgroundColor: AppTheme.errorRed),
                              );
                            }
                          }
                        },
                      ),
                      const SizedBox(height: 10),
                    ],
                    AppPrimaryButton(
                      label: 'Reorder These Items',
                      icon: Icons.replay_rounded,
                      width: double.infinity,
                      onPressed: () async {
                        final expectedDealerId = order.customerId;
                        final variantIds = order.lineItems.map((i) => i.variantId).toList();
                        if (variantIds.isEmpty) return;
                        try {
                          final variantsData = await supabase
                              .from('variants_with_current_discount')
                              .select()
                              .inFilter('id', variantIds)
                              .eq('is_active', true);

                          // Revalidate selected dealer identity before previewing
                          final activeDealer = ref.read(currentCustomerProvider).valueOrNull;
                          if (activeDealer == null || activeDealer.id != expectedDealerId) {
                            throw StateError('Active dealer changed during reorder; cancelled to protect cart isolation.');
                          }

                          final variantMap = {
                            for (final row in (variantsData as List))
                              row['id'] as String: Variant.fromJson(row as Map<String, dynamic>)
                          };
                          final enforcePkg = ref.read(appSettingsProvider).valueOrNull?.enforcePkgMultiples ?? false;
                          final currentCart = List<CartItem>.from(ref.read(cartProvider));
                          final plan = ReorderPlan.build(
                            historicalLines: order.lineItems,
                            currentCatalogById: variantMap,
                            currentCart: currentCart,
                            enforcePkgMultiples: enforcePkg,
                          );

                          if (!context.mounted) return;
                          final decision = await showReorderPlanDialog(
                            context: context,
                            dealerName: activeDealer.name,
                            plan: plan,
                          );
                          if (decision == null || decision == ReorderDecision.cancel) return;

                          // Revalidate active dealer again after user confirmation
                          final postDealer = ref.read(currentCustomerProvider).valueOrNull;
                          if (postDealer == null || postDealer.id != expectedDealerId) {
                            throw StateError('Active dealer changed before applying reorder.');
                          }

                          final latestCart = List<CartItem>.from(ref.read(cartProvider));
                          final nextCart = plan.applyDecision(
                            decision: decision,
                            currentCart: latestCart,
                          );
                          ref.read(cartProvider.notifier).replaceCartItems(nextCart);

                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  decision == ReorderDecision.replace
                                      ? 'Replaced cart with ${plan.validItems.length} valid item(s).'
                                      : 'Merged ${plan.validItems.length} valid item(s) into your cart.',
                                ),
                                backgroundColor: AppTheme.statusSuccess,
                              ),
                            );
                            context.go(AppRoutes.customerCart);
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Check your cart before retrying this order.'), backgroundColor: AppTheme.errorRed),
                            );
                          }
                        }
                      },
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

/// Reusable explicit reorder confirmation dialog (`O07`) displaying overlaps,
/// unavailable items, price changes, package issues, and selected buyer.
Future<ReorderDecision?> showReorderPlanDialog({
  required BuildContext context,
  required String dealerName,
  required ReorderPlan plan,
}) {
  return showDialog<ReorderDecision>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Reorder Preview — $dealerName'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (plan.hasOverlaps)
                const Text(
                  'Some items are already in your cart. Choose Merge to add quantities or Replace to swap.',
                  style: TextStyle(fontSize: 12, color: AppTheme.statusPending, fontWeight: FontWeight.w600),
                ),
              if (plan.hasUnavailable || plan.hasPkgIssues || plan.hasPriceChanges) ...[
                const SizedBox(height: 6),
                const Text(
                  'Review flagged items below before continuing.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
              const SizedBox(height: 10),
              ...plan.lines.map((line) {
                final details = <String>[
                  'Order: ${line.requestedQty}',
                  if (line.existingCartQty > 0) 'In cart: ${line.existingCartQty} → Merge: ${line.mergedQty}',
                  if (line.priceChanged) 'MRP ₹${line.oldMrp.toStringAsFixed(2)} → ₹${line.currentMrp.toStringAsFixed(2)}',
                ];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        line.name,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: line.available && line.pkgValid ? AppTheme.textPrimary : AppTheme.errorRed,
                        ),
                      ),
                      Text(
                        details.join(' · '),
                        style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                      ),
                      if (line.issue != null)
                        Text(
                          line.issue!,
                          style: const TextStyle(fontSize: 11, color: AppTheme.errorRed),
                        ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(ReorderDecision.cancel),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: plan.validItems.isEmpty
              ? null
              : () => Navigator.of(ctx).pop(ReorderDecision.replace),
          child: const Text('Replace Cart'),
        ),
        FilledButton(
          onPressed: plan.validItems.isEmpty
              ? null
              : () => Navigator.of(ctx).pop(ReorderDecision.merge),
          child: const Text('Merge'),
        ),
      ],
    ),
  );
}
