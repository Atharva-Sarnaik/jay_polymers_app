// ─────────────────────────────────────────────────────────────
// rep_shell.dart — Responsive layout for Sales Rep
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../shared/widgets/adaptive_shell.dart';
import '../../shared/widgets/app_sidebar.dart';

class RepShell extends ConsumerWidget {
  final Widget child;
  const RepShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).matchedLocation;

    final navItems = [
      const AppNavItem(AppRoutes.repCustomers, Icons.people_outline, Icons.people, 'Customers'),
      const AppNavItem(AppRoutes.repOrderHistory, Icons.receipt_long_outlined, Icons.receipt_long, 'My Orders'),
    ];

    int selectedIndex = navItems.indexWhere((n) => location.startsWith(n.path));
    if (selectedIndex < 0) selectedIndex = 0;

    return AdaptiveShell(
      navItems: navItems,
      selectedIndex: selectedIndex,
      roleLabel: 'Sales Rep',
      mobileTitle: 'Jay Polymers',
      onSelectIndex: (i) => context.go(navItems[i].path),
      onSignOut: () async {
        await ref.read(authProvider.notifier).signOut();
        if (context.mounted) context.go(AppRoutes.login);
      },
      child: child,
    );
  }
}
