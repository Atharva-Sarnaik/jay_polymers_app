import 'package:jay_polymers_app/core/supabase/operations_commands.dart';
// ─────────────────────────────────────────────────────────────
// signup_screen.dart — Account registration screen
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/supabase/supabase_client.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/app_buttons.dart';
import '../../shared/widgets/app_card.dart';

class SignUpScreen extends ConsumerStatefulWidget {
  const SignUpScreen({super.key});

  @override
  ConsumerState<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends ConsumerState<SignUpScreen> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _inviteTokenCtrl = TextEditingController();

  static const AppRole _selectedRole = AppRole.customer;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _passwordCtrl.dispose();
    _inviteTokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _signUp() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final trimmedName = _nameCtrl.text.trim();
      if (trimmedName.isEmpty) {
        setState(() => _error = 'Please enter your business or dealer name');
        return;
      }

      final trimmedEmail = _emailCtrl.text.trim();
      if (trimmedEmail.isEmpty) {
        setState(() => _error = 'Please enter your email address');
        return;
      }

      final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$');
      if (!emailRegex.hasMatch(trimmedEmail)) {
        setState(() => _error = 'Please enter a valid email address');
        return;
      }

      if (_passwordCtrl.text.length < 6) {
        setState(() => _error = 'Password must be at least 6 characters');
        return;
      }

      final roleStr = _selectedRole.name;
      final inviteToken = _inviteTokenCtrl.text.trim();

      final res = await supabase.auth.signUp(
        email: _emailCtrl.text.trim(),
        password: _passwordCtrl.text,
        data: {
          'app_role': roleStr,
          'full_name': _nameCtrl.text.trim(),
          'phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
          if (inviteToken.isNotEmpty) 'skip_auto_customer': true,
        },
      );

      if (res.user == null) {
        throw Exception('Sign up failed. Please try again.');
      }

      if (res.session != null) {
        if (inviteToken.isNotEmpty) {
          await OperationsCommands.acceptInvitationByToken(token: inviteToken);
          await ref.read(authProvider.notifier).refreshSession();
        } else {
          await supabase.rpc('register_customer_account', params: {
            'p_business_name': _nameCtrl.text.trim(),
            'p_phone': _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
          });
        }
      }

      if (res.session == null) {
        if (!mounted) return;
        await showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            backgroundColor: AppTheme.surfacePrimary,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: const Text('Check your email',
                style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 16)),
            content: const Text(
              'We sent a verification link to your email address.\n\n'
              'Important: After clicking the link, your browser may show an error if redirecting to localhost. You can safely ignore it!\n\n'
              'Return to this app and log in. An admin will then approve your account.',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 13, height: 1.4),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  context.go(AppRoutes.login);
                },
                child: const Text('OK',
                    style: TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        );
        return;
      }

      if (mounted) {
        context.go(AppRoutes.splash);
      }
    } on AuthException {
      setState(() => _error = 'Registration unavailable. Check your account details or contact the administrator. [AUTH-05]');
    } catch (e) {
      setState(() => _error = 'Unable to confirm the result. Refresh before trying again. [OPS-01]');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.pageBackground,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
          onPressed: () => context.go(AppRoutes.login),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AppCard(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Create Account',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Register for access to Jay Polymers portal',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppTheme.textSecondary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),

                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppTheme.accentTint,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.storefront_outlined, size: 18, color: AppTheme.accentPrimary),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Customer / Dealer Registration (Staff accounts are provisioned by your Admin)',
                            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _nameCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: 'Full Name *',
                      prefixIcon: Icon(Icons.person_outline_rounded, size: 18),
                    ),
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: 'Email Address *',
                      prefixIcon: Icon(Icons.email_outlined, size: 18),
                    ),
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _phoneCtrl,
                    keyboardType: TextInputType.phone,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: 'Phone Number',
                      prefixIcon: Icon(Icons.phone_outlined, size: 18),
                    ),
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _passwordCtrl,
                    obscureText: true,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: 'Password *',
                      prefixIcon: Icon(Icons.lock_outline_rounded, size: 18),
                    ),
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _inviteTokenCtrl,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                    decoration: const InputDecoration(
                      labelText: 'Invitation Token (Optional — for existing dealer/staff invite)',
                      prefixIcon: Icon(Icons.vpn_key_outlined, size: 18),
                    ),
                  ),
                  const SizedBox(height: 20),

                  if (_error != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEE2E2),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.errorRed.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: AppTheme.errorRed, fontSize: 12, fontWeight: FontWeight.w500),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  AppPrimaryButton(
                    label: 'Create Account',
                    isLoading: _loading,
                    onPressed: _signUp,
                  ),

                  const SizedBox(height: 14),
                  Center(
                    child: TextButton(
                      onPressed: () => context.go(AppRoutes.login),
                      child: const Text(
                        'Already have an account? Sign in',
                        style: TextStyle(
                          color: AppTheme.accentPrimary,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ),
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
