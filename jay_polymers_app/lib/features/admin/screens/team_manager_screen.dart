// ─────────────────────────────────────────────────────────────
// team_manager_screen.dart — Admin: manage team & staff requests
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/status_badge.dart';

class EmployeeProfile {
  final String id;
  final String fullName;
  final String role;
  const EmployeeProfile({required this.id, required this.fullName, required this.role});
  factory EmployeeProfile.fromJson(Map<String, dynamic> j) => EmployeeProfile(
        id: j['id'] as String,
        fullName: j['full_name'] as String? ?? '',
        role: j['role'] as String,
      );
}

final repsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'employee').eq('lifecycle_state', 'ACTIVE').order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final accountantsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'accountant').eq('lifecycle_state', 'ACTIVE').order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final adminsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'admin').eq('lifecycle_state', 'ACTIVE').order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final pendingEmployeesProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('lifecycle_state', 'PENDING').order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final disabledStaffProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('lifecycle_state', 'DISABLED').order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final staffInvitationsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final res = await supabase.rpc('list_staff_invitations');
  return (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
});

class TeamManagerScreen extends ConsumerWidget {
  const TeamManagerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 6,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _showInviteStaffDialog(context, ref),
          backgroundColor: AppTheme.accentPrimary,
          foregroundColor: AppTheme.accentText,
          icon: const Icon(Icons.person_add_alt_1_rounded, size: 20),
          label: const Text('Invite Staff', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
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
                    'Team Management',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Manage your sales team, accountants, administrators, and staff invitations',
                    style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  const TabBar(
                    isScrollable: true,
                    indicatorColor: AppTheme.accentPrimary,
                    labelColor: AppTheme.accentPrimary,
                    unselectedLabelColor: AppTheme.textSecondary,
                    labelStyle: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    unselectedLabelStyle: TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
                    tabs: [
                      Tab(text: 'Sales Reps'),
                      Tab(text: 'Accountants'),
                      Tab(text: 'Administrators'),
                      Tab(text: 'Pending Requests'),
                      Tab(text: 'Disabled'),
                      Tab(text: 'Invitations'),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  Consumer(builder: (context, ref, _) {
                    final asyncData = ref.watch(repsProvider);
                    return _EmployeeList(
                      asyncData: asyncData,
                      onRoleChanged: (p, newRole) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'SET_ROLE',
                          'p_new_role': newRole,
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                      },
                      onDeactivate: (p) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'DISABLE',
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                        ref.invalidate(pendingEmployeesProvider);
                      },
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final asyncData = ref.watch(accountantsProvider);
                    return _EmployeeList(
                      asyncData: asyncData,
                      onRoleChanged: (p, newRole) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'SET_ROLE',
                          'p_new_role': newRole,
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                      },
                      onDeactivate: (p) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'DISABLE',
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                        ref.invalidate(pendingEmployeesProvider);
                      },
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final asyncData = ref.watch(adminsProvider);
                    return _EmployeeList(
                      asyncData: asyncData,
                      onRoleChanged: (p, newRole) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'SET_ROLE',
                          'p_new_role': newRole,
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                        ref.invalidate(adminsProvider);
                      },
                      onDeactivate: (p) async {
                        await supabase.rpc('manage_staff_account', params: {
                          'p_target_user_id': p.id,
                          'p_action': 'DISABLE',
                        });
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                        ref.invalidate(adminsProvider);
                        ref.invalidate(disabledStaffProvider);
                      },
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final pendingAsync = ref.watch(pendingEmployeesProvider);
                    return pendingAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                      error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
                      data: (profiles) => profiles.isEmpty
                          ? const Center(child: Text('No pending employee requests', style: TextStyle(color: AppTheme.textMuted)))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: profiles.length,
                              itemBuilder: (_, i) => AppCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                statusColor: AppTheme.statusPending,
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: AppTheme.statusPendingBg,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: const Icon(Icons.badge_outlined, size: 20, color: AppTheme.statusPending),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            profiles[i].fullName,
                                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Role: ${profiles[i].role.toUpperCase()}',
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
                                        await supabase.rpc('manage_staff_account', params: {
                                          'p_target_user_id': profiles[i].id,
                                          'p_action': 'APPROVE',
                                        });
                                        ref.invalidate(pendingEmployeesProvider);
                                        ref.invalidate(repsProvider);
                                        ref.invalidate(accountantsProvider);
                                        ref.invalidate(adminsProvider);
                                        ref.invalidate(disabledStaffProvider);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final disabledAsync = ref.watch(disabledStaffProvider);
                    return disabledAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                      error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
                      data: (profiles) => profiles.isEmpty
                          ? const Center(child: Text('No disabled staff accounts', style: TextStyle(color: AppTheme.textMuted)))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: profiles.length,
                              itemBuilder: (_, i) => AppCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                statusColor: AppTheme.errorRed,
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(profiles[i].fullName, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary)),
                                          Text('Role: ${profiles[i].role.toUpperCase()}', style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                                        ],
                                      ),
                                    ),
                                    AppSecondaryButton(
                                      label: 'Reactivate',
                                      height: 36,
                                      onPressed: () async {
                                        await supabase.rpc('manage_staff_account', params: {
                                          'p_target_user_id': profiles[i].id,
                                          'p_action': 'REACTIVATE',
                                        });
                                        ref.invalidate(disabledStaffProvider);
                                        ref.invalidate(repsProvider);
                                        ref.invalidate(accountantsProvider);
                                        ref.invalidate(adminsProvider);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final invAsync = ref.watch(staffInvitationsProvider);
                    return invAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                      error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
                      data: (invs) => invs.isEmpty
                          ? const Center(child: Text('No staff invitations sent yet.', style: TextStyle(color: AppTheme.textMuted)))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: invs.length,
                              itemBuilder: (_, i) {
                                final inv = invs[i];
                                final status = (inv['status'] as String? ?? '').toUpperCase();
                                return AppCard(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(14),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text('${inv['full_name'] ?? inv['invited_email']} (${inv['invited_email']})',
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                            Text('Role: ${(inv['role'] as String? ?? '').toUpperCase()} • Status: $status',
                                                style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                                          ],
                                        ),
                                      ),
                                      if (status == 'PENDING')
                                        AppSecondaryButton(
                                          label: 'Revoke',
                                          height: 32,
                                          onPressed: () async {
                                            await supabase.rpc('revoke_staff_invitation', params: {'p_invitation_id': inv['id']});
                                            ref.invalidate(staffInvitationsProvider);
                                          },
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showInviteStaffDialog(BuildContext context, WidgetRef ref) {
    final emailCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String selectedRole = 'employee';
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          backgroundColor: AppTheme.surfacePrimary,
          title: const Text('Invite Staff Member', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full Name *')),
                const SizedBox(height: 12),
                TextField(controller: emailCtrl, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email *')),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedRole,
                  decoration: const InputDecoration(labelText: 'Role *'),
                  items: const [
                    DropdownMenuItem(value: 'employee', child: Text('Sales Representative')),
                    DropdownMenuItem(value: 'accountant', child: Text('Accountant')),
                    DropdownMenuItem(value: 'admin', child: Text('Administrator')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => selectedRole = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            AppSecondaryButton(label: 'Cancel', height: 36, onPressed: () => Navigator.pop(ctx)),
            AppPrimaryButton(
              label: 'Send Invitation',
              height: 36,
              onPressed: () async {
                if (emailCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) return;
                final res = await supabase.rpc('invite_staff_member', params: {
                  'p_email': emailCtrl.text.trim(),
                  'p_full_name': nameCtrl.text.trim(),
                  'p_role': selectedRole,
                  'p_expires_hours': 72,
                });
                ref.invalidate(staffInvitationsProvider);
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                  final tok = (res as Map)['token'] as String? ?? '';
                  showDialog(
                    context: context,
                    builder: (hCtx) => AlertDialog(
                      backgroundColor: AppTheme.surfacePrimary,
                      title: const Text('Staff Invitation Token Issued', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'No email was sent automatically. Share this single-use token securely with the staff member:',
                            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                          const SizedBox(height: 10),
                          SelectableText(tok, style: AppTheme.monoCodeSmall),
                        ],
                      ),
                      actions: [
                        AppPrimaryButton(label: 'Done', height: 36, onPressed: () => Navigator.pop(hCtx)),
                      ],
                    ),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _EmployeeList extends StatelessWidget {
  final AsyncValue<List<EmployeeProfile>> asyncData;
  final Future<void> Function(EmployeeProfile profile, String newRole) onRoleChanged;
  final Future<void> Function(EmployeeProfile profile) onDeactivate;

  const _EmployeeList({
    required this.asyncData,
    required this.onRoleChanged,
    required this.onDeactivate,
  });

  @override
  Widget build(BuildContext context) {
    return asyncData.when(
      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
      error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
      data: (profiles) => profiles.isEmpty
          ? const Center(child: Text('No active staff members in this role.', style: TextStyle(color: AppTheme.textMuted)))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: profiles.length,
              itemBuilder: (_, i) {
                final p = profiles[i];
                return AppCard(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppTheme.accentTint,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.person_outline_rounded, color: AppTheme.accentPrimary, size: 20),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.fullName,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              p.role.toUpperCase(),
                              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                      const StatusBadge(status: 'APPROVED', customLabel: 'Active'),
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.more_vert, size: 18, color: AppTheme.textSecondary),
                        onSelected: (action) async {
                          if (action == 'deactivate') {
                            await onDeactivate(p);
                          } else if (action != p.role) {
                            await onRoleChanged(p, action);
                          }
                        },
                        itemBuilder: (_) => [
                          if (p.role != 'employee')
                            const PopupMenuItem(value: 'employee', child: Text('Set Role: Sales Rep')),
                          if (p.role != 'accountant')
                            const PopupMenuItem(value: 'accountant', child: Text('Set Role: Accountant')),
                          if (p.role != 'admin')
                            const PopupMenuItem(value: 'admin', child: Text('Set Role: Admin')),
                          const PopupMenuDivider(),
                          const PopupMenuItem(
                            value: 'deactivate',
                            child: Text('Deactivate Account', style: TextStyle(color: AppTheme.errorRed)),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
