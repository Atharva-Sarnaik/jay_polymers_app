// ─────────────────────────────────────────────────────────────
// admin_shell.dart — Side navigation for Admin (Windows-first responsive)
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
    final isDesktop = MediaQuery.of(context).size.width >= 800;

    final navItems = [
      const AppNavItem(AppRoutes.adminDashboard, Icons.analytics_outlined, Icons.analytics, 'Overview'),
      const AppNavItem(AppRoutes.adminBrands, Icons.category_outlined, Icons.category, 'Catalog'),
      const AppNavItem(AppRoutes.adminCustomers, Icons.people_outline, Icons.people, 'Customers'),
      const AppNavItem(AppRoutes.adminTeam, Icons.badge_outlined, Icons.badge, 'Team'),
      const AppNavItem(AppRoutes.adminImport, Icons.upload_file_outlined, Icons.upload_file, 'Bulk Import'),
      const AppNavItem(AppRoutes.adminTallySettings, Icons.sync_alt_outlined, Icons.sync_alt, 'Tally'),
      const AppNavItem(AppRoutes.adminSettings, Icons.settings_outlined, Icons.settings, 'Settings'),
    ];

    int selectedIndex = navItems.indexWhere((n) => location.startsWith(n.path));
    if (selectedIndex < 0) selectedIndex = 0;

    if (isDesktop) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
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
            Expanded(
              child: ColoredBox(
                color: AppTheme.pageBackground,
                child: child,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppTheme.pageBackground,
      appBar: AppBar(
        title: const Text('Jay Polymers'),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: Center(child: SyncIndicator()),
          ),
          IconButton(
            icon: const Icon(Icons.logout_outlined, size: 20),
            tooltip: 'Sign out',
            onPressed: () async {
              await ref.read(authProvider.notifier).signOut();
              if (context.mounted) context.go(AppRoutes.login);
            },
          ),
        ],
      ),
      body: child,
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
        ),
        child: NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: (i) => context.go(navItems[i].path),
          backgroundColor: AppTheme.surfaceElevated,
          indicatorColor: AppTheme.accentTint,
          elevation: 0,
          destinations: navItems.map((n) => NavigationDestination(
            icon: Icon(n.icon, color: AppTheme.textMuted, size: 22),
            selectedIcon: Icon(n.selectedIcon, color: AppTheme.accentPrimary, size: 22),
            label: n.label,
          )).toList(),
        ),
      ),
    );
  }
}
