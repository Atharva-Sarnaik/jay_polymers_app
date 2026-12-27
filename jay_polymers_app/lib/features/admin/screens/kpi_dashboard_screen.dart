import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_payment_sync.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/app_card.dart';
import 'tally_settings_screen.dart';

class KpiSummary {
  final int pendingOrders;
  final int invoicedOrders;
  final int unpaidInvoices;
  final int activeCustomers;
  final int pendingApprovals;
  final double totalInvoicedRevenue;

  const KpiSummary({
    required this.pendingOrders,
    required this.invoicedOrders,
    required this.unpaidInvoices,
    required this.activeCustomers,
    required this.pendingApprovals,
    required this.totalInvoicedRevenue,
  });
}

final kpiSummaryProvider = FutureProvider.autoDispose<KpiSummary>((ref) async {
  final ordersRes = await supabase
      .from('orders')
      .select('id, status, payment_status, order_discount_pct, order_line_items(qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate)');

  final customersRes = await supabase.from('customers').select('id, is_active');
  final profilesRes = await supabase.from('profiles').select('id, is_active');

  int pendingOrders = 0;
  int invoicedOrders = 0;
  int unpaidInvoices = 0;
  double totalRevenue = 0;

  for (final o in (ordersRes as List)) {
    final status = o['status'] as String? ?? '';
    final paymentStatus = o['payment_status'] as String? ?? 'UNPAID';

    if (status == 'SUBMITTED' || status == 'CHIT_GENERATED' || status == 'DISCOUNTED') {
      pendingOrders++;
    } else if (status == 'INVOICED' || status == 'SENT_TO_CUSTOMER') {
      invoicedOrders++;
      if (paymentStatus != 'PAID') unpaidInvoices++;

      final items = (o['order_line_items'] as List? ?? []);
      double subtotal = 0;
      for (final item in items) {
        final mrp = (item['mrp_snapshot'] as num).toDouble();
        final stdDisc = (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0;
        final addlDisc = (item['additional_discount_rate'] as num?)?.toDouble() ?? 0;
        final qty = (item['qty'] as int?) ?? 0;
        subtotal += mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100) * qty;
      }
      final orderDisc = (o['order_discount_pct'] as num?)?.toDouble() ?? 0;
      final taxable = subtotal * (1 - orderDisc / 100);
      totalRevenue += taxable * 1.18; // Incl. 18% GST
    }
  }

  final customers = customersRes as List;
  final profiles = profilesRes as List;
  final activeCustomers = customers.where((c) => c['is_active'] == true).length;
  final pendingApprovals =
      customers.where((c) => c['is_active'] == false).length +
      profiles.where((p) => p['is_active'] == false).length;

  return KpiSummary(
    pendingOrders: pendingOrders,
    invoicedOrders: invoicedOrders,
    unpaidInvoices: unpaidInvoices,
    activeCustomers: activeCustomers,
    pendingApprovals: pendingApprovals,
    totalInvoicedRevenue: totalRevenue,
  );
});

class KpiDashboardScreen extends ConsumerWidget {
  const KpiDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kpiAsync = ref.watch(kpiSummaryProvider);
    final company = ref.watch(tallyConfigProvider).valueOrNull?.companyName;
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Operations Overview',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Live order pipeline, revenue, and approval metrics',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                    if (company != null) Text('Tally · $company'),
                  ],
                )),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.payments_outlined),
                      tooltip: 'Sync Payments from Tally',
                      onPressed: () async {
                        final cfg = await ref.read(tallyConfigProvider.future);
                        if (cfg == null || !cfg.isEnabled) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Enable Tally Mode in Tally Settings first.')),
                            );
                          }
                          return;
                        }
                        try {
                          final res = await TallyPaymentSyncService.syncPayments(cfg);
                          ref.invalidate(kpiSummaryProvider);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Synced Tally Payments (${res.checkedCount} checked: ${res.markedPaid} Paid, ${res.markedPartial} Partial)',
                                ),
                                backgroundColor: AppTheme.statusSuccess,
                              ),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Sync failed: $e'), backgroundColor: AppTheme.errorRed),
                            );
                          }
                        }
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.refresh_rounded),
                      tooltip: 'Refresh KPIs',
                      onPressed: () => ref.invalidate(kpiSummaryProvider),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: kpiAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error loading KPIs: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (kpi) => SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: [
                    _KpiTile(
                      title: 'Pending Orders',
                      value: '${kpi.pendingOrders}',
                      subtitle: 'Awaiting chit, discount, or invoice',
                      icon: Icons.pending_actions_rounded,
                      color: AppTheme.statusPending,
                    ),
                    _KpiTile(
                      title: 'Invoiced Revenue',
                      value: currencyFmt.format(kpi.totalInvoicedRevenue),
                      subtitle: '${kpi.invoicedOrders} invoiced orders (incl. GST)',
                      icon: Icons.currency_rupee_rounded,
                      color: AppTheme.accentPrimary,
                    ),
                    _KpiTile(
                      title: 'Unpaid Invoices',
                      value: '${kpi.unpaidInvoices}',
                      subtitle: 'Unpaid or partial payment',
                      icon: Icons.receipt_long_outlined,
                      color: AppTheme.errorRed,
                    ),
                    _KpiTile(
                      title: 'Active Customers',
                      value: '${kpi.activeCustomers}',
                      subtitle: '${kpi.pendingApprovals} pending account approvals',
                      icon: Icons.people_outline_rounded,
                      color: AppTheme.statusSuccess,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiTile extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;

  const _KpiTile({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 260,
      child: AppCard(
        statusColor: color,
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textSecondary)),
                Icon(icon, size: 20, color: color),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              value,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: color),
            ),
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          ],
        ),
      ),
    );
  }
}
