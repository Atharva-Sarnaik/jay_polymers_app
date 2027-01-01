import '../../../core/supabase/pages.dart';
import '../../../core/tally/stock_auto_match.dart';
import '../../../core/tally/tally_gateway.dart';
import '../../../shared/widgets/invoice_details_dialog.dart';
// ─────────────────────────────────────────────────────────────
// generate_invoice_screen.dart — Accountant: generate GST invoice
// ─────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';
import '../../../core/supabase/billing_commands.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';

import '../../../core/config/app_settings_provider.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_capability.dart';

import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../admin/screens/tally_settings_screen.dart';
import 'order_detail_screen.dart';

/// Lightweight read-only check of Tally master mappings for this order.
final invoiceTallyMappingCheckProvider = FutureProvider.autoDispose
    .family<({bool dealerMapped, List<String> unmappedItems}), String>((
      ref,
      orderId,
    ) async {
      final data = await supabase
          .from('orders')
          .select('''
            customers(tally_ledger_name),
            order_line_items(variants(name, tally_stock_item_name))
          ''')
          .eq('id', orderId)
          .maybeSingle();
      if (data == null) {
        return (dealerMapped: true, unmappedItems: const <String>[]);
      }
      final cust = data['customers'] as Map<String, dynamic>?;
      final ledger = (cust?['tally_ledger_name'] as String? ?? '').trim();
      final items = (data['order_line_items'] as List<dynamic>? ?? const []);
      final unmapped = <String>[];
      for (final raw in items) {
        final line = raw as Map<String, dynamic>;
        final v = line['variants'] as Map<String, dynamic>?;
        final name = (v?['name'] as String? ?? 'Unknown item').trim();
        final stock = (v?['tally_stock_item_name'] as String? ?? '').trim();
        if (stock.isEmpty && !unmapped.contains(name)) {
          unmapped.add(name);
        }
      }
      return (dealerMapped: ledger.isNotEmpty, unmappedItems: unmapped);
    });

class GenerateInvoiceScreen extends ConsumerStatefulWidget {
  final String orderId;
  const GenerateInvoiceScreen({super.key, required this.orderId});

  @override
  ConsumerState<GenerateInvoiceScreen> createState() =>
      _GenerateInvoiceScreenState();
}

class _GenerateInvoiceScreenState extends ConsumerState<GenerateInvoiceScreen> {
  Map<String,String> _printDetails = {};
  @override
  void didUpdateWidget(covariant GenerateInvoiceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if(oldWidget.orderId!=widget.orderId) _printDetails={};
  }

  bool _generating = false;
  final _currencyFmt = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );

  bool _matching = false;
  Future<void> _matchOrder(Order order, TallyConfig cfg) async {
    if (_matching || _generating) return;
    setState(() => _matching = true);
    var message = '';
    var currentItem = '';
    try {
      final rows = await allRows(supabase.from('variants').select()
          .eq('is_active', true));
      final items = await TallyGateway.forConfig(cfg).fetchStockItems(cfg.companyName);
      final ids = order.lineItems.map((line) => line.variantId).toSet();
      // Check duplicates across the full catalog before restricting writes.
      final links = planStockLinks(rows.map(Variant.fromJson).toList(), items)
          .where((link) => ids.contains(link['id'])).toList();
      if (!mounted || widget.orderId != order.id) return;
      final saved = await saveStockLinks(links, (batch) async {
        if (!mounted || widget.orderId != order.id) throw StateError('Order changed');
        currentItem = batch.length == 1 ? batch.single['item'] as String : '';
        return await supabase.rpc('match_tally_stock_batch', params: {
          'p_matches': batch,
          'p_expected_config_version': cfg.configVersion,
          'p_expected_company_name': cfg.companyName,
        });
      }, (_) {});
      message = 'Saved $saved exact links. Review any remaining items in Tally Sync.';
    } catch (error) {
      message = '$currentItem ${stockMatchError(error)}'.trim();
    } finally {
      if (mounted) {
        setState(() => _matching = false);
        if (widget.orderId == order.id) {
          ref.invalidate(invoiceTallyMappingCheckProvider(order.id));
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(message), duration: const Duration(seconds: 12),
          ));
        }
      }
    }
  }

  Future<void> _generate(Order order, TallyCapabilityState capability) async {
    if (_generating) return;
    setState(() => _generating = true);
    var recovery = 'Invoice issued. Reprint from the order without issuing again.';
    try {
      final bytes = await BillingCommands.issue(order,capability,details:_printDetails);
      if (!mounted) return;
      if (bytes == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Voucher matches the original invoice.')));
        return;
      }
      if (mounted) await Printing.layoutPdf(onLayout: (_) async => bytes);
      if (mounted) context.go(BillingPaths.of(context).queue);
    } catch (e) {
      if (e is BillingFailure) recovery = e.recovery;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$recovery Order ${order.id}'),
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
            'Could not load the order. Refresh the queue.',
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
                          context.go(BillingPaths.of(context).queue);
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
                                          if (item.stockNotice == 'SHORT')
                                            const Text(
                                              '⚠ Stock short at order time',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.errorRed,
                                              ),
                                            )
                                          else if (item.stockNotice == 'UNKNOWN')
                                            const Text(
                                              'Stock unverified at order time',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                                color: AppTheme.warningOrange,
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
                      if (order.invoiceStage == null && order.tallySyncStatus != 'POSTED')
                        OutlinedButton.icon(
                          icon: const Icon(Icons.local_shipping_outlined),
                          label: Text(_printDetails.isEmpty
                            ? (isTallyMode ? 'Delivery & references (automatic balance)'
                                : 'Delivery, references & balance (optional)')
                            : 'Edit invoice details (${_printDetails.length})'),
                          onPressed: _generating ? null : () async {
                            final result = await invoiceDetailsDialog(context, _printDetails, automatic: isTallyMode);
                            if (mounted && result!=null && order.id==widget.orderId) {
                              setState(()=>_printDetails=result);
                            }
                          },
                        ),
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
                          final isAdmin = ref.watch(roleProvider) == AppRole.admin;
                          final settings = capability.appSettings;
                          final missing = <String>[];
                          var hasMissingItems = false;
                          var checkingLinks = false;
                          final showPreflight =
                              order.invoiceStage == null &&
                              order.tallySyncStatus != 'POSTED' &&
                              order.status != 'INVOICED' &&
                              order.status != 'SENT_TO_CUSTOMER';
                          final requireChit =
                              settings?.requireChitBeforeInvoice ?? true;
                          if (showPreflight) {
                            if (settings != null && settings.id.isNotEmpty) {
                              if (settings.companyName.trim().isEmpty) {
                                missing.add('Company Name is missing (Business Settings).');
                              }
                              if (settings.sellerGstin.trim().isEmpty) {
                                missing.add('Seller GSTIN is missing (Business Settings).');
                              }
                              if (settings.sellerAddress.trim().isEmpty) {
                                missing.add('Seller Address is missing (Business Settings).');
                              }
                            }
                            if (requireChit &&
                                (order.chitPdfUrl == null ||
                                    order.chitPdfUrl!.trim().isEmpty)) {
                              missing.add('Warehouse chit must be generated before invoicing.');
                            }
                            if (isTallyMode && tallyConfig != null) {
                              if (tallyConfig.workerModeEnabled ||
                                  tallyConfig.directClientTallyDisabled) {
                                missing.add('Direct Tally posting is disabled in Tally Settings.');
                              }
                              if (tallyConfig.salesVoucherType.trim().isEmpty ||
                                  tallyConfig.salesLedgerName.trim().isEmpty ||
                                  tallyConfig.companyName.trim().isEmpty) {
                                missing.add('Tally Company, Sales Voucher Type, or Sales Ledger is blank (Tally Settings).');
                              }
                              final check = ref.watch(invoiceTallyMappingCheckProvider(order.id));
                              checkingLinks = check.isLoading || check.hasError;
                              if (check.hasError) {
                                missing.add('Could not verify Tally links. Refresh before posting.');
                              }
                              final mapCheck = check.valueOrNull;
                              if (mapCheck != null) {
                                if (!mapCheck.dealerMapped) {
                                  missing.add(
                                    'Dealer "${order.customerName ?? ''}" has no Tally Ledger Name mapped (Tally Sync).',
                                  );
                                }
                                if (mapCheck.unmappedItems.isNotEmpty) {
                                  hasMissingItems = true;
                                  final preview = mapCheck.unmappedItems.take(5).join(', ');
                                  final extra = mapCheck.unmappedItems.length > 5
                                      ? ' (+${mapCheck.unmappedItems.length - 5} more)'
                                      : '';
                                  missing.add(
                                    'Unmapped Tally stock item(s): $preview$extra (Tally Sync).',
                                  );
                                }
                              }
                            }
                          }
                          final needsPdfRecovery =
                              order.invoiceStage == 'PDF_PENDING';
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
                              !_generating && !_matching && !checkingLinks && !hasMissingItems &&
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
                              if (missing.isNotEmpty)
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: AppTheme.statusPendingBg,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: AppTheme.warningOrange.withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Row(
                                        children: [
                                          Icon(
                                            Icons.checklist_rounded,
                                            color: AppTheme.warningOrange,
                                            size: 18,
                                          ),
                                          SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Complete these before generating invoice:',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.textPrimary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      for (final m in missing)
                                        Padding(
                                          padding: const EdgeInsets.only(bottom: 3),
                                          child: Text(
                                            '• $m',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: AppTheme.textPrimary,
                                            ),
                                          ),
                                        ),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 8,
                                        children: [
                                          TextButton(
                                            onPressed: () async {
                                              await context.push(
                                                isAdmin
                                                    ? AppRoutes.adminSettings
                                                    : AppRoutes.accountantSettings,
                                              );
                                              if (mounted) {
                                                ref.invalidate(appSettingsProvider);
                                                ref.invalidate(invoiceTallyMappingCheckProvider(order.id));
                                              }
                                            },
                                            child: const Text('Business Settings'),
                                          ),
                                          if (isTallyMode) ...[
                                            if (hasMissingItems && tallyConfig != null && capability.canMatchMasters)
                                              TextButton(
                                                onPressed: _matching || checkingLinks || _generating
                                                    ? null : () => _matchOrder(order, tallyConfig),
                                                child: Text(_matching ? 'Matching…' : 'Match this order'),
                                              ),
                                            TextButton(
                                              onPressed: () async {
                                                await context.push(
                                                  isAdmin
                                                      ? AppRoutes.adminTallySettings
                                                      : AppRoutes.accountantTallySettings,
                                                );
                                                if (mounted) {
                                                  ref.invalidate(tallyConfigProvider);
                                                  ref.invalidate(invoiceTallyMappingCheckProvider(order.id));
                                                }
                                              },
                                              child: const Text('Tally Settings'),
                                            ),
                                            TextButton(
                                              onPressed: () async {
                                                await context.push(
                                                  isAdmin
                                                      ? AppRoutes.adminTallySync
                                                      : AppRoutes.accountantTallySync,
                                                );
                                                if (mounted) {
                                                  ref.invalidate(invoiceTallyMappingCheckProvider(order.id));
                                                }
                                              },
                                              child: const Text('Tally Sync'),
                                            ),
                                          ],
                                          TextButton.icon(
                                            onPressed: () {
                                              ref.invalidate(appSettingsProvider);
                                              ref.invalidate(tallyConfigProvider);
                                              ref.invalidate(invoiceTallyMappingCheckProvider(order.id));
                                            },
                                            icon: const Icon(Icons.refresh_rounded, size: 15),
                                            label: const Text('Refresh'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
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
