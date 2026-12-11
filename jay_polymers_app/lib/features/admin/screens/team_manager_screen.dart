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
  final data = await supabase.from('profiles').select().eq('role', 'employee').eq('is_active', true).order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final accountantsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'accountant').eq('is_active', true).order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

final pendingEmployeesProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('is_active', false).order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

class TeamManagerScreen extends ConsumerWidget {
  const TeamManagerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
                    'Manage your sales team, accountants, and staff verification',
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
                      Tab(text: 'Sales Reps'),
                      Tab(text: 'Accountants'),
                      Tab(text: 'Pending Requests'),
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
                        await supabase.from('profiles').update({'role': newRole}).eq('id', p.id);
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                      },
                      onDeactivate: (p) async {
                        await supabase.from('profiles').update({'is_active': false}).eq('id', p.id);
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
                        await supabase.from('profiles').update({'role': newRole}).eq('id', p.id);
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                      },
                      onDeactivate: (p) async {
                        await supabase.from('profiles').update({'is_active': false}).eq('id', p.id);
                        ref.invalidate(repsProvider);
                        ref.invalidate(accountantsProvider);
                        ref.invalidate(pendingEmployeesProvider);
                      },
                    );
                  }),
                  Consumer(builder: (context, ref, _) {
                    final pendingAsync = ref.watch(pendingEmployeesProvider);
                    return pendingAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                      error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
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
                                        await supabase.from('profiles').update({'is_active': true}).eq('id', profiles[i].id);
                                        ref.invalidate(pendingEmployeesProvider);
                                        ref.invalidate(repsProvider);
                                        ref.invalidate(accountantsProvider);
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
      error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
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
