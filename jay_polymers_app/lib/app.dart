// ─────────────────────────────────────────────────────────────
// app.dart — Root MaterialApp.router
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/db/sync_service.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/config/app_config.dart';
import 'core/updater/app_updater_service.dart';

class JayPolymersApp extends ConsumerStatefulWidget {
  const JayPolymersApp({super.key});

  @override
  ConsumerState<JayPolymersApp> createState() => _JayPolymersAppState();
}

class _JayPolymersAppState extends ConsumerState<JayPolymersApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final router = ref.read(routerProvider);
      AppUpdaterService.checkForUpdateOnStartup(
        router.routerDelegate.navigatorKey,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(syncAutoTriggerProvider);
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      routerConfig: router,
    );
  }
}
