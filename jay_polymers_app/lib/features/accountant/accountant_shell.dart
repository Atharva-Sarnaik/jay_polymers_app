// ─────────────────────────────────────────────────────────────
// accountant_shell.dart — Responsive layout for Accountant
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import 'screens/counter_billing_screen.dart' show CounterBillingExitGuard;
import '../../shared/widgets/adaptive_shell.dart';
import '../../shared/widgets/app_sidebar.dart';

class AccountantShell extends ConsumerWidget {
  final Widget child;
  const AccountantShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).matchedLocation;

    final navItems = [
      const AppNavItem(AppRoutes.accountantQueue, Icons.inbox_outlined, Icons.inbox, 'Queue'),
      const AppNavItem(AppRoutes.accountantNewBill, Icons.point_of_sale_outlined, Icons.point_of_sale, 'New Bill'),
      const AppNavItem(AppRoutes.accountantDashboard, Icons.analytics_outlined, Icons.analytics, 'Overview'),
      const AppNavItem(AppRoutes.accountantBrands, Icons.category_outlined, Icons.category, 'Catalog'),
      const AppNavItem(AppRoutes.accountantTallySettings, Icons.sync_alt_outlined, Icons.sync_alt, 'Tally'),
      const AppNavItem(AppRoutes.accountantSettings, Icons.settings_outlined, Icons.settings, 'Settings'),
    ];

    int selectedIndex = navItems.indexWhere((n) => location.startsWith(n.path));
    if (selectedIndex < 0) selectedIndex = 0;

    return AdaptiveShell(
      navItems: navItems,
      selectedIndex: selectedIndex,
      roleLabel: 'Accountant',
      mobileTitle: 'Jay Polymers — Accounts',
      onSelectIndex: (i) => context.go(navItems[i].path),
      onSignOut: () async {
        await CounterBillingExitGuard.flushBestEffort();
        await ref.read(authProvider.notifier).signOut();
        if (context.mounted) context.go(AppRoutes.login);
      },
      child: child,
    );
  }
}
