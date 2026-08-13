// ─────────────────────────────────────────────────────────────
// order_detail_screen.dart — Accountant: full order view + chit
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:http/http.dart' as http;

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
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
          variants(name, hsn_code, series(name, brands(name)))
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
        // Open PDF for print
        final pdfBytes = await http.get(Uri.parse(chitUrl)).then((r) => r.bodyBytes);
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
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));
          final lineItems = order.lineItems;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => context.go(AppRoutes.accountantQueue)),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Order Detail', style: Theme.of(context).textTheme.displayMedium),
                    Text(order.invoiceNumber ?? 'Pending invoice', style: Theme.of(context).textTheme.bodyMedium),
                  ])),
                  StatusBadge(status: order.status),
                ]),
              ),
              const SizedBox(height: 16),

              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    // Customer card
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Customer', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 8),
                          Text(order.customerName ?? 'Unknown', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 12),
                          Text('Sales Rep', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 4),
                          ref.watch(repNameProvider(order.employeeId)).when(
                            loading: () => const Text('Loading...'),
                            error: (_, __) => const Text('Unknown'),
                            data: (name) => Text(name, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: AppTheme.accentPrimary)),
                          ),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Line items
                    Text('Items', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    ...lineItems.map((item) => Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${item.brandName ?? ''} · ${item.seriesName ?? ''}',
                                  style: Theme.of(context).textTheme.bodySmall),
                              Text(item.variantName ?? '', style: Theme.of(context).textTheme.titleMedium),
                              if (item.hsnCode != null)
                                Text('HSN: ${item.hsnCode}', style: Theme.of(context).textTheme.bodySmall),
                              Text('MRP: ${_currencyFmt.format(item.mrpSnapshot)} | Std disc: ${item.stdDiscountRateSnapshot.toStringAsFixed(1)}%',
                                  style: Theme.of(context).textTheme.bodySmall),
                              if (item.additionalDiscountRate > 0)
                                Text('Addl disc: ${item.additionalDiscountRate.toStringAsFixed(1)}%',
                                    style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 12)),
                            ]),
                          ),
                          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            Text('× ${item.qty}', style: Theme.of(context).textTheme.titleMedium),
                            Text(_currencyFmt.format(item.computedLineTotal),
                                style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600)),
                          ]),
                        ]),
                      ),
                    )),

                    const SizedBox(height: 16),

                    // Action buttons based on status
                    if (order.status == 'SUBMITTED') ...[
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _generatingChit ? null : () => _generateChit(order),
                          icon: _generatingChit
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation(AppTheme.pageBackground)))
                              : const Icon(Icons.print_outlined),
                          label: Text(_generatingChit ? 'Generating Chit...' : 'Generate & Print Chit'),
                          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        ),
                      ),
                    ],

                    if (order.chitPdfUrl != null) ...[
                      OutlinedButton.icon(
                        onPressed: () async {
                          final pdfBytes = await http.get(Uri.parse(order.chitPdfUrl!)).then((r) => r.bodyBytes);
                          await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
                        },
                        icon: const Icon(Icons.print_outlined),
                        label: const Text('Reprint Chit'),
                      ),
                      const SizedBox(height: 8),
                    ],

                    if (order.status == 'CHIT_GENERATED') ...[
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => context.push(AppRoutes.accountantDiscount.replaceFirst(':orderId', order.id)),
                          icon: const Icon(Icons.discount_outlined),
                          label: const Text('Apply Discount'),
                          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        ),
                      ),
                    ],

                    if (order.status == 'DISCOUNTED') ...[
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => context.push(AppRoutes.accountantInvoice.replaceFirst(':orderId', order.id)),
                          icon: const Icon(Icons.receipt_long_outlined),
                          label: const Text('Generate Invoice'),
                          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        ),
                      ),
                    ],

                    if (order.invoicePdfUrl != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final pdfBytes = await http.get(Uri.parse(order.invoicePdfUrl!)).then((r) => r.bodyBytes);
                          await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
                        },
                        icon: const Icon(Icons.picture_as_pdf_outlined),
                        label: const Text('Print / View Invoice'),
                      ),
                    ],
                  ]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
