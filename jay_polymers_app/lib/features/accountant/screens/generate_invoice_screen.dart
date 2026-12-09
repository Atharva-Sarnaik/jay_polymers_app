// ─────────────────────────────────────────────────────────────
// generate_invoice_screen.dart — Accountant: generate GST invoice
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';

import '../../../core/config/app_config.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/storage_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import 'order_detail_screen.dart';

class GenerateInvoiceScreen extends ConsumerStatefulWidget {
  final String orderId;
  const GenerateInvoiceScreen({super.key, required this.orderId});

  @override
  ConsumerState<GenerateInvoiceScreen> createState() => _GenerateInvoiceScreenState();
}

class _GenerateInvoiceScreenState extends ConsumerState<GenerateInvoiceScreen> {
  bool _generating = false;
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  Future<void> _generate(Order order) async {
    setState(() => _generating = true);
    try {
      final resp = await supabase.functions.invoke('generate-invoice', body: {'order_id': order.id});
      if (resp.status != 200) throw Exception('Invoice generation failed: ${resp.data}');

      final invoiceUrl = resp.data['invoice_url'] as String?;
      if (invoiceUrl == null) throw Exception('No invoice URL returned');

      ref.invalidate(orderDetailProvider(widget.orderId));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Invoice generated!'), backgroundColor: AppTheme.statusSuccess),
        );
        final pdfBytes = await StorageService.downloadPdfBytes(
          AppConfig.bucketInvoices,
          invoiceUrl,
        );
        await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
        if (mounted) context.go(AppRoutes.accountantQueue);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _generating = false);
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
          double subtotal = 0;
          for (final item in lineItems) {
            subtotal += item.computedLineTotal;
          }
          final orderDisc = order.orderDiscountPct ?? 0;
          final afterOrderDisc = subtotal * (1 - orderDisc / 100);
          final taxable = afterOrderDisc;
          final cgst = taxable * 0.09;
          final sgst = taxable * 0.09;
          final total = taxable + cgst + sgst;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 24, 12),
                decoration: const BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      onPressed: () {
                        if (context.canPop()) {
                          context.pop();
                        } else {
                          context.go(AppRoutes.accountantQueue);
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Generate GST Invoice',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            order.customerName ?? '',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Invoice Summary Breakdown', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary)),
                            const SizedBox(height: 12),
                            ...lineItems.map((item) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(item.variantName ?? '', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
                                        Text(
                                          '${item.qty} × ${_currencyFmt.format(item.computedUnitPrice)}',
                                          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    _currencyFmt.format(item.computedLineTotal),
                                    style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 13),
                                  ),
                                ],
                              ),
                            )),
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Divider(height: 1, color: AppTheme.cardBorder),
                            ),
                            _SummaryRow('Subtotal', _currencyFmt.format(subtotal)),
                            if (orderDisc > 0)
                              _SummaryRow('Order Discount (${orderDisc.toStringAsFixed(1)}%)', '- ${_currencyFmt.format(subtotal * orderDisc / 100)}', isDiscount: true),
                            _SummaryRow('Taxable Value', _currencyFmt.format(taxable)),
                            _SummaryRow('CGST (9%)', _currencyFmt.format(cgst)),
                            _SummaryRow('SGST (9%)', _currencyFmt.format(sgst)),
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Divider(height: 1, color: AppTheme.cardBorder),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('TOTAL PAYABLE', style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w700, fontSize: 15)),
                                Text(_currencyFmt.format(total), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 20)),
                              ],
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.accentTint,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppTheme.accentPrimary.withValues(alpha: 0.2)),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.info_outline_rounded, color: AppTheme.accentPrimary, size: 18),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Generating this invoice locks all item discounts and creates an official PDF invoice number.',
                                style: TextStyle(color: AppTheme.accentPrimary, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 20),
                      AppPrimaryButton(
                        label: _generating ? 'Generating Invoice...' : 'Generate & Print Invoice',
                        icon: Icons.receipt_long_outlined,
                        width: double.infinity,
                        height: 48,
                        isLoading: _generating,
                        onPressed: () => _generate(order),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _SummaryRow(String label, String value, {bool isDiscount = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: isDiscount ? AppTheme.accentPrimary : AppTheme.textSecondary)),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isDiscount ? FontWeight.w600 : FontWeight.w500,
              color: isDiscount ? AppTheme.accentPrimary : AppTheme.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
