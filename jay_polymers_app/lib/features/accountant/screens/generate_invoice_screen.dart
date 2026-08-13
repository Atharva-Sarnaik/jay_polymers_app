// ─────────────────────────────────────────────────────────────
// generate_invoice_screen.dart — Accountant: generate GST invoice
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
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
          const SnackBar(content: Text('Invoice generated!'), backgroundColor: AppTheme.successGreen),
        );
        // Print immediately
        final pdfBytes = await http.get(Uri.parse(invoiceUrl)).then((r) => r.bodyBytes);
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
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));

          final lineItems = order.lineItems;
          double subtotal = 0;
          for (final item in lineItems) {
            subtotal += item.computedLineTotal;
          }
          final orderDisc = order.orderDiscountPct ?? 0;
          final afterOrderDisc = subtotal * (1 - orderDisc / 100);
          // GST 18% default (CGST 9% + SGST 9% intra-state)
          // TODO: determine inter vs intra from client GSTIN vs customer GSTIN state
          const gstRate = 18.0;
          final taxable = afterOrderDisc;
          final cgst = taxable * 0.09;
          final sgst = taxable * 0.09;
          final total = taxable + cgst + sgst;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                child: Row(children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back), 
                    onPressed: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go(AppRoutes.accountantQueue);
                      }
                    }
                  ),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Generate Invoice', style: Theme.of(context).textTheme.displayMedium),
                    Text(order.customerName ?? '', style: Theme.of(context).textTheme.bodyMedium),
                  ])),
                ]),
              ),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    // Invoice preview summary
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Invoice Summary', style: Theme.of(context).textTheme.titleMedium),
                          const Divider(height: 20),
                          ...lineItems.map((item) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Row(children: [
                              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(item.variantName ?? '', style: Theme.of(context).textTheme.bodyLarge),
                                Text('${item.qty} × ${_currencyFmt.format(item.computedUnitPrice)} (MRP ${_currencyFmt.format(item.mrpSnapshot)})',
                                    style: Theme.of(context).textTheme.bodySmall),
                                if (item.additionalDiscountRate > 0)
                                  Text('Addl disc: ${item.additionalDiscountRate.toStringAsFixed(1)}%',
                                      style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 11)),
                              ])),
                              Text(_currencyFmt.format(item.computedLineTotal),
                                  style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600)),
                            ]),
                          )),
                          const Divider(height: 16),
                          _SummaryRow('Subtotal', _currencyFmt.format(subtotal), context),
                          if (orderDisc > 0)
                            _SummaryRow('Order Disc (${orderDisc.toStringAsFixed(1)}%)', '- ${_currencyFmt.format(subtotal * orderDisc / 100)}', context),
                          _SummaryRow('Taxable Value', _currencyFmt.format(taxable), context),
                          _SummaryRow('CGST (9%)', _currencyFmt.format(cgst), context),
                          _SummaryRow('SGST (9%)', _currencyFmt.format(sgst), context),
                          const Divider(height: 16),
                          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                            Text('TOTAL', style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w700, fontSize: 18)),
                            Text(_currencyFmt.format(total), style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 22)),
                          ]),
                        ]),
                      ),
                    ),

                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.accentPrimary.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.accentPrimary.withOpacity(0.2)),
                      ),
                      child: Row(children: [
                        const Icon(Icons.info_outline, color: AppTheme.accentPrimary, size: 18),
                        const SizedBox(width: 10),
                        Expanded(child: Text(
                          'Generating this invoice will lock all prices. This action cannot be undone.',
                          style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 12),
                        )),
                      ]),
                    ),

                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      height: 56,
                      child: ElevatedButton.icon(
                        onPressed: _generating ? null : () => _generate(order),
                        icon: _generating
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5, valueColor: AlwaysStoppedAnimation(AppTheme.pageBackground)))
                            : const Icon(Icons.receipt_long_outlined),
                        label: Text(_generating ? 'Generating...' : 'Generate & Print Invoice'),
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size.fromHeight(56),
                          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _SummaryRow(String label, String value, BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(label, style: Theme.of(context).textTheme.bodyMedium),
        Text(value, style: Theme.of(context).textTheme.bodyMedium),
      ]),
    );
  }
}
