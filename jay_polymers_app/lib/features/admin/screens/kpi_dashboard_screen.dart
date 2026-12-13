import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_payment_sync.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/status_badge.dart';
import 'tally_settings_screen.dart';

class RecentOrderPreview {
  final String id;
  final String customerName;
  final String status;
  final String paymentStatus;
  final int itemCount;
  final double amount;
  final DateTime createdAt;

  const RecentOrderPreview({
    required this.id,
    required this.customerName,
    required this.status,
    required this.paymentStatus,
    required this.itemCount,
    required this.amount,
    required this.createdAt,
  });
}

class KpiSummary {
  final int pendingOrders;
  final int submittedCount;
  final int chitCount;
  final int discountedCount;
  final int invoicedOrders;
  final int unpaidInvoices;
  final int activeCustomers;
  final int pendingApprovals;
  final double totalInvoicedRevenue;
  final List<RecentOrderPreview> recentOrders;

  const KpiSummary({
    required this.pendingOrders,
    required this.submittedCount,
    required this.chitCount,
    required this.discountedCount,
    required this.invoicedOrders,
    required this.unpaidInvoices,
    required this.activeCustomers,
    required this.pendingApprovals,
    required this.totalInvoicedRevenue,
    required this.recentOrders,
  });

  int get totalPipelineOrders => submittedCount + chitCount + discountedCount + invoicedOrders;
}

final kpiSummaryProvider = FutureProvider.autoDispose<KpiSummary>((ref) async {
  final ordersRes = await supabase
      .from('orders')
      .select(
        'id, status, payment_status, created_at, order_discount_pct, customers(name), order_line_items(qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate)',
      )
      .order('created_at', ascending: false);

  final customersRes = await supabase.from('customers').select('id, is_active');
  final profilesRes = await supabase.from('profiles').select('id, is_active');

  int submittedCount = 0;
  int chitCount = 0;
  int discountedCount = 0;
  int invoicedOrders = 0;
  int unpaidInvoices = 0;
  double totalRevenue = 0;
  final recentOrders = <RecentOrderPreview>[];

  for (final o in (ordersRes as List)) {
    final status = (o['status'] as String? ?? '').toUpperCase();
    final paymentStatus = (o['payment_status'] as String? ?? 'UNPAID').toUpperCase();
    final items = (o['order_line_items'] as List? ?? []);

    double subtotal = 0;
    int totalUnits = 0;
    for (final item in items) {
      final mrp = (item['mrp_snapshot'] as num).toDouble();
      final stdDisc = (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0;
      final addlDisc = (item['additional_discount_rate'] as num?)?.toDouble() ?? 0;
      final qty = (item['qty'] as int?) ?? 0;
      subtotal += mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100) * qty;
      totalUnits += qty;
    }
    final orderDisc = (o['order_discount_pct'] as num?)?.toDouble() ?? 0;
    final taxable = subtotal * (1 - orderDisc / 100);
    final approxInclGst = taxable * 1.18;

    if (status == 'SUBMITTED') {
      submittedCount++;
    } else if (status == 'CHIT_GENERATED') {
      chitCount++;
    } else if (status == 'DISCOUNTED') {
      discountedCount++;
    } else if (status == 'INVOICED' || status == 'SENT_TO_CUSTOMER') {
      invoicedOrders++;
      if (paymentStatus != 'PAID') unpaidInvoices++;
      totalRevenue += approxInclGst;
    }

    if (recentOrders.length < 6) {
      final custMap = o['customers'] as Map<String, dynamic>?;
      recentOrders.add(
        RecentOrderPreview(
          id: o['id'] as String,
          customerName: (custMap?['name'] as String?) ?? 'Walk-in / Direct',
          status: status,
          paymentStatus: paymentStatus,
          itemCount: totalUnits > 0 ? totalUnits : items.length,
          amount: approxInclGst,
          createdAt: DateTime.tryParse(o['created_at'] as String? ?? '') ?? DateTime.now(),
        ),
      );
    }
  }

  final pendingOrders = submittedCount + chitCount + discountedCount;
  final customers = customersRes as List;
  final profiles = profilesRes as List;
  final activeCustomers = customers.where((c) => c['is_active'] == true).length;
  final pendingApprovals =
      customers.where((c) => c['is_active'] == false).length +
      profiles.where((p) => p['is_active'] == false).length;

  return KpiSummary(
    pendingOrders: pendingOrders,
    submittedCount: submittedCount,
    chitCount: chitCount,
    discountedCount: discountedCount,
    invoicedOrders: invoicedOrders,
    unpaidInvoices: unpaidInvoices,
    activeCustomers: activeCustomers,
    pendingApprovals: pendingApprovals,
    totalInvoicedRevenue: totalRevenue,
    recentOrders: recentOrders,
  );
});

class KpiDashboardScreen extends ConsumerWidget {
  const KpiDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kpiAsync = ref.watch(kpiSummaryProvider);
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
    final dateFmt = DateFormat('dd MMM, hh:mm a');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Order Summary',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.4,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Live order pipeline, revenue, and approval metrics',
                        style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Row(
                  children: [
                    _ToolbarIconBtn(
                      icon: Icons.payments_outlined,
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
                    const SizedBox(width: 8),
                    _ToolbarIconBtn(
                      icon: Icons.refresh_rounded,
                      tooltip: 'Refresh Overview',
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
              data: (kpi) => LayoutBuilder(
                builder: (context, constraints) {
                  final pad = Responsive.pagePadding(context);
                  final wide = constraints.maxWidth >= 960;
                  final kpiCols = Responsive.gridColumns(
                    constraints.maxWidth,
                    mobile: 1,
                    tablet: 2,
                    desktop: 2,
                    wideDesktop: 2,
                  );

                  final kpiCardsSection = _buildKpiGridSection(
                    kpi: kpi,
                    cols: kpiCols,
                    currencyFmt: currencyFmt,
                  );

                  final updatesSection = _RecentUpdatesCard(
                    kpi: kpi,
                    dateFmt: dateFmt,
                  );

                  return SingleChildScrollView(
                    padding: pad,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (wide)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 7, child: kpiCardsSection),
                              const SizedBox(width: 16),
                              Expanded(flex: 5, child: updatesSection),
                            ],
                          )
                        else ...[
                          kpiCardsSection,
                          const SizedBox(height: 16),
                          updatesSection,
                        ],
                        const SizedBox(height: 16),
                        _RecentOrdersTableCard(
                          recentOrders: kpi.recentOrders,
                          currencyFmt: currencyFmt,
                          dateFmt: dateFmt,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiGridSection({
    required KpiSummary kpi,
    required int cols,
    required NumberFormat currencyFmt,
  }) {
    final tiles = [
      _DirectionKpiCard(
        title: 'Running orders',
        value: '${kpi.pendingOrders}',
        contextLabel: '${kpi.submittedCount} awaiting chit',
        icon: Icons.inventory_2_outlined,
        accent: AppTheme.accentSecondary,
      ),
      _DirectionKpiCard(
        title: 'Invoiced revenue',
        value: currencyFmt.format(kpi.totalInvoicedRevenue),
        contextLabel: '${kpi.invoicedOrders} billed orders',
        icon: Icons.currency_rupee_rounded,
        accent: AppTheme.accentPrimary,
      ),
      _DirectionKpiCard(
        title: 'Unpaid invoices',
        value: '${kpi.unpaidInvoices}',
        contextLabel: kpi.unpaidInvoices > 0 ? 'Requires follow-up' : 'All settled',
        icon: Icons.receipt_long_outlined,
        accent: AppTheme.statusPending,
      ),
      _DirectionKpiCard(
        title: 'Active customers',
        value: '${kpi.activeCustomers}',
        contextLabel: '${kpi.pendingApprovals} pending approvals',
        icon: Icons.storefront_outlined,
        accent: AppTheme.statusSuccess,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            const spacing = 12.0;
            final w = (constraints.maxWidth - spacing * (cols - 1)) / cols;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: tiles.map((t) => SizedBox(width: w, child: t)).toList(),
            );
          },
        ),
        const SizedBox(height: 12),
        _PipelineSummaryCard(kpi: kpi),
      ],
    );
  }
}

class _ToolbarIconBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _ToolbarIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: AppTheme.surfacePrimary,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: AppTheme.cardBorder, width: 1),
          ),
          child: Icon(icon, size: 18, color: AppTheme.textSecondary),
        ),
      ),
    );
  }
}

class _DirectionKpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String contextLabel;
  final IconData icon;
  final Color accent;

  const _DirectionKpiCard({
    required this.title,
    required this.value,
    required this.contextLabel,
    required this.icon,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 19, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  contextLabel,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: accent),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PipelineSummaryCard extends StatelessWidget {
  final KpiSummary kpi;
  const _PipelineSummaryCard({required this.kpi});

  @override
  Widget build(BuildContext context) {
    final stages = [
      ('New Orders', kpi.submittedCount, AppTheme.statusPending),
      ('Chit Ready', kpi.chitCount, AppTheme.statusInProgress),
      ('Discounted', kpi.discountedCount, const Color(0xFF7C3AED)),
      ('Invoiced', kpi.invoicedOrders, AppTheme.statusSuccess),
    ];

    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Order workflow summary',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
              ),
              Text(
                '${kpi.totalPipelineOrders} total orders',
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: AppTheme.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 460;
              if (compact) {
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: stages
                      .map(
                        (s) => SizedBox(
                          width: (constraints.maxWidth - 12) / 2,
                          child: _StageMetric(label: s.$1, count: s.$2, color: s.$3),
                        ),
                      )
                      .toList(),
                );
              }
              return Row(
                children: stages
                    .map(
                      (s) => Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: _StageMetric(label: s.$1, count: s.$2, color: s.$3),
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _StageMetric extends StatelessWidget {
  final String label;
  final int count;
  final Color color;

  const _StageMetric({required this.label, required this.count, required this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 3,
          width: double.infinity,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: AppTheme.textSecondary),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        Text(
          '$count',
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
        ),
      ],
    );
  }
}

class _RecentUpdatesCard extends StatelessWidget {
  final KpiSummary kpi;
  final DateFormat dateFmt;

  const _RecentUpdatesCard({required this.kpi, required this.dateFmt});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Recent updates',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
              ),
              if (kpi.pendingApprovals > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.statusPendingBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${kpi.pendingApprovals} Approvals',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.statusPending),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (kpi.recentOrders.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text('No recent order activity yet.', style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
            )
          else
            ...kpi.recentOrders.take(4).map((o) {
              final dotColor = AppTheme.statusColor(o.status);
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Order #${o.id.substring(0, 8).toUpperCase()} — ${o.customerName}',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${AppTheme.statusLabel(o.status)} · ${o.itemCount} pcs · ${dateFmt.format(o.createdAt.toLocal())}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _RecentOrdersTableCard extends StatelessWidget {
  final List<RecentOrderPreview> recentOrders;
  final NumberFormat currencyFmt;
  final DateFormat dateFmt;

  const _RecentOrdersTableCard({
    required this.recentOrders,
    required this.currencyFmt,
    required this.dateFmt,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Recent orders',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 12),
          if (recentOrders.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('Orders will appear here as they are placed.', style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 600) {
                  return Column(
                    children: recentOrders
                        .map(
                          (o) => Container(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            decoration: const BoxDecoration(
                              border: Border(top: BorderSide(color: AppTheme.dividerSubtle, width: 1)),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        o.customerName,
                                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '#${o.id.substring(0, 8).toUpperCase()} · ${o.itemCount} pcs',
                                        style: AppTheme.monoCodeSmall,
                                      ),
                                    ],
                                  ),
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      currencyFmt.format(o.amount),
                                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppTheme.textPrimary),
                                    ),
                                    const SizedBox(height: 4),
                                    StatusBadge(status: o.status),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                  );
                }
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: DataTable(
                      headingRowHeight: 38,
                      dataRowMinHeight: 46,
                      dataRowMaxHeight: 54,
                      horizontalMargin: 10,
                      columnSpacing: 22,
                      headingTextStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                      columns: const [
                        DataColumn(label: Text('Order ID')),
                        DataColumn(label: Text('Customer')),
                        DataColumn(label: Text('Units'), numeric: true),
                        DataColumn(label: Text('Est. Total'), numeric: true),
                        DataColumn(label: Text('Status')),
                        DataColumn(label: Text('Created')),
                      ],
                      rows: recentOrders
                          .map(
                            (o) => DataRow(
                              cells: [
                                DataCell(Text('#${o.id.substring(0, 8).toUpperCase()}', style: AppTheme.monoCodeSmall)),
                                DataCell(
                                  Text(
                                    o.customerName,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                                  ),
                                ),
                                DataCell(Text('${o.itemCount}', style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary))),
                                DataCell(Text(currencyFmt.format(o.amount), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary))),
                                DataCell(StatusBadge(status: o.status)),
                                DataCell(Text(dateFmt.format(o.createdAt.toLocal()), style: const TextStyle(fontSize: 12, color: AppTheme.textMuted))),
                              ],
                            ),
                          )
                          .toList(),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
