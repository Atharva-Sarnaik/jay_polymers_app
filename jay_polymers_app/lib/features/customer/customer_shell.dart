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
import '../../shared/widgets/app_card.dart';
import 'providers/customer_provider.dart';

class CustomerShell extends ConsumerWidget {
  final Widget child;
  const CustomerShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final customerAsync = ref.watch(currentCustomerProvider);
    final isDesktop = MediaQuery.of(context).size.width >= 800;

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
              icon: const Icon(Icons.logout_outlined, size: 20),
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
            child: AppCard(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: AppTheme.statusPendingBg,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.hourglass_empty_rounded, size: 28, color: AppTheme.statusPending),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Account Pending Approval',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Your account has been registered and is waiting for admin verification.\nPlease check back later.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppTheme.textSecondary, fontSize: 13, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (isDesktop) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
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
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Text(
                          'Hi, ${customer.name}',
                          style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.accentPrimary, fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
                error: (_, __) => const SizedBox.shrink(),
              ),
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
            padding: EdgeInsets.only(right: 4),
            child: Center(child: SyncIndicator()),
          ),
          customerAsync.when(
            loading: () => const SizedBox.shrink(),
            error: (_, __) => const SizedBox.shrink(),
            data: (customer) => customer == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Center(
                      child: Text(
                        customer.name,
                        style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textPrimary, fontSize: 13),
                      ),
                    ),
                  ),
          ),
          IconButton(
            icon: const Icon(Icons.logout_outlined, size: 20),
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
