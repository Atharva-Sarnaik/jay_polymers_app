import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:go_router/go_router.dart';

import 'approval_provider.dart';
import 'auth_provider.dart';
import '../router/app_router.dart';
import '../theme/app_theme.dart';

class RequireApprovalWrapper extends ConsumerWidget {
  final Widget child;
  const RequireApprovalWrapper({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);

    // If the user is completely logged out (e.g. during a sign-out transition), 
    // don't show the pending approval screen, just wait for the router to push them to login.
    if (authState.user == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          context.go(AppRoutes.login);
        }
      });
      return const Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final role = ref.watch(roleProvider);
    // Admins don't need approval overlay
    if (role == AppRole.admin) return child;

    final approvalAsync = ref.watch(approvalStatusProvider);

    return approvalAsync.when(
      loading: () => const Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Center(child: Text('Error checking approval status: $e', style: const TextStyle(color: AppTheme.errorRed))),
      ),
      data: (isApproved) {
        if (isApproved) {
          return child;
        }

        return Scaffold(
          backgroundColor: AppTheme.pageBackground,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            actions: [
              IconButton(
                icon: const Icon(Icons.logout),
                onPressed: () => ref.read(authProvider.notifier).signOut(),
              ),
            ],
          ),
          body: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 400),
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: AppTheme.surfacePrimary,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.divider),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      color: AppTheme.warningOrange.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.hourglass_empty, color: AppTheme.warningOrange, size: 40),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Pending Approval',
                    style: Theme.of(context).textTheme.displayMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Your email has been successfully verified! As a final security step, your account is now waiting for administrator approval. You will gain full access to the portal once the admin reviews and accepts your request.',
                    style: Theme.of(context).textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
