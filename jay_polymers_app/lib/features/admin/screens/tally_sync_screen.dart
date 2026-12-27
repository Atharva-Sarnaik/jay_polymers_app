import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_capability.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_payment_sync.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import 'tally_settings_screen.dart';

class TallySyncScreen extends ConsumerStatefulWidget {
  const TallySyncScreen({super.key});

  @override
  ConsumerState<TallySyncScreen> createState() => _TallySyncScreenState();
}

class _TallySyncScreenState extends ConsumerState<TallySyncScreen> {
  bool _loading = false;
  bool _syncing = false;
  String? _error;

  List<Customer> _customers = [];
  List<Variant> _variants = [];
  List<TallyLedger> _tallyLedgers = [];
  List<TallyStockItem> _tallyItems = [];
  final _variantSearchCtrl = TextEditingController();
  String _variantQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  @override
  void dispose() {
    _variantSearchCtrl.dispose();
    super.dispose();
  }

  Future<List<Variant>> _fetchAllActiveVariants() async {
    const pageSize = 1000;
    int offset = 0;
    final all = <Variant>[];
    while (true) {
      final batch = await supabase
          .from('variants')
          .select()
          .eq('is_active', true)
          .order('name')
          .range(offset, offset + pageSize - 1);
      final rows = batch as List;
      all.addAll(rows.map((j) => Variant.fromJson(j as Map<String, dynamic>)));
      if (rows.length < pageSize) break;
      offset += pageSize;
    }
    return all;
  }

  TallyCapabilityState _capability() {
    return TallyCapabilityPolicy.evaluate(
      tallyAsync: ref.read(tallyConfigProvider),
    );
  }

  Future<void> _loadAll() async {
    final cap = _capability();
    if (!cap.canRunTallyMasterSync || cap.tallyConfig == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = cap.blockedReason ?? 'Tally Master Sync is disabled.';
        });
      }
      return;
    }
    final cfg = cap.tallyConfig!;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final custRes = await supabase.from('customers').select().eq('is_active', true).order('name');
      final allVariants = await _fetchAllActiveVariants();

      final ledgers = await TallyClient.fetchLedgers(cfg.host, cfg.companyName);
      final items = await TallyClient.fetchStockItems(cfg.host, cfg.companyName);

      if (mounted) {
        setState(() {
          _customers = (custRes as List).map((j) => Customer.fromJson(j)).toList();
          _variants = allVariants;
          _tallyLedgers = ledgers;
          _tallyItems = items;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _syncStockQuantities() async {
    final cap = _capability();
    if (!cap.canSyncStockQuantities || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    setState(() => _syncing = true);
    int updated = 0;
    try {
      final balances = await TallyClient.fetchStockSummary(cfg.host, cfg.companyName);
      final byName = <String, TallyStockBalance>{
        for (final b in balances) b.name.toLowerCase(): b,
      };
      final nowIso = DateTime.now().toIso8601String();
      for (final v in _variants) {
        final key = (v.tallyStockItemName ?? v.name).trim().toLowerCase();
        final match = byName[key];
        if (match != null) {
          await supabase.from('variants').update({
            'stock_qty': match.closingQty,
            'stock_synced_at': nowIso,
          }).eq('id', v.id);
          updated++;
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Synced stock quantities for $updated variant(s)!'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Stock sync error: $e'), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _autoMatchCustomers() async {
    if (!_capability().canMatchMasters) return;
    setState(() => _syncing = true);
    int matched = 0;
    try {
      for (final c in _customers) {
        if (c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty) continue;
        final found = _tallyLedgers.where((l) =>
            l.name.toLowerCase() == c.name.trim().toLowerCase() ||
            (c.gstin != null &&
                c.gstin!.isNotEmpty &&
                l.gstin?.toLowerCase() == c.gstin!.trim().toLowerCase()));
        if (found.isNotEmpty) {
          final ledger = found.first;
          await supabase.from('customers').update({
            'tally_ledger_name': ledger.name,
            'tally_guid': ledger.guid,
            'tally_synced_at': DateTime.now().toIso8601String(),
          }).eq('id', c.id);
          matched++;
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Auto-matched $matched customer(s)!'), backgroundColor: AppTheme.statusSuccess),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pushMissingCustomers() async {
    final cap = _capability();
    if (!cap.canCreateCustomerLedgers || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    setState(() => _syncing = true);
    int pushed = 0;
    try {
      for (final c in _customers) {
        if (c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty) continue;
        final res = await TallyClient.upsertCustomerLedger(cfg.host, cfg.companyName, c);
        if (res.success) {
          await supabase.from('customers').update({
            'tally_ledger_name': c.name,
            'tally_synced_at': DateTime.now().toIso8601String(),
          }).eq('id', c.id);
          pushed++;
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created $pushed customer ledger(s) in Tally!'), backgroundColor: AppTheme.statusSuccess),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _autoMatchVariants() async {
    if (!_capability().canMatchMasters) return;
    setState(() => _syncing = true);
    int matched = 0;
    try {
      for (final v in _variants) {
        if (v.tallyStockItemName != null && v.tallyStockItemName!.isNotEmpty) continue;
        final found = _tallyItems.where((t) => t.name.toLowerCase() == v.name.trim().toLowerCase());
        if (found.isNotEmpty) {
          final item = found.first;
          await supabase.from('variants').update({
            'tally_stock_item_name': item.name,
            'tally_guid': item.guid,
          }).eq('id', v.id);
          matched++;
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Auto-matched $matched stock item(s)!'), backgroundColor: AppTheme.statusSuccess),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pushMissingVariants() async {
    final cap = _capability();
    if (!cap.canCreateStockItems || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    setState(() => _syncing = true);
    int pushed = 0;
    try {
      for (final v in _variants) {
        if (v.tallyStockItemName != null && v.tallyStockItemName!.isNotEmpty) continue;
        final res = await TallyClient.upsertStockItem(cfg.host, cfg.companyName, v);
        if (res.success) {
          await supabase.from('variants').update({
            'tally_stock_item_name': v.name,
          }).eq('id', v.id);
          pushed++;
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created $pushed stock item(s) in Tally!'), backgroundColor: AppTheme.statusSuccess),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pickManualLedger(Customer c) async {
    if (!_capability().canMatchMasters) return;
    String? selected = c.tallyLedgerName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('Map Ledger for ${c.name}'),
          content: DropdownButtonFormField<String>(
            initialValue: _tallyLedgers.any((l) => l.name == selected) ? selected : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Tally Sundry Debtor'),
            items: _tallyLedgers
                .map((l) => DropdownMenuItem(value: l.name, child: Text(l.name)))
                .toList(),
            onChanged: (v) => setDlgState(() => selected = v),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true && selected != null) {
      final ledger = _tallyLedgers.firstWhere((l) => l.name == selected);
      await supabase.from('customers').update({
        'tally_ledger_name': ledger.name,
        'tally_guid': ledger.guid,
        'tally_synced_at': DateTime.now().toIso8601String(),
      }).eq('id', c.id);
      await _loadAll();
    }
  }

  Future<void> _pickManualStockItem(Variant v) async {
    if (!_capability().canMatchMasters) return;
    String? selected = v.tallyStockItemName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('Map Stock Item for ${v.name}'),
          content: DropdownButtonFormField<String>(
            initialValue: _tallyItems.any((i) => i.name == selected) ? selected : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Tally Stock Item'),
            items: _tallyItems
                .map((i) => DropdownMenuItem(value: i.name, child: Text(i.name)))
                .toList(),
            onChanged: (val) => setDlgState(() => selected = val),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true && selected != null) {
      final item = _tallyItems.firstWhere((i) => i.name == selected);
      await supabase.from('variants').update({
        'tally_stock_item_name': item.name,
        'tally_guid': item.guid,
      }).eq('id', v.id);
      await _loadAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cap = TallyCapabilityPolicy.evaluate(
      tallyAsync: ref.watch(tallyConfigProvider),
    );
    final company = cap.tallyConfig?.companyName;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 24, 0),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (company != null) Text('Tally · $company'),
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        onPressed: () {
                          if (context.canPop()) context.pop();
                        },
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Tally Master Data Sync',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.payments_outlined),
                        tooltip: 'Preview Payments from Tally (Preview Only)',
                        onPressed: _loading || _syncing
                            ? null
                            : () async {
                                final capability = TallyCapabilityPolicy.evaluate(
                                  tallyAsync: ref.read(tallyConfigProvider),
                                );
                                if (!capability.canPreviewPayments) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          capability.blockedReason ?? 'Tally mode is disabled.',
                                        ),
                                      ),
                                    );
                                  }
                                  return;
                                }
                                setState(() => _syncing = true);
                                try {
                                  final res = await TallyPaymentSyncService.syncPayments(capability.tallyConfig!);
                                  if (context.mounted) {
                                    if (res.error != null) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('Payment preview error: ${res.error}'), backgroundColor: AppTheme.errorRed),
                                      );
                                    } else {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Preview Only (no DB writes): ${res.checkedCount} checked — ${res.wouldMarkPaid} Paid, ${res.wouldMarkPartial} Partial.',
                                          ),
                                          backgroundColor: AppTheme.accentPrimary,
                                        ),
                                      );
                                    }
                                  }
                                } finally {
                                  if (mounted) setState(() => _syncing = false);
                                }
                              },
                      ),
                      IconButton(
                        icon: const Icon(Icons.refresh_rounded),
                        onPressed: _loading ? null : _loadAll,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const TabBar(
                    indicatorColor: AppTheme.accentPrimary,
                    labelColor: AppTheme.accentPrimary,
                    unselectedLabelColor: AppTheme.textSecondary,
                    tabs: [
                      Tab(text: 'Customers ↔ Ledgers'),
                      Tab(text: 'Variants ↔ Stock Items'),
                    ],
                  ),
                ],
              ),
            ),
            if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)))
            else if (_error != null)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.wifi_off_rounded, size: 48, color: AppTheme.errorRed),
                        const SizedBox(height: 12),
                        Text('Could not connect to Tally:\n$_error', textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.errorRed)),
                        const SizedBox(height: 16),
                        AppPrimaryButton(label: 'Retry', onPressed: _loadAll),
                      ],
                    ),
                  ),
                ),
              )
            else
              Expanded(
                child: TabBarView(
                  children: [
                    // Tab 1: Customers
                    Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              AppSecondaryButton(
                                label: 'Auto-Match (${_tallyLedgers.length} in Tally)',
                                icon: Icons.auto_fix_high_rounded,
                                isLoading: _syncing,
                                onPressed: cap.canMatchMasters ? _autoMatchCustomers : null,
                              ),
                              AppPrimaryButton(
                                label: 'Push Unmapped to Tally',
                                icon: Icons.cloud_upload_outlined,
                                isLoading: _syncing,
                                onPressed: cap.canCreateCustomerLedgers ? _pushMissingCustomers : null,
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: _customers.length,
                            itemBuilder: (_, i) {
                              final c = _customers[i];
                              final mapped = c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty;
                              return AppCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                statusColor: mapped ? AppTheme.statusSuccess : AppTheme.statusPending,
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                          Text(
                                            mapped ? 'Tally: ${c.tallyLedgerName}' : 'Not mapped to Tally',
                                            style: TextStyle(fontSize: 12, color: mapped ? AppTheme.statusSuccess : AppTheme.statusPending),
                                          ),
                                        ],
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: cap.canMatchMasters ? () => _pickManualLedger(c) : null,
                                      child: Text(mapped ? 'Change' : 'Map'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                    // Tab 2: Variants
                    Builder(
                      builder: (context) {
                        final filteredVariants = _variantQuery.isEmpty
                            ? _variants
                            : _variants
                                .where((v) => v.name.toLowerCase().contains(_variantQuery.toLowerCase()))
                                .toList();
                        return Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                              child: TextField(
                                controller: _variantSearchCtrl,
                                decoration: InputDecoration(
                                  hintText: 'Filter ${_variants.length} variants...',
                                  prefixIcon: const Icon(Icons.search, size: 18),
                                  isDense: true,
                                  suffixIcon: _variantQuery.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(Icons.clear, size: 18),
                                          onPressed: () {
                                            _variantSearchCtrl.clear();
                                            setState(() => _variantQuery = '');
                                          },
                                        )
                                      : null,
                                ),
                                onChanged: (val) => setState(() => _variantQuery = val.trim()),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                              child: Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                children: [
                                  AppSecondaryButton(
                                    label: 'Auto-Match (${_tallyItems.length} in Tally)',
                                    icon: Icons.auto_fix_high_rounded,
                                    isLoading: _syncing,
                                    onPressed: cap.canMatchMasters ? _autoMatchVariants : null,
                                  ),
                                  AppSecondaryButton(
                                    label: 'Sync Stock Qty',
                                    icon: Icons.inventory_2_outlined,
                                    isLoading: _syncing,
                                    onPressed: cap.canSyncStockQuantities ? _syncStockQuantities : null,
                                  ),
                                  AppPrimaryButton(
                                    label: 'Push Unmapped to Tally',
                                    icon: Icons.cloud_upload_outlined,
                                    isLoading: _syncing,
                                    onPressed: cap.canCreateStockItems ? _pushMissingVariants : null,
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: ListView.builder(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                itemCount: filteredVariants.length,
                                itemBuilder: (_, i) {
                                  final v = filteredVariants[i];
                                  final mapped = v.tallyStockItemName != null && v.tallyStockItemName!.isNotEmpty;
                                  return AppCard(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    statusColor: mapped ? AppTheme.statusSuccess : AppTheme.statusPending,
                                    padding: const EdgeInsets.all(12),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(v.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                              Text(
                                                mapped
                                                    ? 'Tally: ${v.tallyStockItemName} • Stock: ${v.stockQty.toStringAsFixed(0)} ${v.tallyUnit}'
                                                    : 'Not mapped to Tally • Stock: ${v.stockQty.toStringAsFixed(0)} ${v.tallyUnit}',
                                                style: TextStyle(fontSize: 12, color: mapped ? AppTheme.statusSuccess : AppTheme.statusPending),
                                              ),
                                            ],
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: cap.canMatchMasters ? () => _pickManualStockItem(v) : null,
                                          child: Text(mapped ? 'Change' : 'Map'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
