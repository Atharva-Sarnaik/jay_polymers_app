// ─────────────────────────────────────────────────────────────
// admin_shell.dart — Side navigation for Admin (Windows-first)
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/sync_indicator.dart';
import '../../shared/widgets/app_sidebar.dart';

class AdminShell extends ConsumerWidget {
  final Widget child;
  const AdminShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).matchedLocation;
    final isDesktop = MediaQuery.of(context).size.width > 720;

    final navItems = [
      const AppNavItem(AppRoutes.adminBrands, Icons.category_outlined, Icons.category, 'Catalog'),
      const AppNavItem(AppRoutes.adminCustomers, Icons.people_outline, Icons.people, 'Customers'),
      const AppNavItem(AppRoutes.adminTeam, Icons.badge_outlined, Icons.badge, 'Team'),
      const AppNavItem(AppRoutes.adminImport, Icons.upload_file_outlined, Icons.upload_file, 'Bulk Import'),
    ];

    int selectedIndex = navItems.indexWhere((n) => location.startsWith(n.path));
    if (selectedIndex < 0) selectedIndex = 0;

    if (isDesktop) {
      return Scaffold(
        body: Row(
          children: [
            AppSidebar(
              navItems: navItems,
              selectedIndex: selectedIndex,
              roleLabel: 'Admin',
              onTap: (i) => context.go(navItems[i].path),
              onSignOut: () async {
                await ref.read(authProvider.notifier).signOut();
                if (context.mounted) context.go(AppRoutes.login);
              },
            ),
            const VerticalDivider(width: 1),
            Expanded(child: child),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Jay Polymers — Admin'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout_outlined),
            tooltip: 'Sign out',
            onPressed: () async {
              await ref.read(authProvider.notifier).signOut();
              if (context.mounted) context.go(AppRoutes.login);
            },
          ),
        ],
      ),
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (i) => context.go(navItems[i].path),
        backgroundColor: AppTheme.surfaceElevated,
        indicatorColor: AppTheme.accentPrimary.withValues(alpha: 0.2),
        destinations: navItems.map((n) => NavigationDestination(
          icon: Icon(n.icon, color: AppTheme.textMuted),
          selectedIcon: Icon(n.selectedIcon, color: AppTheme.accentPrimary),
          label: n.label,
        )).toList(),
      ),
    );
  }
}
