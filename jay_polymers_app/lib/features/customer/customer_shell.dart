import 'package:jay_polymers_app/core/supabase/operations_commands.dart';
// ─────────────────────────────────────────────────────────────
// customer_shell.dart — Responsive layout for Customer
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/approval_provider.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/models/models.dart';
import '../../shared/widgets/adaptive_shell.dart';
import '../../shared/widgets/app_sidebar.dart';
import '../../shared/widgets/app_card.dart';
import '../rep/providers/cart_provider.dart';
import 'providers/customer_provider.dart';

class CustomerShell extends ConsumerWidget {
  final Widget child;
  const CustomerShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final customerAsync = ref.watch(currentCustomerProvider);
    final membershipsAsync = ref.watch(activeDealerMembershipsProvider);
    final userId = ref.watch(authProvider.select((s) => s.user?.id));

    final navItems = [
      const AppNavItem(AppRoutes.customerCatalog, Icons.storefront_outlined, Icons.storefront, 'Catalog'),
      const AppNavItem(AppRoutes.customerCart, Icons.shopping_cart_outlined, Icons.shopping_cart, 'Cart'),
      const AppNavItem(AppRoutes.customerOrders, Icons.receipt_long_outlined, Icons.receipt_long, 'My Orders'),
      const AppNavItem(AppRoutes.customerBusinessDetails, Icons.business_outlined, Icons.business, 'Business'),
    ];

    int selectedIndex = 0;
    if (location.startsWith(AppRoutes.customerCart)) selectedIndex = 1;
    if (location.startsWith(AppRoutes.customerOrders)) selectedIndex = 2;
    if (location.startsWith(AppRoutes.customerBusinessDetails)) selectedIndex = 3;

    // Require explicit dealer selection when multiple active dealer memberships exist
    if (membershipsAsync.hasValue &&
        (membershipsAsync.value?.length ?? 0) > 1 &&
        customerAsync.hasValue &&
        customerAsync.value == null &&
        userId != null) {
      final dealers = membershipsAsync.value!;
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
        appBar: AppBar(
          title: const Text('Select Active Dealer'),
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
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Text(
                  'Multiple Dealer Accounts Linked',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Select which dealer account to view orders, credit, and invoices for:',
                  style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 16),
                for (final d in dealers)
                  AppCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    onTap: () {
                      ref.read(selectedDealerIdByUserProvider.notifier).state = (
                        userId: userId,
                        dealerId: d.id,
                      );
                    },
                    child: Row(
                      children: [
                        const Icon(Icons.storefront_outlined, color: AppTheme.accentPrimary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                              if (d.gstin != null && d.gstin!.isNotEmpty)
                                Text('GSTIN: ${d.gstin}', style: AppTheme.monoCodeSmall),
                            ],
                          ),
                        ),
                        const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: AppTheme.textMuted),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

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

    final customerName = customerAsync.valueOrNull?.name;
    return AdaptiveShell(
      navItems: navItems,
      selectedIndex: selectedIndex,
      roleLabel: 'Customer',
      mobileTitle: customerName != null ? 'Jay Polymers • $customerName' : 'Jay Polymers',
      onSelectIndex: (i) => context.go(navItems[i].path),
      onSignOut: () async {
        await ref.read(authProvider.notifier).signOut();
        if (context.mounted) context.go(AppRoutes.login);
      },
      extraTopWidget: customerAsync.when(
        data: (customer) => customer == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hi, ${customer.name}',
                      style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.accentPrimary, fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      children: [
                        if ((membershipsAsync.valueOrNull?.length ?? 0) > 1 && userId != null)
                          InkWell(
                            onTap: () => ref.read(selectedDealerIdByUserProvider.notifier).state = (
                              userId: userId,
                              dealerId: null,
                            ),
                            child: const Text('Switch Dealer', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary, decoration: TextDecoration.underline)),
                          ),
                        InkWell(
                          onTap: () => _showAcceptInviteDialog(context, ref),
                          child: const Text('Redeem Invite', style: TextStyle(fontSize: 11, color: AppTheme.accentPrimary, decoration: TextDecoration.underline)),
                        ),
                      ],
                    ),
                    Builder(builder: (context) {
                      final legacyItems = ref.watch(legacyCartPreviewProvider).valueOrNull ?? const [];
                      final dismissed = ref.watch(legacyCartDismissedProvider);
                      final dealers = membershipsAsync.valueOrNull ?? const <Customer>[];
                      if (legacyItems.isEmpty || dismissed || dealers.length <= 1) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: InkWell(
                          onTap: () => _showRecoverLegacyCartDialog(context, ref, legacyItems, dealers),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            decoration: BoxDecoration(
                              color: AppTheme.statusPendingBg,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Recover saved basket (${legacyItems.length} item(s))',
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.statusPending),
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
        loading: () => const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        error: (_, _) => const SizedBox.shrink(),
      ),
      child: child,
    );
  }

  void _showAcceptInviteDialog(BuildContext context, WidgetRef ref) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        title: const Text('Redeem Invitation Token', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'Invitation Token *'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final tok = ctrl.text.trim();
              if (tok.isEmpty) return;
              try {
                await OperationsCommands.acceptInvitationByToken(token: tok);
                ref.invalidate(activeDealerMembershipsProvider);
                ref.invalidate(currentCustomerProvider);
                ref.invalidate(approvalLifecycleProvider);
                await ref.read(authProvider.notifier).refreshSession();
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Invite error: $e'), backgroundColor: AppTheme.errorRed),
                  );
                }
              }
            },
            child: const Text('Accept'),
          ),
        ],
      ),
    );
  }

  void _showRecoverLegacyCartDialog(
    BuildContext context,
    WidgetRef ref,
    List<CartItem> items,
    List<Customer> dealers,
  ) {
    String? targetDealerId = ref.read(currentCustomerProvider).valueOrNull?.id;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          backgroundColor: AppTheme.surfacePrimary,
          title: const Text('Recover Previous Basket', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'A saved basket from an earlier app version was found. Choose which dealer account owns these items:',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 10),
                for (final item in items)
                  Text('• ${item.variant.name} × ${item.qty}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: dealers.any((d) => d.id == targetDealerId) ? targetDealerId : null,
                  decoration: const InputDecoration(labelText: 'Target Dealer *'),
                  items: dealers.map((d) => DropdownMenuItem(value: d.id, child: Text(d.name))).toList(),
                  onChanged: (v) => setState(() => targetDealerId = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                ref.read(legacyCartDismissedProvider.notifier).state = true;
                Navigator.pop(ctx);
              },
              child: const Text('Later'),
            ),
            ElevatedButton(
              onPressed: targetDealerId == null
                  ? null
                  : () async {
                      final ok = await ref.read(cartProvider.notifier).recoverLegacyCartToDealer(targetDealerId!);
                      ref.invalidate(legacyCartPreviewProvider);
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? 'Saved basket recovered to selected dealer.'
                                  : 'Could not recover basket (destination dealer already has a basket or membership changed).',
                            ),
                            backgroundColor: ok ? AppTheme.statusSuccess : AppTheme.errorRed,
                          ),
                        );
                      }
                    },
              child: const Text('Confirm Recovery'),
            ),
          ],
        ),
      ),
    );
  }
}
