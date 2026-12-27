import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/app_buttons.dart';
import '../../shared/widgets/app_card.dart';

class AccessErrorScreen extends ConsumerStatefulWidget {
  const AccessErrorScreen({super.key});

  @override
  ConsumerState<AccessErrorScreen> createState() => _AccessErrorScreenState();
}

class _AccessErrorScreenState extends ConsumerState<AccessErrorScreen> {
  String? _error;

  Future<void> _retry() async {
    setState(() => _error = null);
    try {
      final role = await ref.read(authProvider.notifier).refreshSession();
      if (!mounted) return;
      if (role == null) {
        setState(() => _error = 'Account is pending approval or has no active role assigned.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Could not refresh access: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = ref.watch(authProvider.select((s) => s.isLoading));

    return Scaffold(
      backgroundColor: AppTheme.pageBackground,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AppCard(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: AppTheme.statusPendingBg,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Icon(
                      Icons.verified_user_outlined,
                      size: 32,
                      color: AppTheme.statusPending,
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'Access Verification Required',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Your account role could not be verified or is awaiting administrator approval. Please retry or sign out.',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppTheme.textSecondary,
                      height: 1.4,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: const TextStyle(fontSize: 12, color: AppTheme.errorRed),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 22),
                  AppPrimaryButton(
                    label: isLoading ? 'Checking...' : 'Retry Access Check',
                    icon: Icons.refresh_rounded,
                    width: double.infinity,
                    isLoading: isLoading,
                    onPressed: _retry,
                  ),
                  const SizedBox(height: 10),
                  AppSecondaryButton(
                    label: 'Sign Out',
                    icon: Icons.logout_rounded,
                    width: double.infinity,
                    onPressed: () async {
                      await ref.read(authProvider.notifier).signOut();
                      if (context.mounted) context.go(AppRoutes.login);
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
