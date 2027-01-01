// ─────────────────────────────────────────────────────────────
// admin_shell.dart — Side navigation for Admin (Windows-first responsive)
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../accountant/screens/counter_billing_screen.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../shared/widgets/adaptive_shell.dart';
import '../../shared/widgets/app_sidebar.dart';

class AdminShell extends ConsumerWidget {
  final Widget child;
  const AdminShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).matchedLocation;

    final navItems = [
      const AppNavItem(AppRoutes.adminDashboard, Icons.analytics_outlined, Icons.analytics, 'Overview'),
      const AppNavItem(AppRoutes.adminBrands, Icons.category_outlined, Icons.category, 'Catalog'),
      AppNavItem(BillingPaths.admin.queue, Icons.inbox_outlined, Icons.inbox, 'Queue'),
      AppNavItem(BillingPaths.admin.newBill, Icons.point_of_sale_outlined, Icons.point_of_sale, 'New Bill'),
      const AppNavItem(AppRoutes.adminCustomers, Icons.people_outline, Icons.people, 'Customers'),
      const AppNavItem(AppRoutes.adminTeam, Icons.badge_outlined, Icons.badge, 'Team'),
      const AppNavItem(AppRoutes.adminImport, Icons.upload_file_outlined, Icons.upload_file, 'Bulk Import'),
      const AppNavItem(AppRoutes.adminTallySettings, Icons.sync_alt_outlined, Icons.sync_alt, 'Tally'),
      const AppNavItem(AppRoutes.adminSettings, Icons.settings_outlined, Icons.settings, 'Settings'),
    ];

    int selectedIndex = navItems.indexWhere((n) => location.startsWith(n.path));
    if (location.startsWith('/admin/orders/')) {
      selectedIndex = navItems.indexWhere((n) => n.path == BillingPaths.admin.queue);
    } else if (location == AppRoutes.adminTallySync) {
      selectedIndex = navItems.indexWhere((n) => n.path == AppRoutes.adminTallySettings);
    } else if (selectedIndex < 0) {
      selectedIndex = navItems.indexWhere((n) => n.path == AppRoutes.adminBrands);
    }

    return AdaptiveShell(
      navItems: navItems,
      selectedIndex: selectedIndex,
      roleLabel: 'Admin',
      mobileTitle: 'Jay Polymers',
      onSelectIndex: (i) => context.go(navItems[i].path),
      onSignOut: () async {
        await CounterBillingExitGuard.flushBestEffort();
        if (!context.mounted) return;
        await ref.read(authProvider.notifier).signOut();
        if (context.mounted) context.go(AppRoutes.login);
      },
      child: child,
    );
  }
}
