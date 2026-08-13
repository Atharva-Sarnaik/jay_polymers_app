// ─────────────────────────────────────────────────────────────
// auth_provider.dart — Riverpod auth state + role
// ─────────────────────────────────────────────────────────────
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../supabase/supabase_client.dart';

// ── App role enum ─────────────────────────────────────────────

enum AppRole { admin, employee, accountant, customer }

extension AppRoleExt on AppRole {
  static AppRole fromString(String? s) {
    switch (s) {
      case 'admin':
        return AppRole.admin;
      case 'accountant':
        return AppRole.accountant;
      case 'customer':
        return AppRole.customer;
      default:
        return AppRole.employee;
    }
  }
}

// ── Auth state ────────────────────────────────────────────────

class AuthState {
  final User? user;
  final AppRole? role;
  final bool isLoading;

  const AuthState({this.user, this.role, this.isLoading = false});

  bool get isAuthenticated => user != null;

  AuthState copyWith({User? user, AppRole? role, bool? isLoading}) => AuthState(
        user: user ?? this.user,
        role: role ?? this.role,
        isLoading: isLoading ?? this.isLoading,
      );
}

// ── Auth notifier ─────────────────────────────────────────────

class AuthNotifier extends Notifier<AuthState> {
  @override
  AuthState build() {
    // Listen to Supabase auth stream
    supabase.auth.onAuthStateChange.listen((data) {
      final session = data.session;
      if (session != null) {
        print('===== AUTH STATE CHANGE =====');
        print('appMetadata: ${session.user.appMetadata}');
        print('userMetadata: ${session.user.userMetadata}');
        final roleStr = session.user.appMetadata['app_role'] as String? ?? 
            _extractRoleFromJwt(session.accessToken) ??
            session.user.userMetadata?['app_role'] as String? ??
            session.user.userMetadata?['role'] as String?;
        print('EXTRACTED ROLE: $roleStr');
        state = AuthState(
          user: session.user,
          role: AppRoleExt.fromString(roleStr),
        );
      } else {
        state = const AuthState();
      }
    });

    // Initial state from current session
    final session = supabase.auth.currentSession;
    if (session != null) {
      print('===== INITIAL AUTH STATE =====');
      print('appMetadata: ${session.user.appMetadata}');
      print('userMetadata: ${session.user.userMetadata}');
      final roleStr = session.user.appMetadata['app_role'] as String? ??
          _extractRoleFromJwt(session.accessToken) ??
          session.user.userMetadata?['app_role'] as String? ??
          session.user.userMetadata?['role'] as String?;
      print('EXTRACTED INITIAL ROLE: $roleStr');
      return AuthState(
        user: session.user,
        role: AppRoleExt.fromString(roleStr),
      );
    }
    return const AuthState();
  }

  // Extract app_role from JWT payload (base64-decoded)
  String? _extractRoleFromJwt(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = parts[1];
      final normalized = base64Url.normalize(payload);
      final decoded = utf8.decode(base64Url.decode(normalized));
      final Map<String, dynamic> map = jsonDecode(decoded);
      return map['app_role'] as String? ?? 
             (map['app_metadata'] as Map<String, dynamic>?)?['app_role'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<AppRole?> signIn({required String email, required String password}) async {
    state = state.copyWith(isLoading: true);
    try {
      final res = await supabase.auth.signInWithPassword(email: email, password: password);
      final session = res.session;
      if (session != null) {
        final roleStr = session.user.appMetadata['app_role'] as String? ?? 
            _extractRoleFromJwt(session.accessToken) ??
            session.user.userMetadata?['app_role'] as String? ??
            session.user.userMetadata?['role'] as String?;
        return AppRoleExt.fromString(roleStr);
      }
      return null;
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> signOut() async {
    await supabase.auth.signOut();
    state = const AuthState();
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);

/// Convenience: current user role
final roleProvider = Provider<AppRole?>((ref) => ref.watch(authProvider).role);
