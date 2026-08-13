// ─────────────────────────────────────────────────────────────
// my_customers_screen.dart — Rep: list of assigned customers
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../providers/cart_provider.dart';

final myCustomersProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  final data = await supabase.from('customers').select().eq('is_active', true).order('name');
  return (data as List).map((j) => Customer.fromJson(j)).toList();
});

class MyCustomersScreen extends ConsumerWidget {
  const MyCustomersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customersAsync = ref.watch(myCustomersProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start, 
                    children: [
                      Text('Customers', style: Theme.of(context).textTheme.displayMedium),
                      Text('Tap a customer to start an order', style: Theme.of(context).textTheme.bodyMedium),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: () => _showAddCustomerDialog(context, ref),
                  icon: const Icon(Icons.person_add, size: 18),
                  label: const Text('Add Customer'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    backgroundColor: AppTheme.accentPrimary,
                    foregroundColor: AppTheme.accentText,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: customersAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (customers) => customers.isEmpty
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.person_off_outlined, size: 64, color: AppTheme.textMuted),
                      const SizedBox(height: 16),
                      Text('No customers available.', style: Theme.of(context).textTheme.titleMedium),
                      Text('Contact your admin to add customers.', style: Theme.of(context).textTheme.bodyMedium, textAlign: TextAlign.center),
                    ]))
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: customers.length,
                      itemBuilder: (_, i) => _CustomerTile(
                        customer: customers[i],
                        onTap: () {
                          ref.read(activeCustomerProvider.notifier).state = customers[i];
                          ref.read(cartProvider.notifier).clear();
                          context.push(AppRoutes.repBrandCatalog.replaceFirst(':customerId', customers[i].id));
                        },
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  void _showAddCustomerDialog(BuildContext context, WidgetRef ref) {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final addressCtrl = TextEditingController();
    final gstinCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool loading = false;

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: AppTheme.surfacePrimary,
          title: const Text('Add New Customer', style: TextStyle(color: AppTheme.textPrimary)),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary),
                    decoration: const InputDecoration(labelText: 'Customer / Shop Name *'),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter customer name' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: phoneCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary),
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'Phone Number'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: addressCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary),
                    decoration: const InputDecoration(labelText: 'Shipping / Billing Address'),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: gstinCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary),
                    decoration: const InputDecoration(labelText: 'GSTIN (Optional)'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: loading ? null : () => Navigator.pop(dialogCtx),
              child: const Text('Cancel', style: TextStyle(color: AppTheme.textMuted)),
            ),
            ElevatedButton(
              onPressed: loading ? null : () async {
                if (!formKey.currentState!.validate()) return;
                setState(() => loading = true);
                try {
                  final userId = supabase.auth.currentUser?.id;
                  final payload = <String, dynamic>{
                    'name': nameCtrl.text.trim(),
                    'phone': phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                    'address': addressCtrl.text.trim().isEmpty ? null : addressCtrl.text.trim(),
                    'gstin': gstinCtrl.text.trim().isEmpty ? null : gstinCtrl.text.trim(),
                    'is_active': true,
                  };
                  if (userId != null) {
                    payload['created_by_employee_id'] = userId;
                  }

                  Map<String, dynamic> inserted;
                  try {
                    inserted = await supabase.from('customers').insert(payload).select().single();
                  } catch (e) {
                    if (e.toString().contains('created_by_employee_id')) {
                      payload.remove('created_by_employee_id');
                      inserted = await supabase.from('customers').insert(payload).select().single();
                    } else {
                      rethrow;
                    }
                  }

                  final newCust = Customer.fromJson(inserted);
                  ref.invalidate(myCustomersProvider);
                  
                  if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                  
                  // Start order immediately with new customer
                  ref.read(activeCustomerProvider.notifier).state = newCust;
                  ref.read(cartProvider.notifier).clear();
                  if (context.mounted) {
                    context.push(AppRoutes.repBrandCatalog.replaceFirst(':customerId', newCust.id));
                  }
                } catch (e) {
                  setState(() => loading = false);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Error creating customer: $e'), backgroundColor: AppTheme.errorRed),
                    );
                  }
                }
              },
              child: loading 
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Create & Order'),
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
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: AppTheme.accentPrimary.withOpacity(0.15),
              child: Text(
                customer.name.substring(0, 1).toUpperCase(),
                style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 20),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(customer.name, style: Theme.of(context).textTheme.titleMedium),
                if (customer.phone != null)
                  Text(customer.phone!, style: Theme.of(context).textTheme.bodySmall),
                if (customer.address != null)
                  Text(customer.address!, style: Theme.of(context).textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
            const Icon(Icons.chevron_right, color: AppTheme.textMuted),
          ]),
        ),
      ),
    );
  }
}
