// ─────────────────────────────────────────────────────────────
// customer_shell.dart — Responsive layout for Customer
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/sync_indicator.dart';
import '../../shared/widgets/app_sidebar.dart';
import 'providers/customer_provider.dart';

class CustomerShell extends ConsumerWidget {
  final Widget child;
  const CustomerShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final customerAsync = ref.watch(currentCustomerProvider);
    final isDesktop = MediaQuery.of(context).size.width > 720;

    final navItems = [
      const AppNavItem(AppRoutes.customerCatalog, Icons.storefront_outlined, Icons.storefront, 'Catalog'),
      const AppNavItem(AppRoutes.customerCart, Icons.shopping_cart_outlined, Icons.shopping_cart, 'Cart'),
      const AppNavItem(AppRoutes.customerOrders, Icons.receipt_long_outlined, Icons.receipt_long, 'My Orders'),
    ];

    int selectedIndex = 0;
    if (location.startsWith(AppRoutes.customerCart)) selectedIndex = 1;
    if (location.startsWith(AppRoutes.customerOrders)) selectedIndex = 2;

    // Check for inactive customer
    if (customerAsync.hasValue && customerAsync.value != null && !customerAsync.value!.isActive) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
        appBar: AppBar(
          title: const Text('Jay Polymers'),
          actions: [
            IconButton(
              icon: const Icon(Icons.logout),
              onPressed: () async {
                await ref.read(authProvider.notifier).signOut();
                if (context.mounted) context.go(AppRoutes.login);
              },
            ),
          ],
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.hourglass_empty, size: 64, color: AppTheme.accentPrimary),
                const SizedBox(height: 24),
                Text(
                  'Account Pending Approval',
                  style: Theme.of(context).textTheme.displaySmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Your account has been registered but is waiting for admin verification.\nPlease check back later.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 16),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (isDesktop) {
      return Scaffold(
        body: Row(
          children: [
            AppSidebar(
              navItems: navItems,
              selectedIndex: selectedIndex,
              roleLabel: 'Customer',
              onTap: (i) => context.go(navItems[i].path),
              onSignOut: () async {
                await ref.read(authProvider.notifier).signOut();
                if (context.mounted) context.go(AppRoutes.login);
              },
              extraTopWidget: customerAsync.when(
                data: (customer) => customer == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Text(
                          'Hi, ${customer.name}',
                          style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.accentPrimary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
                error: (_, __) => const SizedBox.shrink(),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: child),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Jay Polymers'),
        actions: [
          customerAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
            error: (_, __) => const SizedBox.shrink(),
            data: (customer) => customer == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Center(
                      child: Text(
                        'Hi, ${customer.name}',
                        style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.accentPrimary),
                      ),
                    ),
                  ),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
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
