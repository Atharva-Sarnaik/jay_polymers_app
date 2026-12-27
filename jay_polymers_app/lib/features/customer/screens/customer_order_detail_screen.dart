// ─────────────────────────────────────────────────────────────
// customer_order_detail_screen.dart — Customer: order detail view
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:printing/printing.dart';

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
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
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
                          if (order.invoiceNumber != null) ...[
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
                    
                    // Totals
                    Builder(
                      builder: (context) {
                        final subtotal = order.lineItems.fold(0.0, (s, i) => s + i.computedLineTotal);
                        final orderDiscount = order.orderDiscountPct ?? 0;
                        final taxableValue = subtotal * (1 - orderDiscount / 100);
                        final cgst = taxableValue * 0.09;
                        final sgst = taxableValue * 0.09;
                        final grandTotal = taxableValue + cgst + sgst;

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
                              if (orderDiscount > 0) ...[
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
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('CGST (9%)', style: Theme.of(context).textTheme.bodySmall),
                                  Text(currencyFmt.format(cgst), style: Theme.of(context).textTheme.bodySmall),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('SGST (9%)', style: Theme.of(context).textTheme.bodySmall),
                                  Text(currencyFmt.format(sgst), style: Theme.of(context).textTheme.bodySmall),
                                ],
                              ),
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
                      }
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
                                SnackBar(content: Text('Error loading invoice: $e'), backgroundColor: AppTheme.errorRed),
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

                          // Revalidate selected dealer identity before modifying cart
                          final activeDealer = ref.read(currentCustomerProvider).valueOrNull;
                          if (activeDealer == null || activeDealer.id != expectedDealerId) {
                            throw StateError('Active dealer changed during reorder; cancelled to protect cart isolation.');
                          }

                          final variantMap = {
                            for (final row in (variantsData as List))
                              row['id'] as String: Variant.fromJson(row as Map<String, dynamic>)
                          };

                          final cartNotifier = ref.read(cartProvider.notifier);
                          int added = 0;
                          for (final item in order.lineItems) {
                            final v = variantMap[item.variantId];
                            if (v != null) {
                              cartNotifier.setVariantQty(v, item.qty);
                              added++;
                            }
                          }

                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Added $added item(s) to your cart'),
                                backgroundColor: AppTheme.statusSuccess,
                              ),
                            );
                            context.go(AppRoutes.customerCart);
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Error reordering: $e'), backgroundColor: AppTheme.errorRed),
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
