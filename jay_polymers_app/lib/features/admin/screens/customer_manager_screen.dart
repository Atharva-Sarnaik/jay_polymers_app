// ─────────────────────────────────────────────────────────────
// customer_manager_screen.dart — Admin: full customer CRUD
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';

final selfRegisteredCustomersProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  try {
    final data = await supabase
        .from('customers')
        .select()
        .eq('is_active', true)
        .filter('created_by_employee_id', 'is', null)
        .order('name');
    return (data as List).map((j) => Customer.fromJson(j)).toList();
  } catch (e) {
    // Fallback if column does not exist yet
    final data = await supabase.from('customers').select().eq('is_active', true).order('name');
    return (data as List).map((j) => Customer.fromJson(j)).toList();
  }
});

final repOnboardedCustomersProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  try {
    final data = await supabase
        .from('customers')
        .select('*, profiles:created_by_employee_id(full_name)')
        .eq('is_active', true)
        .not('created_by_employee_id', 'is', null)
        .order('name');
    return (data as List).map((j) => Customer.fromJson(j)).toList();
  } catch (e) {
    return [];
  }
});

final pendingCustomersProvider = FutureProvider.autoDispose<List<Customer>>((ref) async {
  final data = await supabase.from('customers').select().eq('is_active', false).order('name');
  return (data as List).map((j) => Customer.fromJson(j)).toList();
});

class CustomerManagerScreen extends ConsumerWidget {
  const CustomerManagerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selfRegisteredAsync = ref.watch(selfRegisteredCustomersProvider);
    final repOnboardedAsync = ref.watch(repOnboardedCustomersProvider);

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Customers', style: Theme.of(context).textTheme.displayMedium),
                  Text('Manage your customer directory', style: Theme.of(context).textTheme.bodyMedium),
                ])),
              ]),
            ),
            const TabBar(
              tabs: [
                Tab(text: 'Self-Registered'),
                Tab(text: 'Rep-Onboarded'),
                Tab(text: 'Pending Requests'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  // Tab 1: Self Registered
                  selfRegisteredAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Center(child: Text('Error: $e')),
                    data: (customers) => customers.isEmpty
                        ? const Center(child: Text('No self-registered customers yet.'))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: customers.length,
                            itemBuilder: (_, i) => _CustomerCard(
                              customer: customers[i],
                              onEdit: () => _showDialog(context, ref, customer: customers[i]),
                              onDelete: () => _archive(context, ref, customers[i].id),
                            ),
                          ),
                  ),

                  // Tab 2: Rep Onboarded
                  repOnboardedAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Center(child: Text('Error: $e')),
                    data: (customers) => customers.isEmpty
                        ? const Center(child: Text('No customers added by Sales Reps yet.'))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: customers.length,
                            itemBuilder: (_, i) => _CustomerCard(
                              customer: customers[i],
                              onEdit: () => _showDialog(context, ref, customer: customers[i]),
                              onDelete: () => _archive(context, ref, customers[i].id),
                            ),
                          ),
                  ),

                  // Tab 3: Pending
                  Consumer(builder: (context, ref, _) {
                    final pendingAsync = ref.watch(pendingCustomersProvider);
                    return pendingAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator()),
                      error: (e, _) => Center(child: Text('Error: $e')),
                      data: (customers) => customers.isEmpty
                          ? const Center(child: Text('No pending requests'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: customers.length,
                              itemBuilder: (_, i) => Card(
                                margin: const EdgeInsets.only(bottom: 10),
                                child: ListTile(
                                  title: Text(customers[i].name),
                                  subtitle: Text(customers[i].email ?? ''),
                                  trailing: ElevatedButton(
                                    onPressed: () async {
                                      try {
                                        final res = await supabase.from('customers').update({'is_active': true}).eq('id', customers[i].id).select();
                                        if (res.isEmpty) {
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Failed to approve: No permission or customer not found')));
                                          }
                                        } else {
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Customer approved successfully!')));
                                          }
                                        }
                                      } catch (e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error approving customer: $e')));
                                        }
                                      }
                                      ref.invalidate(pendingCustomersProvider);
                                      ref.invalidate(selfRegisteredCustomersProvider);
                                      ref.invalidate(repOnboardedCustomersProvider);
                                    },
                                    child: const Text('Approve'),
                                  ),
                                ),
                              ),
                            ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _showDialog(context, ref),
          icon: const Icon(Icons.person_add_outlined),
          label: const Text('Add Customer'),
        ),
      ),
    );
  }

  void _showDialog(BuildContext context, WidgetRef ref, {Customer? customer}) {
    showDialog(
      context: context,
      builder: (_) => _CustomerDialog(customer: customer, onSaved: () {
        ref.invalidate(selfRegisteredCustomersProvider);
        ref.invalidate(repOnboardedCustomersProvider);
      }),
    );
  }

  Future<void> _archive(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        title: const Text('Archive Customer'),
        content: const Text('The customer will be hidden from all views but their order history is preserved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white),
            child: const Text('Archive'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await supabase.from('customers').update({'is_active': false}).eq('id', id);
      ref.invalidate(selfRegisteredCustomersProvider);
      ref.invalidate(repOnboardedCustomersProvider);
    }
  }
}

class _CustomerCard extends StatelessWidget {
  final Customer customer;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _CustomerCard({required this.customer, required this.onEdit, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          CircleAvatar(
            radius: 24,
            backgroundColor: AppTheme.accentPrimary.withOpacity(0.15),
            child: Text(
              customer.name.substring(0, 1).toUpperCase(),
              style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 18),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(customer.name, style: Theme.of(context).textTheme.titleMedium),
              if (customer.phone != null) Text(customer.phone!, style: Theme.of(context).textTheme.bodySmall),
              if (customer.gstin != null) Text('GSTIN: ${customer.gstin}', style: Theme.of(context).textTheme.bodySmall),
              if (customer.creatorName != null) ...[
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.accentPrimary.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Added by Sales Rep: ${customer.creatorName}',
                    style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ]),
          ),
          IconButton(icon: const Icon(Icons.edit_outlined, size: 20), onPressed: onEdit),
          IconButton(icon: const Icon(Icons.archive_outlined, size: 20, color: AppTheme.errorRed), onPressed: onDelete),
        ]),
      ),
    );
  }
}

class _CustomerDialog extends StatefulWidget {
  final Customer? customer;
  final VoidCallback onSaved;
  const _CustomerDialog({this.customer, required this.onSaved});

  @override
  State<_CustomerDialog> createState() => _CustomerDialogState();
}

class _CustomerDialogState extends State<_CustomerDialog> {
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final c = widget.customer;
    if (c != null) {
      _nameCtrl.text = c.name;
      _phoneCtrl.text = c.phone ?? '';
      _emailCtrl.text = c.email ?? '';
      _addressCtrl.text = c.address ?? '';
      _gstinCtrl.text = c.gstin ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in [_nameCtrl, _phoneCtrl, _emailCtrl, _addressCtrl, _gstinCtrl]) c.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_nameCtrl.text.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      final payload = {
        'name': _nameCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        'email': _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
        'address': _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
        'gstin': _gstinCtrl.text.trim().isEmpty ? null : _gstinCtrl.text.trim(),
      };
      if (widget.customer == null) {
        await supabase.from('customers').insert(payload);
      } else {
        await supabase.from('customers').update(payload).eq('id', widget.customer!.id);
      }
      widget.onSaved();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      title: Text(widget.customer == null ? 'Add Customer' : 'Edit Customer'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _nameCtrl, style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(labelText: 'Name *')),
            const SizedBox(height: 12),
            TextField(controller: _phoneCtrl, keyboardType: TextInputType.phone, style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(labelText: 'Phone')),
            const SizedBox(height: 12),
            TextField(controller: _emailCtrl, keyboardType: TextInputType.emailAddress, style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(labelText: 'Email')),
            const SizedBox(height: 12),
            TextField(controller: _gstinCtrl, style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(labelText: 'GSTIN')),
            const SizedBox(height: 12),
            TextField(controller: _addressCtrl, maxLines: 3, style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(labelText: 'Address', alignLabelWithHint: true)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _loading ? null : _save,
          child: _loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Save'),
        ),
      ],
    );
  }
}
