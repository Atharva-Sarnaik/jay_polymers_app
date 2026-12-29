// ─────────────────────────────────────────────────────────────
// my_customers_screen.dart — Rep: list of assigned customers
// ─────────────────────────────────────────────────────────────
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/db/offline_repository.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../providers/cart_provider.dart';

class RepCustomersResult {
  final List<Customer> customers;
  final bool fromCache;
  final bool cacheExpired;
  final DateTime? lastRefreshed;

  const RepCustomersResult({
    required this.customers,
    this.fromCache = false,
    this.cacheExpired = false,
    this.lastRefreshed,
  });
}

final myCustomersProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  final result = await ref.watch(myCustomersWithMetaProvider.future);
  return result.customers;
});

final myCustomersWithMetaProvider = FutureProvider.autoDispose<RepCustomersResult>((ref) async {
  final ownerId = ref.watch(authProvider.select((s) => s.user?.id));
  final isOnline = ref.watch(isOnlineProvider);

  Future<RepCustomersResult> loadOffline() async {
    if (ownerId == null || ownerId.isEmpty) {
      return const RepCustomersResult(customers: [], fromCache: true);
    }
    final refreshed = await OfflineRepository.getCacheLastRefreshed(
      ownerUserId: ownerId,
      resource: 'customers',
    );
    final fresh = await OfflineRepository.isCacheFresh(
      ownerUserId: ownerId,
      resource: 'customers',
      maxAge: OfflineRepository.defaultOfflineAccessWindow,
    );
    if (!fresh) {
      return RepCustomersResult(
        customers: const [],
        fromCache: true,
        cacheExpired: refreshed != null,
        lastRefreshed: refreshed,
      );
    }
    final cached = await OfflineRepository.getCachedCustomers(
      ownerUserId: ownerId,
      maxAge: OfflineRepository.defaultOfflineAccessWindow,
    );
    return RepCustomersResult(
      customers: cached,
      fromCache: true,
      lastRefreshed: refreshed,
    );
  }

  if (!isOnline) {
    return loadOffline();
  }

  try {
    final list = <Customer>[];
    String? cursor;
    while (true) {
      var query = supabase.from('customers').select().eq('lifecycle_state', 'ACTIVE');
      if (cursor != null) query = query.gt('id', cursor);
      final rows = await query.order('id', ascending: true).limit(200);
      if (rows.isEmpty) break;
      list.addAll(rows.map(Customer.fromJson));
      cursor = list.last.id;
    }
    list.sort((a,b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
    if (ownerId != null && ownerId.isNotEmpty) {
      try {
        await OfflineRepository.cacheCustomers(ownerUserId: ownerId, customers: list);
      } catch (_) {}
    }
    return RepCustomersResult(customers: list, lastRefreshed: DateTime.now().toUtc());
  } catch (_) {
    return loadOffline();
  }
});

class MyCustomersScreen extends ConsumerWidget {
  const MyCustomersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customersAsync = ref.watch(myCustomersWithMetaProvider);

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
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Customers',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Select a customer to start taking an order',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
                AppPrimaryButton(
                  label: 'Add Customer',
                  icon: Icons.person_add_rounded,
                  height: 38,
                  onPressed: () => _showAddCustomerDialog(context, ref),
                ),
              ],
            ),
          ),
          Expanded(
            child: customersAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (result) {
                final customers = result.customers;
                return Column(
                  children: [
                    if (result.fromCache)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        color: result.cacheExpired ? AppTheme.errorRed.withValues(alpha: 0.1) : AppTheme.statusPendingBg,
                        child: Text(
                          result.cacheExpired
                              ? 'Offline cache expired — reconnect to browse dealers. Saved drafts remain safe.'
                              : 'Offline mode · cached dealer list'
                                '${result.lastRefreshed != null ? ' (refreshed ${result.lastRefreshed!.toLocal().toString().substring(0, 16)})' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: result.cacheExpired ? AppTheme.errorRed : AppTheme.statusPending,
                          ),
                        ),
                      ),
                    Expanded(
                      child: customers.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.person_off_outlined, size: 56, color: AppTheme.textMuted),
                                  const SizedBox(height: 14),
                                  Text(
                                    result.cacheExpired ? 'Offline access expired' : 'No customers available',
                                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    result.cacheExpired
                                        ? 'Reconnect to refresh assigned dealers.'
                                        : 'Add a new customer to get started.',
                                    style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                  ),
                                ],
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: customers.length,
                              itemBuilder: (_, i) => _CustomerTile(
                                customer: customers[i],
                                onTap: () {
                                  // Switch scope WITHOUT clearing previous dealer's saved basket (O03)
                                  ref.read(activeCustomerProvider.notifier).state = customers[i];
                                  context.push(AppRoutes.repBrandCatalog.replaceFirst(':customerId', customers[i].id));
                                },
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddCustomerDialog(BuildContext context, WidgetRef ref) async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final addressCtrl = TextEditingController();
    final gstinCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool loading = false;
    String? pendingClientOpId;

    final uid = supabase.auth.currentUser?.id ?? 'anon';
    final storageKey = 'rep_pending_dealer_op_$uid';
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(storageKey);
      if (saved != null && saved.isNotEmpty) {
        final m = jsonDecode(saved) as Map<String, dynamic>;
        pendingClientOpId = m['op_id'] as String?;
        nameCtrl.text = (m['name'] as String?) ?? '';
        phoneCtrl.text = (m['phone'] as String?) ?? '';
        addressCtrl.text = (m['address'] as String?) ?? '';
        gstinCtrl.text = (m['gstin'] as String?) ?? '';
      }
    } catch (_) {}

    if (!context.mounted) return;
    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: AppTheme.surfacePrimary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Text('Add New Customer', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(labelText: 'Customer / Shop Name *'),
                    onChanged: (_) => pendingClientOpId = null,
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter customer name' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: phoneCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'Phone Number'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: addressCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(labelText: 'Shipping / Billing Address'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: gstinCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(labelText: 'GSTIN (Optional)'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            AppSecondaryButton(
              label: 'Cancel',
              height: 38,
              onPressed: loading ? null : () => Navigator.pop(dialogCtx),
            ),
            const SizedBox(width: 8),
            AppPrimaryButton(
              label: 'Create & Order',
              height: 38,
              isLoading: loading,
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                setState(() => loading = true);
                pendingClientOpId ??= const Uuid().v4();
                try {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString(
                    storageKey,
                    jsonEncode({
                      'op_id': pendingClientOpId,
                      'name': nameCtrl.text.trim(),
                      'phone': phoneCtrl.text.trim(),
                      'address': addressCtrl.text.trim(),
                      'gstin': gstinCtrl.text.trim(),
                    }),
                  );
                } catch (_) {}
                try {
                  final res = await supabase.rpc('create_or_select_dealer_atomic', params: {
                    'p_name': nameCtrl.text.trim(),
                    'p_phone': phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                    'p_address': addressCtrl.text.trim().isEmpty ? null : addressCtrl.text.trim(),
                    'p_gstin': gstinCtrl.text.trim().isEmpty ? null : gstinCtrl.text.trim(),
                    'p_client_operation_id': pendingClientOpId,
                  });
                  try {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.remove(storageKey);
                  } catch (_) {}
                  final resMap = res as Map<String, dynamic>;
                  final custRow = await supabase
                      .from('customers')
                      .select()
                      .eq('id', resMap['customer_id'] as String)
                      .single();
                  final newCust = Customer.fromJson(custRow);
                  ref.invalidate(myCustomersProvider);

                  if (dialogCtx.mounted) Navigator.pop(dialogCtx);

                  if ((resMap['lifecycle_state'] as String?) != 'ACTIVE') {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Dealer created & assigned; awaiting admin approval before ordering.'),
                          backgroundColor: AppTheme.warningOrange,
                        ),
                      );
                    }
                    return;
                  }

                  ref.read(activeCustomerProvider.notifier).state = newCust;
                  if (context.mounted) {
                    context.push(AppRoutes.repBrandCatalog.replaceFirst(':customerId', newCust.id));
                  }
                } catch (e) {
                  setState(() => loading = false);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Customer creation not confirmed. Search before retrying. [CUS-01]'), backgroundColor: AppTheme.errorRed),
                    );
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomerTile extends StatelessWidget {
  final Customer customer;
  final VoidCallback onTap;

  const _CustomerTile({required this.customer, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppTheme.accentTint,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Text(
              customer.name.isNotEmpty ? customer.name.substring(0, 1).toUpperCase() : 'C',
              style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 16),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  customer.name,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                ),
                const SizedBox(height: 3),
                if (customer.phone != null && customer.phone!.isNotEmpty)
                  Text(customer.phone!, style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                if (customer.address != null && customer.address!.isNotEmpty)
                  Text(customer.address!, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: AppTheme.textMuted),
        ],
      ),
    );
  }
}
