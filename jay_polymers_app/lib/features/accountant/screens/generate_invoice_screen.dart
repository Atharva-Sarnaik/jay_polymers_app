// ─────────────────────────────────────────────────────────────
// generate_invoice_screen.dart — Accountant: generate GST invoice
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/app_config.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/storage_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_invoice_pdf.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../admin/screens/tally_settings_screen.dart';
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

  Future<void> _generate(Order order, TallyConfig? tallyConfig) async {
    setState(() => _generating = true);
    try {
      if (tallyConfig != null && tallyConfig.isEnabled) {
        await _postToTallyAndFinalize(order, tallyConfig);
      } else {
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
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _postToTallyAndFinalize(Order order, TallyConfig cfg) async {
    // 1. Fetch full customer & variants for Tally mapping
    final custData = await supabase.from('customers').select().eq('id', order.customerId).single();
    var customer = Customer.fromJson(custData);

    final variantIds = order.lineItems.map((l) => l.variantId).toSet().toList();
    final variantsData = variantIds.isEmpty
        ? <dynamic>[]
        : await supabase.from('variants').select().inFilter('id', variantIds);
    final variantsById = <String, Variant>{
      for (final row in variantsData)
        row['id'] as String: Variant.fromJson(row as Map<String, dynamic>)
    };

    // 2. Auto-create missing Customer ledger in Tally
    if (customer.tallyLedgerName == null || customer.tallyLedgerName!.isEmpty) {
      final ledgerRes = await TallyClient.upsertCustomerLedger(cfg.host, cfg.companyName, customer);
      if (ledgerRes.success) {
        await supabase.from('customers').update({
          'tally_ledger_name': customer.name,
          'tally_synced_at': DateTime.now().toIso8601String(),
        }).eq('id', customer.id);
        customer = Customer.fromJson({...custData, 'tally_ledger_name': customer.name});
      }
    }

    // 3. Auto-create missing Stock Items in Tally
    for (final entry in variantsById.entries.toList()) {
      final v = entry.value;
      if (v.tallyStockItemName == null || v.tallyStockItemName!.isEmpty) {
        final itemRes = await TallyClient.upsertStockItem(cfg.host, cfg.companyName, v);
        if (itemRes.success) {
          await supabase.from('variants').update({'tally_stock_item_name': v.name}).eq('id', v.id);
          variantsById[entry.key] = Variant(
            id: v.id,
            seriesId: v.seriesId,
            name: v.name,
            mrp: v.mrp,
            stdPkgQty: v.stdPkgQty,
            boxPkgQty: v.boxPkgQty,
            hsnCode: v.hsnCode,
            isActive: v.isActive,
            tallyStockItemName: v.name,
            tallyUnit: v.tallyUnit,
            gstRatePct: v.gstRatePct,
            createdAt: v.createdAt,
          );
        }
      }
    }

    // 4. Post Sales Voucher to Tally (creates the single official invoice)
    final appSettings = ref.read(appSettingsProvider).valueOrNull;
    final sellerGstin = (appSettings?.sellerGstin.isNotEmpty ?? false)
        ? appSettings!.sellerGstin
        : AppConfig.sellerGstin;

    final vchRes = await TallyClient.postSalesVoucher(
      config: cfg,
      order: order,
      customer: customer,
      lineItems: order.lineItems,
      variantsById: variantsById,
      sellerGstin: sellerGstin,
    );

    if (!vchRes.success) {
      await supabase.from('orders').update({
        'tally_sync_status': 'FAILED',
        'tally_sync_error': vchRes.error,
      }).eq('id', order.id);
      throw Exception('Tally posting failed: ${vchRes.error}');
    }

    final invoiceNumber = vchRes.voucherNumber!;

    // 5. Generate single PDF stamped with Tally's Voucher Number and upload to Storage
    final pdfBytes = await TallyInvoicePdf.build(
      invoiceNumber: invoiceNumber,
      order: order,
      customer: customer,
      lineItems: order.lineItems,
      variantsById: variantsById,
      settings: appSettings,
    );

    final storagePath = 'invoices/${order.id}_tally_${DateTime.now().millisecondsSinceEpoch}.pdf';
    await supabase.storage.from(AppConfig.bucketInvoices).uploadBinary(
          storagePath,
          pdfBytes,
          fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
        );

    // 6. Update line items & order status in Supabase
    final orderDiscPct = order.orderDiscountPct ?? 0.0;
    await Future.wait(
      order.lineItems.map((item) {
        final effectiveUnit = item.computedUnitPrice * (1 - orderDiscPct / 100);
        return supabase.from('order_line_items').update({
          'effective_unit_price': effectiveUnit,
          'line_total': effectiveUnit * item.qty,
        }).eq('id', item.id);
      }),
    );

    await supabase.from('orders').update({
      'status': 'INVOICED',
      'invoice_number': invoiceNumber,
      'invoice_pdf_url': storagePath,
      'invoiced_at': DateTime.now().toIso8601String(),
      'tally_voucher_number': invoiceNumber,
      'tally_voucher_guid': vchRes.guid,
      'tally_master_id': vchRes.masterId,
      'tally_sync_status': 'POSTED',
      'tally_sync_error': null,
      'tally_synced_at': DateTime.now().toIso8601String(),
    }).eq('id', order.id);

    ref.invalidate(orderDetailProvider(widget.orderId));

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Posted to Tally! Single Invoice: $invoiceNumber'),
          backgroundColor: AppTheme.statusSuccess,
        ),
      );
      await Printing.layoutPdf(onLayout: (_) async => pdfBytes);
      if (mounted) context.go(AppRoutes.accountantQueue);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderAsync = ref.watch(orderDetailProvider(widget.orderId));
    final tallyConfig = ref.watch(tallyConfigProvider).valueOrNull;
    final isTallyMode = tallyConfig?.isEnabled ?? false;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: orderAsync.when(
        loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
        error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));

          final lineItems = order.lineItems;
          final orderDisc = order.orderDiscountPct ?? 0;
          double subtotal = 0;
          double taxable = 0;
          double totalTax = 0;
          for (final item in lineItems) {
            subtotal += item.computedLineTotal;
            final lineAfterOrderDisc =
                item.computedUnitPrice * (1 - orderDisc / 100) * item.qty;
            taxable += lineAfterOrderDisc;
            totalTax += lineAfterOrderDisc * (item.gstRatePct / 100);
          }
          final cgst = totalTax / 2;
          final sgst = totalTax / 2;
          final total = (taxable + totalTax).roundToDouble();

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
                          if (isTallyMode)
                            Text('Tally · ${tallyConfig!.companyName}',
                                style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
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
                          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                            _summaryRow('Subtotal', _currencyFmt.format(subtotal)),
                            if (orderDisc > 0)
                              _summaryRow('Order Discount (${orderDisc.toStringAsFixed(1)}%)', '- ${_currencyFmt.format(subtotal * orderDisc / 100)}', isDiscount: true),
                            _summaryRow('Taxable Value', _currencyFmt.format(taxable)),
                            _summaryRow('CGST (by item slab)', _currencyFmt.format(cgst)),
                            _summaryRow('SGST (by item slab)', _currencyFmt.format(sgst)),
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Divider(height: 1, color: AppTheme.cardBorder),
                            ),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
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
                        child: Row(
                          children: [
                            const Icon(Icons.info_outline_rounded, color: AppTheme.accentPrimary, size: 18),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                isTallyMode
                                    ? 'Single-Invoice Tally Mode: Posting creates 1 official Sales Voucher in TallyPrime (${tallyConfig!.companyName}) and syncs its invoice number & PDF here.'
                                    : 'Generating this invoice locks all item discounts and creates an official PDF invoice number.',
                                style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 20),
                      AppPrimaryButton(
                        label: _generating
                            ? (isTallyMode ? 'Posting to Tally...' : 'Generating Invoice...')
                            : (isTallyMode ? 'Post to Tally & Finalize Invoice' : 'Generate & Print Invoice'),
                        icon: isTallyMode ? Icons.sync_alt_rounded : Icons.receipt_long_outlined,
                        width: double.infinity,
                        height: 48,
                        isLoading: _generating,
                        onPressed: () => _generate(order, tallyConfig),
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

  Widget _summaryRow(String label, String value, {bool isDiscount = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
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
