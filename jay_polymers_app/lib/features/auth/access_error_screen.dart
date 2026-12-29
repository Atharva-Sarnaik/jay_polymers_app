import 'package:jay_polymers_app/core/supabase/operations_commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/approval_provider.dart';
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
  final _tokenCtrl = TextEditingController();
  String? _error;
  bool _redeeming = false;

  @override
  void dispose() {
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _redeemInvitation() async {
    final token = _tokenCtrl.text.trim();
    if (token.isEmpty) {
      setState(() => _error = 'Please enter an invitation token.');
      return;
    }
    setState(() {
      _redeeming = true;
      _error = null;
    });
    try {
      await OperationsCommands.acceptInvitationByToken(token: token);
      ref.invalidate(approvalLifecycleProvider);
      await ref.read(authProvider.notifier).refreshSession();
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Invitation unavailable. Ask the administrator to check it. [AUTH-01]');
      }
    } finally {
      if (mounted) setState(() => _redeeming = false);
    }
  }

  Future<void> _retry() async {
    setState(() => _error = null);
    try {
      ref.invalidate(approvalLifecycleProvider);
      final role = await ref.read(authProvider.notifier).refreshSession();
      if (!mounted) return;
      if (role == null) {
        setState(() => _error = 'Account is pending approval or has no active role assigned.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Access check unavailable. Reconnect and retry. [AUTH-02]');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = ref.watch(authProvider.select((s) => s.isLoading));
    final lifecycle = ref.watch(approvalLifecycleProvider).valueOrNull ?? AccountLifecycleState.unknown;

    final bool isPending = lifecycle == AccountLifecycleState.pending;
    final bool isDisabled = lifecycle == AccountLifecycleState.disabled;

    final IconData iconData = isPending
        ? Icons.hourglass_top_rounded
        : isDisabled
            ? Icons.block_rounded
            : Icons.verified_user_outlined;
    final Color iconBg = isDisabled ? const Color(0xFFFEE2E2) : AppTheme.statusPendingBg;
    final Color iconColor = isDisabled ? AppTheme.errorRed : AppTheme.statusPending;
    final String titleText = isPending
        ? 'Account Pending Approval'
        : isDisabled
            ? 'Account Access Disabled'
            : 'Access Verification Required';
    final String bodyText = isPending
        ? 'Your registration has been received and is awaiting administrator approval. Tap Retry once approved.'
        : isDisabled
            ? 'Your account access has been disabled or revoked by an administrator. Please sign out or contact your administrator.'
            : 'Your account role could not be verified or is awaiting administrator approval. Please retry or sign out.';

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
                      color: iconBg,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      iconData,
                      size: 32,
                      color: iconColor,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    titleText,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    bodyText,
                    style: const TextStyle(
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
                  const SizedBox(height: 16),
                  TextField(
                    controller: _tokenCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'Have an Invitation Token?',
                      prefixIcon: Icon(Icons.vpn_key_outlined, size: 18),
                    ),
                  ),
                  const SizedBox(height: 8),
                  AppSecondaryButton(
                    label: _redeeming ? 'Activating...' : 'Accept Invitation',
                    width: double.infinity,
                    isLoading: _redeeming,
                    onPressed: _redeeming ? null : _redeemInvitation,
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
