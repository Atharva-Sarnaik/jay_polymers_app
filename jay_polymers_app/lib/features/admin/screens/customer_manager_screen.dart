// ─────────────────────────────────────────────────────────────
// customer_manager_screen.dart — Admin: full customer CRUD
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/status_badge.dart';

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
            Container(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Customers',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Manage your customer directory and verify registrations',
                    style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  const TabBar(
                    indicatorColor: AppTheme.accentPrimary,
                    labelColor: AppTheme.accentPrimary,
                    unselectedLabelColor: AppTheme.textSecondary,
                    labelStyle: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    unselectedLabelStyle: TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
                    tabs: [
                      Tab(text: 'Self-Registered'),
                      Tab(text: 'Rep-Onboarded'),
                      Tab(text: 'Pending Requests'),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  // Tab 1: Self Registered
                  selfRegisteredAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                    error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
                    data: (customers) => customers.isEmpty
                        ? const Center(child: Text('No self-registered customers yet.', style: TextStyle(color: AppTheme.textMuted)))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: customers.length,
                            itemBuilder: (_, i) => _CustomerCard(
                              customer: customers[i],
                              onAssignRep: () => _showAssignRepDialog(context, customers[i]),
                              onEdit: () => _showDialog(context, ref, customer: customers[i]),
                              onDelete: () => _archive(context, ref, customers[i].id),
                            ),
                          ),
                  ),

                  // Tab 2: Rep Onboarded
                  repOnboardedAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                    error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
                    data: (customers) => customers.isEmpty
                        ? const Center(child: Text('No customers added by Sales Reps yet.', style: TextStyle(color: AppTheme.textMuted)))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: customers.length,
                            itemBuilder: (_, i) => _CustomerCard(
                              customer: customers[i],
                              onAssignRep: () => _showAssignRepDialog(context, customers[i]),
                              onEdit: () => _showDialog(context, ref, customer: customers[i]),
                              onDelete: () => _archive(context, ref, customers[i].id),
                            ),
                          ),
                  ),

                  // Tab 3: Pending
                  Consumer(builder: (context, ref, _) {
                    final pendingAsync = ref.watch(pendingCustomersProvider);
                    return pendingAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                      error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
                      data: (customers) => customers.isEmpty
                          ? const Center(child: Text('No pending customer requests', style: TextStyle(color: AppTheme.textMuted)))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: customers.length,
                              itemBuilder: (_, i) => AppCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                statusColor: AppTheme.statusPending,
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Text(
                                                customers[i].name,
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                                              ),
                                              const SizedBox(width: 8),
                                              const StatusBadge(status: 'PENDING'),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            customers[i].email ?? customers[i].phone ?? 'No contact info',
                                            style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    AppPrimaryButton(
                                      label: 'Approve',
                                      height: 36,
                                      padding: const EdgeInsets.symmetric(horizontal: 14),
                                      onPressed: () async {
                                        try {
                                          final res = await supabase.from('customers').update({'is_active': true}).eq('id', customers[i].id).select();
                                          if (res.isNotEmpty && context.mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Customer approved successfully!')));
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
                                    ),
                                  ],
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
          backgroundColor: AppTheme.accentPrimary,
          foregroundColor: AppTheme.accentText,
          icon: const Icon(Icons.person_add_outlined, size: 20),
          label: const Text('Add Customer', style: TextStyle(fontWeight: FontWeight.w600)),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text('Archive Customer', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        content: const Text(
          'The customer will be hidden from active views but their order history is preserved.',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel', style: TextStyle(color: AppTheme.textSecondary))),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white, elevation: 0),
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

  void _showAssignRepDialog(BuildContext context, Customer customer) {
    showDialog(
      context: context,
      builder: (_) => _AssignRepDialog(customer: customer),
    );
  }
}

class _CustomerCard extends StatelessWidget {
  final Customer customer;
  final VoidCallback onAssignRep;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _CustomerCard({
    required this.customer,
    required this.onAssignRep,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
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
                Wrap(
                  spacing: 12,
                  children: [
                    if (customer.phone != null && customer.phone!.isNotEmpty)
                      Text(customer.phone!, style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                    if (customer.gstin != null && customer.gstin!.isNotEmpty)
                      Text('GSTIN: ${customer.gstin}', style: AppTheme.monoCodeSmall),
                  ],
                ),
                if (customer.creatorName != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Added by Sales Rep: ${customer.creatorName}',
                    style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 18, color: AppTheme.accentPrimary),
            tooltip: 'Assign Sales Rep',
            onPressed: onAssignRep,
          ),
          IconButton(icon: const Icon(Icons.edit_outlined, size: 18, color: AppTheme.textSecondary), onPressed: onEdit),
          IconButton(icon: const Icon(Icons.archive_outlined, size: 18, color: AppTheme.errorRed), onPressed: onDelete),
        ],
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
  final _creditLimitCtrl = TextEditingController();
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
      if (c.creditLimit > 0) {
        _creditLimitCtrl.text = c.creditLimit.toStringAsFixed(0);
      }
    }
  }

  @override
  void dispose() {
    for (final c in [_nameCtrl, _phoneCtrl, _emailCtrl, _addressCtrl, _gstinCtrl, _creditLimitCtrl]) {
      c.dispose();
    }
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
        'credit_limit': double.tryParse(_creditLimitCtrl.text.trim()) ?? 0,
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(widget.customer == null ? 'Add Customer' : 'Edit Customer', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _nameCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Name *')),
            const SizedBox(height: 12),
            TextField(controller: _phoneCtrl, keyboardType: TextInputType.phone, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Phone')),
            const SizedBox(height: 12),
            TextField(controller: _emailCtrl, keyboardType: TextInputType.emailAddress, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Email')),
            const SizedBox(height: 12),
            TextField(controller: _gstinCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'GSTIN')),
            const SizedBox(height: 12),
            TextField(controller: _creditLimitCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Credit Limit (₹)')),
            const SizedBox(height: 12),
            TextField(controller: _addressCtrl, maxLines: 3, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Address', alignLabelWithHint: true)),
          ]),
        ),
      ),
      actions: [
        AppSecondaryButton(label: 'Cancel', height: 38, onPressed: () => Navigator.pop(context)),
        const SizedBox(width: 8),
        AppPrimaryButton(label: 'Save', height: 38, isLoading: _loading, onPressed: _save),
      ],
    );
  }
}

class _AssignRepDialog extends StatefulWidget {
  final Customer customer;
  const _AssignRepDialog({required this.customer});

  @override
  State<_AssignRepDialog> createState() => _AssignRepDialogState();
}

class _AssignRepDialogState extends State<_AssignRepDialog> {
  bool _loading = true;
  bool _saving = false;
  List<Map<String, dynamic>> _reps = [];
  Set<String> _assignedRepIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final repsRes = await supabase
          .from('profiles')
          .select('id, full_name')
          .eq('role', 'employee')
          .eq('is_active', true)
          .order('full_name');
      final assignedRes = await supabase
          .from('employee_customer_assignments')
          .select('employee_id')
          .eq('customer_id', widget.customer.id);

      if (mounted) {
        setState(() {
          _reps = List<Map<String, dynamic>>.from(repsRes as List);
          _assignedRepIds = (assignedRes as List)
              .map((r) => r['employee_id'] as String)
              .toSet();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error loading reps: $e'), backgroundColor: AppTheme.errorRed),
        );
      }
    }
  }

  Future<void> _toggleRep(String repId, bool assign) async {
    setState(() => _saving = true);
    try {
      if (assign) {
        await supabase.from('employee_customer_assignments').insert({
          'employee_id': repId,
          'customer_id': widget.customer.id,
          'assigned_by': supabase.auth.currentUser?.id,
        });
        _assignedRepIds.add(repId);
      } else {
        await supabase
            .from('employee_customer_assignments')
            .delete()
            .eq('employee_id', repId)
            .eq('customer_id', widget.customer.id);
        _assignedRepIds.remove(repId);
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error updating assignment: $e'), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text('Assign Sales Reps — ${widget.customer.name}',
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      content: SizedBox(
        width: 380,
        height: 300,
        child: _loading
            ? const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary))
            : _reps.isEmpty
                ? const Center(child: Text('No active sales reps found.'))
                : ListView.builder(
                    itemCount: _reps.length,
                    itemBuilder: (_, i) {
                      final rep = _reps[i];
                      final repId = rep['id'] as String;
                      final isAssigned = _assignedRepIds.contains(repId);
                      return CheckboxListTile(
                        value: isAssigned,
                        activeColor: AppTheme.accentPrimary,
                        title: Text(rep['full_name'] as String? ?? 'Sales Rep'),
                        onChanged: _saving ? null : (v) => _toggleRep(repId, v ?? false),
                      );
                    },
                  ),
      ),
      actions: [
        AppPrimaryButton(label: 'Done', height: 38, onPressed: () => Navigator.pop(context)),
      ],
    );
  }
}
