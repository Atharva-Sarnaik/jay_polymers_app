// ─────────────────────────────────────────────────────────────
// app.dart — Root MaterialApp.router
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/auth/approval_provider.dart';
import 'core/auth/auth_provider.dart';
import 'core/db/sync_service.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/config/app_config.dart';
import 'features/customer/providers/customer_provider.dart';

class JayPolymersApp extends ConsumerStatefulWidget {
  const JayPolymersApp({super.key});

  @override
  ConsumerState<JayPolymersApp> createState() => _JayPolymersAppState();
}

class _JayPolymersAppState extends ConsumerState<JayPolymersApp> with WidgetsBindingObserver {
  bool _refreshingForeground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _handleForegroundResume();
    }
  }

  Future<void> _handleForegroundResume() async {
    if (_refreshingForeground || !ref.read(authProvider).isAuthenticated) return;
    _refreshingForeground = true;
    try {
      await ref.read(authProvider.notifier).refreshSession();
      if (!mounted) return;
      ref.invalidate(approvalLifecycleProvider);
      ref.invalidate(activeDealerMembershipsProvider);
      ref.invalidate(currentCustomerProvider);
      ref.read(syncServiceProvider).syncPendingOrders();
    } catch (_) {
      // Preserve current session and local offline baskets on temporary network errors.
    } finally {
      _refreshingForeground = false;
    }
  }
  @override
  Widget build(BuildContext context) {
    ref.watch(syncAutoTriggerProvider);
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      builder: (context, child) => Column(
        children: [
          Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: SafeArea(
              bottom: false,
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  '${AppConfig.target.environment.toUpperCase()} · ${AppConfig.companyName}',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            ),
          ),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: child!,
            ),
          ),
        ],
      ),
      routerConfig: router,
    );
  }
}
