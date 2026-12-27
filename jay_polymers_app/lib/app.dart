// ─────────────────────────────────────────────────────────────
// app.dart — Root MaterialApp.router
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/db/sync_service.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/config/app_config.dart';

class JayPolymersApp extends ConsumerStatefulWidget {
  const JayPolymersApp({super.key});

  @override
  ConsumerState<JayPolymersApp> createState() => _JayPolymersAppState();
}

class _JayPolymersAppState extends ConsumerState<JayPolymersApp> {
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
