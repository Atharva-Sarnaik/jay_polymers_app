// ─────────────────────────────────────────────────────────────
// generate_invoice_screen.dart — Accountant: generate GST invoice
// ─────────────────────────────────────────────────────────────
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';

import '../../../core/config/app_settings_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/storage_service.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_capability.dart';

import '../../../core/tally/tally_gateway.dart';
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
  ConsumerState<GenerateInvoiceScreen> createState() =>
      _GenerateInvoiceScreenState();
}

class _GenerateInvoiceScreenState extends ConsumerState<GenerateInvoiceScreen> {
  bool _generating = false;
  final _currencyFmt = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );

  Future<void> _generate(Order order, TallyCapabilityState capability) async {
    if (_generating) return;
    setState(() => _generating = true);
    try {
      Future<Map<String, dynamic>> reserve() async => Map<String, dynamic>.from(
        await supabase.rpc(
              'issue_invoice',
              params: {
                'p_order': order.id,
                'p_revision': order.currentPriceRevision,
                'p_mode': capability.issuerMode.name.toUpperCase(),
                'p_version': capability.configVersion,
              },
            )
            as Map,
      );
      var job = await reserve();
      final snap = job['snapshot'] as Map<String, dynamic>;
      final frozen = Order.fromJson(snap['order']);
      final customer = Customer.fromJson(snap['customer']);
      final settings = AppSettings.fromJson(snap['settings']);
      final variants = <String, Variant>{
        for (final l in snap['order']['order_line_items'])
          l['variant_id'] as String: Variant.fromJson(l['variants']),
      };
      final tally = job['issuer'] == 'TALLY';
      if (tally && job['state'] != 'PDF_PENDING') {
        final cfg = capability.tallyConfig;
        if (cfg == null ||
            cfg.configVersion != job['config_version'] ||
            cfg.companyName != job['company']) {
          throw StateError(
            'Original Tally configuration required for verification.',
          );
        }
        final gateway = TallyGateway.forConfig(cfg);
        if (gateway is! DirectTallyGateway) {
          throw StateError('Tally posting route unavailable.');
        }
        if (job['state'] == 'CLAIMED') {
          final token = job['token'];
          if (token == null) {
            throw StateError(
              'Another invoice claim is active. Check again in two minutes.',
            );
          }
          var crossed = false;
          final result = await gateway.postSalesVoucher(
            config: cfg,
            order: frozen,
            customer: customer,
            lineItems: frozen.lineItems,
            variantsById: variants,
            sellerGstin: settings.sellerGstin,
            authorizeSend: () async {
              await supabase.rpc(
                'invoice_event',
                params: {
                  'p_order': order.id,
                  'p_action': 'SEND',
                  'p_token': token,
                },
              );
              crossed = true;
            },
          );
          if (!crossed) {
            throw StateError(
              result.error ?? 'Could not authorize the voucher.',
            );
          }
        }
        Map<String, dynamic> evidence;
        try {
          evidence = await gateway.readInvoice(cfg.companyName, frozen);
        } catch (e) {
          evidence = {'error': e.toString()};
        }
        final stage = await supabase.rpc(
          'invoice_event',
          params: {
            'p_order': order.id,
            'p_action': 'READBACK',
            'p_data': evidence,
          },
        );
        if (stage == 'REVIEW') {
          throw StateError(
            'Accounting review required. Check the original voucher in Tally. No resend allowed.',
          );
        }
        if (stage == 'READY') {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Voucher matches the original invoice.'),
              ),
            );
          }
          return;
        }
        job = await reserve();
      }
      if (job['state'] == 'PDF_PENDING') {
        final bytes = await TallyInvoicePdf.build(
          invoiceNumber: job['number'],
          order: frozen,
          customer: customer,
          lineItems: frozen.lineItems,
          variantsById: variants,
          settings: settings,
          invoiceDate: frozen.invoicedAt,
          standalone: !tally,
        );
        final response = await supabase.functions.invoke(
          'generate-invoice',
          body: {
            'order_id': order.id,
            'revision': order.currentPriceRevision,
            'job_id': job['id'],
            'document': base64Encode(bytes),
          },
        );
        if (response.status != 200) {
          throw StateError('PDF pending. Retry publication.');
        }
      } else if (job['state'] != 'READY') {
        throw StateError('Invoice pending.');
      }
      final bytes = await StorageService.downloadOrderInvoiceBytes(order.id);
      if (mounted) await Printing.layoutPdf(onLayout: (_) async => bytes);
      if (mounted) context.go(AppRoutes.accountantQueue);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    } finally {
      if (mounted) {
        ref.invalidate(orderDetailProvider(widget.orderId));
        setState(() => _generating = false);
      }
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
        loading: () => const Center(
          child: CircularProgressIndicator(color: AppTheme.accentPrimary),
        ),
        error: (e, _) => Center(
          child: Text(
            'Error: $e',
            style: const TextStyle(color: AppTheme.errorRed),
          ),
        ),
        data: (order) {
          if (order == null) {
            return const Center(child: Text('Order not found'));
          }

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
          if (order.taxablePaise != null) taxable = order.taxablePaise! / 100;
          final cgst = (order.cgstPaise ?? 0) / 100;
          final sgst = (order.sgstPaise ?? 0) / 100;
          final total = order.payablePaise != null
              ? order.payablePaise! / 100
              : taxable + totalTax;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 24, 12),
                decoration: const BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  border: Border(
                    bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5),
                  ),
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
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                          if (isTallyMode)
                            Text(
                              'Tally · ${tallyConfig!.companyName}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondary,
                              ),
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
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Invoice Summary Breakdown',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 12),
                            ...lineItems.map(
                              (item) => Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.variantName ?? '',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 13,
                                              color: AppTheme.textPrimary,
                                            ),
                                          ),
                                          Text(
                                            '${item.qty} × ${_currencyFmt.format(item.computedUnitPrice)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppTheme.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      _currencyFmt.format(
                                        item.computedLineTotal,
                                      ),
                                      style: const TextStyle(
                                        color: AppTheme.textPrimary,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Divider(
                                height: 1,
                                color: AppTheme.cardBorder,
                              ),
                            ),
                            _summaryRow(
                              'Subtotal',
                              _currencyFmt.format(subtotal),
                            ),
                            if (orderDisc > 0)
                              _summaryRow(
                                'Order Discount (${orderDisc.toStringAsFixed(1)}%)',
                                '- ${_currencyFmt.format(subtotal * orderDisc / 100)}',
                                isDiscount: true,
                              ),
                            _summaryRow(
                              'Taxable Value',
                              _currencyFmt.format(taxable),
                            ),
                            if ((order.igstPaise ?? 0) > 0)
                              _summaryRow(
                                'IGST',
                                _currencyFmt.format(order.igstPaise! / 100),
                              ),
                            _summaryRow(
                              'CGST (by item slab)',
                              _currencyFmt.format(cgst),
                            ),
                            _summaryRow(
                              'SGST (by item slab)',
                              _currencyFmt.format(sgst),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Divider(
                                height: 1,
                                color: AppTheme.cardBorder,
                              ),
                            ),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                const Text(
                                  'TOTAL PAYABLE',
                                  style: TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                Text(
                                  _currencyFmt.format(total),
                                  style: const TextStyle(
                                    color: AppTheme.accentPrimary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 20,
                                  ),
                                ),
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
                          border: Border.all(
                            color: AppTheme.accentPrimary.withValues(
                              alpha: 0.2,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.info_outline_rounded,
                              color: AppTheme.accentPrimary,
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                isTallyMode
                                    ? 'Single-Invoice Tally Mode: Posting creates 1 official Sales Voucher in TallyPrime (${tallyConfig!.companyName}) and syncs its invoice number & PDF here.'
                                    : 'Generating this invoice locks all item discounts and creates an official PDF invoice number.',
                                style: const TextStyle(
                                  color: AppTheme.accentPrimary,
                                  fontSize: 12,
                                ),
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
                                  capability.blockedReason ??
                                      'Configuration error.',
                                  style: const TextStyle(
                                    color: AppTheme.errorRed,
                                    fontSize: 12,
                                  ),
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
                      if (order.invoiceStage == null &&
                          order.tallySyncStatus == 'POSTED')
                        const Text(
                          'Legacy invoice requires accounting review. Do not repost.',
                        ),
                      if (order.tallySyncStatus == 'UNCERTAIN')
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEE2E2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                color: AppTheme.errorRed,
                                size: 18,
                              ),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Check Tally before retrying: previous voucher outcome is uncertain.',
                                  style: TextStyle(
                                    color: AppTheme.errorRed,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Builder(
                        builder: (context) {
                          final needsPdfRecovery =
                              order.invoiceStage == 'PDF_PENDING';
                          final requireChit =
                              capability
                                  .appSettings
                                  ?.requireChitBeforeInvoice ??
                              true;
                          final isEligible =
                              order.lineItems.isNotEmpty &&
                              order.status != 'INVOICED' &&
                              order.status != 'SENT_TO_CUSTOMER' &&
                              order.status != 'DRAFT' &&
                              order.tallySyncStatus != 'POSTED' &&
                              order.tallySyncStatus != 'UNCERTAIN' &&
                              order.tallySyncStatus != 'RESERVING' &&
                              !(requireChit && order.status == 'SUBMITTED');
                          final canResume =
                              order.invoiceStage != null &&
                              (order.invoiceStage != 'READY' ||
                                  order.tallySyncStatus == 'POSTED');
                          final canClick =
                              !_generating &&
                              (needsPdfRecovery ||
                                  (capability.canIssueInvoice &&
                                      (isEligible || canResume)));
                          final buttonLabel = switch (order.invoiceStage) {
                            'PDF_PENDING' => 'Complete PDF & Finalize Invoice',
                            'REVIEW' ||
                            'RECONCILE' ||
                            'READY' => 'Verify original voucher',
                            'CLAIMED' => 'Check invoice status',
                            _ when capability.isLoading =>
                              'Loading Configuration...',
                            _ when capability.hasError =>
                              'Configuration Unavailable',
                            _ when isTallyMode =>
                              'Post to Tally & Finalize Invoice',
                            _ => 'Generate & Print Invoice',
                          };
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
                                    'Invoice ${order.invoiceNumber} confirmed, PDF pending.',
                                    style: const TextStyle(
                                      color: AppTheme.accentPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              AppPrimaryButton(
                                label: buttonLabel,
                                icon: isTallyMode
                                    ? Icons.sync_alt_rounded
                                    : Icons.receipt_long_outlined,
                                width: double.infinity,
                                height: 48,
                                isLoading: _generating,
                                onPressed: canClick
                                    ? () => _generate(order, capability)
                                    : null,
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
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: isDiscount
                  ? AppTheme.accentPrimary
                  : AppTheme.textSecondary,
            ),
          ),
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
