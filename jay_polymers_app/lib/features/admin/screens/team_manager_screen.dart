import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';

// Employee = profile with role = 'employee' or 'accountant'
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

// 1. Active Sales Reps
final repsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'employee').eq('is_active', true).order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

// 2. Active Accountants
final accountantsProvider = FutureProvider.autoDispose<List<EmployeeProfile>>((ref) async {
  final data = await supabase.from('profiles').select().eq('role', 'accountant').eq('is_active', true).order('full_name');
  return (data as List).map((j) => EmployeeProfile.fromJson(j)).toList();
});

// 3. Pending Requests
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
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Team', style: Theme.of(context).textTheme.displayMedium),
                Text('Manage your staff and approve requests', style: Theme.of(context).textTheme.bodyMedium),
              ]),
            ),
            const TabBar(
              tabs: [
                Tab(text: 'Sales Reps'),
                Tab(text: 'Accountants'),
                Tab(text: 'Pending Requests'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  // Tab 1: Sales Reps
                  Consumer(builder: (context, ref, _) {
                    final asyncData = ref.watch(repsProvider);
                    return _EmployeeList(asyncData: asyncData);
                  }),
                  
                  // Tab 2: Accountants
                  Consumer(builder: (context, ref, _) {
                    final asyncData = ref.watch(accountantsProvider);
                    return _EmployeeList(asyncData: asyncData);
                  }),
                  
                  // Tab 3: Pending
                  Consumer(builder: (context, ref, _) {
                    final pendingAsync = ref.watch(pendingEmployeesProvider);
                    return pendingAsync.when(
                      loading: () => const Center(child: CircularProgressIndicator()),
                      error: (e, _) => Center(child: Text('Error: $e')),
                      data: (profiles) => profiles.isEmpty
                          ? const Center(child: Text('No pending employee requests'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: profiles.length,
                              itemBuilder: (_, i) => Card(
                                margin: const EdgeInsets.only(bottom: 10),
                                child: ListTile(
                                  title: Text(profiles[i].fullName),
                                  subtitle: Text('Role: ${profiles[i].role.toUpperCase()}'),
                                  trailing: ElevatedButton(
                                    onPressed: () async {
                                      await supabase.from('profiles').update({'is_active': true}).eq('id', profiles[i].id);
                                      ref.invalidate(pendingEmployeesProvider);
                                      ref.invalidate(repsProvider);
                                      ref.invalidate(accountantsProvider);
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
      ),
    );
  }
}

class _EmployeeList extends StatelessWidget {
  final AsyncValue<List<EmployeeProfile>> asyncData;

  const _EmployeeList({required this.asyncData});

  @override
  Widget build(BuildContext context) {
    return asyncData.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
      data: (profiles) => profiles.isEmpty
          ? const Center(child: Text('No active users in this role.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: profiles.length,
              itemBuilder: (_, i) => Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: AppTheme.surfaceHover,
                    child: Icon(Icons.person, color: AppTheme.textSecondary),
                  ),
                  title: Text(profiles[i].fullName),
                  subtitle: Text(profiles[i].role.toUpperCase()),
                ),
              ),
            ),
    );
  }
}
