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
import '../../../core/tally/tally_capability.dart';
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

  Future<void> _generate(Order order, TallyCapabilityState capability) async {
    final needsPdfRecovery = order.tallySyncStatus == 'POSTED' &&
        (order.tallyVoucherNumber?.isNotEmpty ?? false) &&
        (order.status != 'INVOICED' || (order.invoicePdfUrl?.isEmpty ?? true));

    if (_generating || (!capability.canIssueInvoice && !needsPdfRecovery)) return;
    if (order.lineItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cannot invoice an empty order.'), backgroundColor: AppTheme.errorRed),
      );
      return;
    }
    if (!needsPdfRecovery &&
        (order.status == 'INVOICED' ||
            order.status == 'SENT_TO_CUSTOMER' ||
            order.tallySyncStatus == 'POSTED')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Order is already invoiced/posted.'), backgroundColor: AppTheme.errorRed),
      );
      return;
    }
    if (order.tallySyncStatus == 'UNCERTAIN' || order.tallySyncStatus == 'RESERVING') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Check Tally before retrying: previous posting outcome is uncertain.'),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }

    setState(() => _generating = true);
    try {
      if (needsPdfRecovery) {
        await _finalizePostedTallyPdf(order, capability.appSettings!);
        return;
      }
      final issuerMode = capability.issuerMode;
      if (issuerMode == TallyIssuerMode.tally) {
        await _postToTallyAndFinalize(order, capability);
      } else if (issuerMode == TallyIssuerMode.standalone) {
        final resp = await supabase.functions.invoke(
          'generate-invoice',
          body: {
            'order_id': order.id,
            'issuer_mode': 'standalone',
            if (capability.configVersion != null) 'config_version': capability.configVersion,
          },
        );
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

  Future<void> _postToTallyAndFinalize(Order order, TallyCapabilityState capability) async {
    final cfg = capability.tallyConfig!;
    final appSettings = capability.appSettings!;
    if (capability.configVersion == null) {
      throw Exception('Configuration version is missing; refresh and retry.');
    }

    // 1. Fetch full customer & variants BEFORE reserving, so data-fetch errors don't orphan reservations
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

    // 2. Auto-create missing Customer ledger in Tally via narrow mapping RPC
    if (customer.tallyLedgerName == null || customer.tallyLedgerName!.isEmpty) {
      final ledgerRes = await TallyClient.upsertCustomerLedger(cfg.host, cfg.companyName, customer);
      if (ledgerRes.success) {
        await supabase.rpc('map_customer_tally_ledger', params: {
          'p_customer_id': customer.id,
          'p_ledger_name': customer.name,
          'p_expected_config_version': cfg.configVersion,
          'p_expected_company_name': cfg.companyName,
        });
        customer = Customer.fromJson({...custData, 'tally_ledger_name': customer.name});
      }
    }

    // 3. Auto-create missing Stock Items in Tally via narrow mapping RPC
    for (final entry in variantsById.entries.toList()) {
      final v = entry.value;
      if (v.tallyStockItemName == null || v.tallyStockItemName!.isEmpty) {
        final itemRes = await TallyClient.upsertStockItem(cfg.host, cfg.companyName, v);
        if (itemRes.success) {
          await supabase.rpc('map_variant_tally_stock_item', params: {
            'p_variant_id': v.id,
            'p_stock_item_name': v.name,
            'p_expected_config_version': cfg.configVersion,
            'p_expected_company_name': cfg.companyName,
          });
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

    // 4. Durable server-side reservation right before Sales Voucher transmission
    final reservation = await supabase.rpc('reserve_tally_invoice_issuance', params: {
      'p_order_id': order.id,
      'p_expected_config_version': capability.configVersion,
    });
    final attemptId = (reservation as Map)['attempt_id'] as String;

    // 5. Post Sales Voucher to Tally (creates the single official invoice)
    final sellerGstin = appSettings.sellerGstin.isNotEmpty
        ? appSettings.sellerGstin
        : AppConfig.sellerGstin;

    final TallyVoucherResult vchRes;
    try {
      vchRes = await TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        variantsById: variantsById,
        sellerGstin: sellerGstin,
      );
    } catch (e) {
      await supabase.rpc('release_tally_reservation_before_send', params: {
        'p_order_id': order.id,
        'p_attempt_id': attemptId,
        'p_error': 'Pre-transmission failure: $e',
      });
      ref.invalidate(orderDetailProvider(widget.orderId));
      rethrow;
    }

    if (!vchRes.success) {
      await supabase.rpc('record_tally_voucher_outcome', params: {
        'p_order_id': order.id,
        'p_attempt_id': attemptId,
        'p_status': vchRes.uncertain ? 'UNCERTAIN' : 'FAILED',
        'p_error': vchRes.error,
        'p_master_id': vchRes.masterId,
        'p_guid': vchRes.guid,
      });
      ref.invalidate(orderDetailProvider(widget.orderId));
      throw Exception(
        vchRes.uncertain
            ? 'Check Tally before retrying: ${vchRes.error}'
            : 'Tally posting failed: ${vchRes.error}',
      );
    }

    final invoiceNumber = vchRes.voucherNumber!;

    // Immediately persist verified voucher identity BEFORE PDF build/upload/finalization
    await supabase.rpc('record_tally_voucher_posted', params: {
      'p_order_id': order.id,
      'p_attempt_id': attemptId,
      'p_voucher_number': invoiceNumber,
      'p_guid': vchRes.guid,
      'p_master_id': vchRes.masterId,
    });
    ref.invalidate(orderDetailProvider(widget.orderId));

    await _buildUploadAndFinalizePdf(
      order: order,
      invoiceNumber: invoiceNumber,
      customer: customer,
      variantsById: variantsById,
      appSettings: appSettings,
      attemptId: attemptId,
      invoiceDate: order.invoicedAt ?? DateTime.now(),
    );
  }

  Future<void> _finalizePostedTallyPdf(Order order, AppSettings appSettings) async {
    // Do not regenerate an existing complete PDF
    if (order.invoicePdfUrl != null &&
        order.invoicePdfUrl!.trim().isNotEmpty &&
        (order.status == 'INVOICED' || order.status == 'SENT_TO_CUSTOMER')) {
      final bytes = await StorageService.downloadOrderInvoiceBytes(order.id);
      if (mounted) {
        await Printing.layoutPdf(onLayout: (_) async => bytes);
      }
      return;
    }

    // Require complete original immutable issuance evidence for PDF recovery
    final snap = order.issuanceSnapshot;
    final snapLines = snap?['line_items'];
    if (snap == null ||
        order.invoicedAt == null ||
        snapLines is! List ||
        snapLines.isEmpty ||
        snap['company_name'] == null ||
        snap['seller_gstin'] == null ||
        snap['seller_address'] == null ||
        snap['round_off_enabled'] == null ||
        snap['default_gst_rate_pct'] == null ||
        snap['customer_name'] == null) {
      throw Exception(
        'Supervised review required: original issuance snapshot is incomplete; cannot safely regenerate PDF without altering historical details.',
      );
    }

    final historicalCustomer = Customer(
      id: order.customerId,
      name: snap['customer_name'] as String,
      gstin: snap['customer_gstin'] as String?,
      address: snap['customer_address'] as String?,
    );
    final historicalSettings = AppSettings(
      id: appSettings.id,
      companyName: snap['company_name'] as String,
      sellerGstin: snap['seller_gstin'] as String,
      sellerAddress: snap['seller_address'] as String,
      roundOffEnabled: snap['round_off_enabled'] as bool,
      invoiceTerms: (snap['invoice_terms'] as String?) ?? '',
      defaultGstRatePct: (snap['default_gst_rate_pct'] as num).toDouble(),
    );

    final historicalLineItems = <OrderLineItem>[];
    final historicalVariantsById = <String, Variant>{};
    for (final raw in snapLines) {
      final m = raw as Map<String, dynamic>;
      final vid = m['variant_id'] as String;
      historicalLineItems.add(OrderLineItem(
        id: m['id'] as String,
        orderId: order.id,
        variantId: vid,
        qty: (m['qty'] as num).toInt(),
        mrpSnapshot: (m['mrp_snapshot'] as num).toDouble(),
        stdDiscountRateSnapshot: (m['std_discount_rate_snapshot'] as num).toDouble(),
        additionalDiscountRate: (m['additional_discount_rate'] as num?)?.toDouble() ?? 0.0,
        variantName: m['variant_name'] as String?,
        brandName: m['brand_name'] as String?,
        hsnCode: m['hsn_code'] as String?,
        gstRatePct: (m['gst_rate_pct'] as num).toDouble(),
      ));
      historicalVariantsById[vid] = Variant(
        id: vid,
        seriesId: '',
        name: (m['variant_name'] as String?) ?? '',
        mrp: (m['mrp_snapshot'] as num).toDouble(),
        hsnCode: m['hsn_code'] as String?,
        tallyUnit: (m['tally_unit'] as String?) ?? 'Nos',
        gstRatePct: (m['gst_rate_pct'] as num).toDouble(),
        createdAt: order.invoicedAt!,
      );
    }

    final historicalOrder = Order(
      id: order.id,
      customerId: order.customerId,
      employeeId: order.employeeId,
      status: order.status,
      orderDiscountPct: (snap['order_discount_pct'] as num?)?.toDouble() ?? order.orderDiscountPct,
      tallyVoucherNumber: order.tallyVoucherNumber,
      tallyVoucherGuid: order.tallyVoucherGuid,
      tallyMasterId: order.tallyMasterId,
      tallySyncStatus: order.tallySyncStatus,
      issuanceAttemptId: order.issuanceAttemptId,
      issuanceSnapshot: snap,
      invoicedAt: order.invoicedAt,
      createdAt: order.createdAt,
      updatedAt: order.updatedAt,
      customerName: historicalCustomer.name,
      lineItems: historicalLineItems,
    );

    await _buildUploadAndFinalizePdf(
      order: historicalOrder,
      invoiceNumber: order.tallyVoucherNumber!,
      customer: historicalCustomer,
      variantsById: historicalVariantsById,
      appSettings: historicalSettings,
      attemptId: order.issuanceAttemptId,
      invoiceDate: order.invoicedAt,
    );
  }

  Future<void> _buildUploadAndFinalizePdf({
    required Order order,
    required String invoiceNumber,
    required Customer customer,
    required Map<String, Variant> variantsById,
    required AppSettings appSettings,
    String? attemptId,
    DateTime? invoiceDate,
  }) async {
    // 5. Generate single PDF stamped with Tally's Voucher Number and upload to Storage
    final pdfBytes = await TallyInvoicePdf.build(
      invoiceNumber: invoiceNumber,
      order: order,
      customer: customer,
      lineItems: order.lineItems,
      variantsById: variantsById,
      settings: appSettings,
      invoiceDate: invoiceDate,
    );

    final attemptTag = attemptId ?? 'recovery';
    final storagePath = 'invoices/${order.id}_tally_${attemptTag}_${DateTime.now().millisecondsSinceEpoch}.pdf';
    await supabase.storage.from(AppConfig.bucketInvoices).uploadBinary(
          storagePath,
          pdfBytes,
          fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
        );

    // 6. Finalize line totals & INVOICED status atomically in Supabase
    final orderDiscPct = order.orderDiscountPct ?? 0.0;
    final lineTotals = order.lineItems.map((item) {
      final effectiveUnit = item.computedUnitPrice * (1 - orderDiscPct / 100);
      return {
        'id': item.id,
        'effective_unit_price': effectiveUnit,
        'line_total': double.parse((effectiveUnit * item.qty).toStringAsFixed(2)),
      };
    }).toList();

    if (attemptId != null) {
      await supabase.rpc('finalize_tally_invoice', params: {
        'p_order_id': order.id,
        'p_invoice_pdf_url': storagePath,
        'p_line_totals': lineTotals,
        'p_attempt_id': attemptId,
      });
    } else {
      await supabase.rpc('finalize_legacy_tally_invoice_pdf', params: {
        'p_order_id': order.id,
        'p_invoice_pdf_url': storagePath,
        'p_line_totals': lineTotals,
      });
    }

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
    final tallyAsync = ref.watch(tallyConfigProvider);
    final settingsAsync = ref.watch(appSettingsProvider);
    final capability = TallyCapabilityPolicy.evaluate(
      tallyAsync: tallyAsync,
      settingsAsync: settingsAsync,
    );
    final tallyConfig = capability.tallyConfig;
    final isTallyMode = capability.issuerMode == TallyIssuerMode.tally;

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
                      if (capability.hasError)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  capability.blockedReason ?? 'Configuration error.',
                                  style: const TextStyle(color: AppTheme.errorRed, fontSize: 12),
                                ),
                              ),
                              TextButton(
                                onPressed: () {
                                  ref.invalidate(tallyConfigProvider);
                                  ref.invalidate(appSettingsProvider);
                                },
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      if (order.tallySyncStatus == 'UNCERTAIN' || order.tallySyncStatus == 'RESERVING')
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEE2E2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.warning_amber_rounded, color: AppTheme.errorRed, size: 18),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Check Tally before retrying: previous voucher outcome is uncertain.',
                                  style: TextStyle(color: AppTheme.errorRed, fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Builder(
                        builder: (context) {
                          final needsPdfRecovery = order.tallySyncStatus == 'POSTED' &&
                              (order.tallyVoucherNumber?.isNotEmpty ?? false) &&
                              (order.status != 'INVOICED' || (order.invoicePdfUrl?.isEmpty ?? true));
                          final requireChit = capability.appSettings?.requireChitBeforeInvoice ?? true;
                          final isEligible = order.lineItems.isNotEmpty &&
                              order.status != 'INVOICED' &&
                              order.status != 'SENT_TO_CUSTOMER' &&
                              order.status != 'DRAFT' &&
                              order.tallySyncStatus != 'POSTED' &&
                              order.tallySyncStatus != 'UNCERTAIN' &&
                              order.tallySyncStatus != 'RESERVING' &&
                              !(requireChit && order.status == 'SUBMITTED');
                          final canClick = !_generating &&
                              (needsPdfRecovery
                                  ? capability.appSettings != null
                                  : (capability.canIssueInvoice && isEligible));
                          final buttonLabel = capability.isLoading
                              ? 'Loading Configuration...'
                              : capability.hasError
                                  ? 'Configuration Unavailable'
                                  : needsPdfRecovery
                                      ? 'Complete PDF & Finalize Invoice'
                                      : _generating
                                          ? (isTallyMode ? 'Posting to Tally...' : 'Generating Invoice...')
                                          : (isTallyMode
                                              ? 'Post to Tally & Finalize Invoice'
                                              : 'Generate & Print Invoice');
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (needsPdfRecovery)
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: AppTheme.accentTint,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    'Tally voucher ${order.tallyVoucherNumber} is already posted. Complete PDF upload and finalize without reposting.',
                                    style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 12, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              AppPrimaryButton(
                                label: buttonLabel,
                                icon: isTallyMode ? Icons.sync_alt_rounded : Icons.receipt_long_outlined,
                                width: double.infinity,
                                height: 48,
                                isLoading: _generating,
                                onPressed: canClick ? () => _generate(order, capability) : null,
                              ),
                            ],
                          );
                        },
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
