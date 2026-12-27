// ─────────────────────────────────────────────────────────────
// order_detail_screen.dart — Accountant: full order view + chit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';

import '../../../core/config/app_config.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/storage_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/status_badge.dart';
import 'order_queue_screen.dart' show repNameProvider;

final orderDetailProvider = FutureProvider.autoDispose.family<Order?, String>((ref, orderId) async {
  final data = await supabase
      .from('orders')
      .select('''
        *,
        customers(name, phone, address, gstin),
        order_line_items(
          *,
          variants(name, hsn_code, gst_rate_pct, series(name, brands(name)))
        )
      ''')
      .eq('id', orderId)
      .maybeSingle();
  if (data == null) return null;
  return Order.fromJson(data);
});

class OrderDetailScreen extends ConsumerStatefulWidget {
  final String orderId;
  const OrderDetailScreen({super.key, required this.orderId});

  @override
  ConsumerState<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends ConsumerState<OrderDetailScreen> {
  bool _generatingChit = false;
  int _mobileTab = 0; // 0 = Order, 1 = Customer & Status (Crevio mobile pattern)
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _generateChit(Order order) async {
    setState(() => _generatingChit = true);
    try {
      final resp = await supabase.functions.invoke('generate-chit', body: {'order_id': order.id});
      if (resp.status != 200) throw Exception('Chit generation failed: ${resp.data}');
      final chitUrl = resp.data['chit_url'] as String?;
      if (chitUrl == null) throw Exception('No chit URL returned');

      ref.invalidate(orderDetailProvider(widget.orderId));

      if (mounted) {
        final pdfBytes = await StorageService.downloadPdfBytes(
          AppConfig.bucketChits,
          chitUrl,
        );
        await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _generatingChit = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderAsync = ref.watch(orderDetailProvider(widget.orderId));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: orderAsync.when(
        loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
        error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));
          final lineItems = order.lineItems;

          final subtotal = lineItems.fold(0.0, (s, i) => s + i.computedLineTotal);
          final orderDiscount = order.orderDiscountPct ?? 0;
          final grandTotal = subtotal * (1 - orderDiscount / 100);

          final customerCard = AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: AppTheme.accentTint,
                      child: Text(
                        (order.customerName ?? 'C').substring(0, 1).toUpperCase(),
                        style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            order.customerName ?? 'Unknown Customer',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text('Order #${order.id.substring(0, 8).toUpperCase()}', style: AppTheme.monoCodeSmall),
                        ],
                      ),
                    ),
                  ],
                ),
                const Divider(height: 24),
                const Text('Sales Representative', style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                ref.watch(repNameProvider(order.employeeId)).when(
                      loading: () => const Text('Loading...', style: TextStyle(fontSize: 13, color: AppTheme.textMuted)),
                      error: (_, _) => const Text('Direct Customer Order', style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
                      data: (name) => Text(name, style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.accentPrimary, fontSize: 14)),
                    ),
                if (order.invoiceNumber != null) ...[
                  const SizedBox(height: 12),
                  const Text('Invoice Number', style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(order.invoiceNumber!, style: AppTheme.monoCode),
                ],
                if (order.status == 'INVOICED' || order.status == 'SENT_TO_CUSTOMER') ...[
                  const Divider(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Payment Status', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: AppTheme.textPrimary)),
                      DropdownButton<String>(
                        value: order.paymentStatus,
                        underline: const SizedBox.shrink(),
                        items: const [
                          DropdownMenuItem(value: 'UNPAID', child: Text('UNPAID')),
                          DropdownMenuItem(value: 'PARTIAL', child: Text('PARTIAL')),
                          DropdownMenuItem(value: 'PAID', child: Text('PAID')),
                        ],
                        onChanged: (val) async {
                          if (val == null || val == order.paymentStatus) return;
                          await supabase.rpc('update_order_payment_status_manual', params: {
                            'p_order_id': order.id,
                            'p_payment_status': val,
                          });
                          ref.invalidate(orderDetailProvider(widget.orderId));
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
          );

          final statementCard = AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Order Statement', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppTheme.textPrimary)),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Subtotal', style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
                    Text(_currencyFmt.format(subtotal), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary)),
                  ],
                ),
                if (orderDiscount > 0) ...[
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Order Discount (${orderDiscount.toStringAsFixed(1)}%)', style: const TextStyle(fontSize: 13, color: AppTheme.accentPrimary)),
                      Text('- ${_currencyFmt.format(subtotal * orderDiscount / 100)}', style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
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
                    const Text('Grand Total', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary)),
                    Text(_currencyFmt.format(grandTotal), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 20)),
                  ],
                ),
              ],
            ),
          );

          final actionsColumn = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (order.status == 'SUBMITTED') ...[
                AppPrimaryButton(
                  label: _generatingChit ? 'Generating Chit...' : 'Generate & Print Chit',
                  icon: Icons.print_outlined,
                  width: double.infinity,
                  isLoading: _generatingChit,
                  onPressed: () => _generateChit(order),
                ),
                if (ref.watch(appSettingsProvider).maybeWhen(
                      data: (s) => s.id.isNotEmpty && !s.requireChitBeforeInvoice,
                      orElse: () => false,
                    )) ...[
                  const SizedBox(height: 8),
                  AppSecondaryButton(
                    label: 'Skip Chit & Apply Discount',
                    icon: Icons.discount_outlined,
                    width: double.infinity,
                    onPressed: () => context.push(AppRoutes.accountantDiscount.replaceFirst(':orderId', order.id)),
                  ),
                  const SizedBox(height: 8),
                  AppSecondaryButton(
                    label: 'Skip Chit & Generate Invoice',
                    icon: Icons.receipt_long_outlined,
                    width: double.infinity,
                    onPressed: () => context.push(AppRoutes.accountantInvoice.replaceFirst(':orderId', order.id)),
                  ),
                ],
              ],
              if (order.chitPdfUrl != null) ...[
                const SizedBox(height: 8),
                AppSecondaryButton(
                  label: 'Reprint Chit',
                  icon: Icons.print_outlined,
                  width: double.infinity,
                  onPressed: () async {
                    try {
                      final pdfBytes = await StorageService.downloadPdfBytes(
                        AppConfig.bucketChits,
                        order.chitPdfUrl!,
                      );
                      await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Error loading chit: $e'), backgroundColor: AppTheme.errorRed),
                        );
                      }
                    }
                  },
                ),
              ],
              if (order.status == 'CHIT_GENERATED')
                AppPrimaryButton(
                  label: 'Apply Discount',
                  icon: Icons.discount_outlined,
                  width: double.infinity,
                  onPressed: () => context.push(AppRoutes.accountantDiscount.replaceFirst(':orderId', order.id)),
                ),
              if (order.status == 'DISCOUNTED')
                AppPrimaryButton(
                  label: 'Generate Invoice',
                  icon: Icons.receipt_long_outlined,
                  width: double.infinity,
                  onPressed: () => context.push(AppRoutes.accountantInvoice.replaceFirst(':orderId', order.id)),
                ),
              if (order.invoicePdfUrl != null) ...[
                const SizedBox(height: 8),
                AppSecondaryButton(
                  label: 'Print / View Invoice PDF',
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
              ],
            ],
          );

          final lineItemsSection = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Order Items (${lineItems.length})', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary)),
              const SizedBox(height: 10),
              ...lineItems.map(
                (item) => AppCard(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${item.brandName ?? ''} · ${item.seriesName ?? ''}',
                              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.variantName ?? '',
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: AppTheme.textPrimary),
                            ),
                            const SizedBox(height: 5),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Text('MRP: ${_currencyFmt.format(item.mrpSnapshot)}', style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                                Text('Std Disc: ${item.stdDiscountRateSnapshot.toStringAsFixed(1)}%', style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                                if (item.additionalDiscountRate > 0)
                                  Text(
                                    'Addl Disc: ${item.additionalDiscountRate.toStringAsFixed(1)}%',
                                    style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 12, fontWeight: FontWeight.w600),
                                  ),
                                if (item.hsnCode != null) Text('HSN: ${item.hsnCode}', style: AppTheme.monoCodeSmall),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('Qty: ${item.qty}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
                          const SizedBox(height: 2),
                          Text(
                            _currencyFmt.format(item.computedLineTotal),
                            style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 14),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );

          return Column(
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
                      onPressed: () => context.go(AppRoutes.accountantQueue),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Order Details',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppTheme.textPrimary, letterSpacing: -0.3),
                          ),
                          const SizedBox(height: 2),
                          Text('Order #${order.id.substring(0, 8).toUpperCase()}', style: AppTheme.monoCodeSmall),
                        ],
                      ),
                    ),
                    StatusBadge(status: order.status),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 760;
                    final pad = Responsive.pagePadding(context);

                    if (wide) {
                      return SingleChildScrollView(
                        padding: pad,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 7, child: lineItemsSection),
                            const SizedBox(width: 20),
                            SizedBox(
                              width: 340,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  customerCard,
                                  const SizedBox(height: 14),
                                  statementCard,
                                  const SizedBox(height: 16),
                                  actionsColumn,
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    // Mobile / compact tablet: Crevio-style [ Order | Customer ] segmented pill switcher
                    return Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceHover,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                _SegmentTab(
                                  label: 'Order',
                                  selected: _mobileTab == 0,
                                  onTap: () => setState(() => _mobileTab = 0),
                                ),
                                _SegmentTab(
                                  label: 'Customer',
                                  selected: _mobileTab == 1,
                                  onTap: () => setState(() => _mobileTab = 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            padding: pad,
                            child: _mobileTab == 0
                                ? Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      lineItemsSection,
                                      const SizedBox(height: 14),
                                      statementCard,
                                      const SizedBox(height: 16),
                                      actionsColumn,
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      customerCard,
                                      const SizedBox(height: 14),
                                      statementCard,
                                      const SizedBox(height: 16),
                                      actionsColumn,
                                    ],
                                  ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SegmentTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentTab({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? AppTheme.surfacePrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            boxShadow: selected
                ? const [BoxShadow(color: Color(0x0D0F172A), blurRadius: 4, offset: Offset(0, 1))]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
