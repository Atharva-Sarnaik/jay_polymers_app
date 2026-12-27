// ─────────────────────────────────────────────────────────────
// auth_provider.dart — Riverpod auth state + authoritative role
// ─────────────────────────────────────────────────────────────
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../supabase/supabase_client.dart';

// ── App role enum ─────────────────────────────────────────────

enum AppRole { admin, employee, accountant, customer }

extension AppRoleExt on AppRole {
  static AppRole? fromString(String? s) {
    switch (s?.trim().toLowerCase()) {
      case 'admin':
        return AppRole.admin;
      case 'employee':
        return AppRole.employee;
      case 'accountant':
        return AppRole.accountant;
      case 'customer':
        return AppRole.customer;
      default:
        return null;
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
    // Listen to Supabase auth stream and cancel on dispose
    final sub = supabase.auth.onAuthStateChange.listen((data) {
      final session = data.session;
      if (session != null) {
        final role = _resolveRole(session);
        state = AuthState(
          user: session.user,
          role: role,
        );
      } else {
        state = const AuthState();
      }
    });
    ref.onDispose(sub.cancel);

    // Initial state from current session
    final session = supabase.auth.currentSession;
    if (session != null) {
      return AuthState(
        user: session.user,
        role: _resolveRole(session),
      );
    }
    return const AuthState();
  }

  AppRole? _resolveRole(Session session) {
    // Authoritative JWT custom claim set by custom_access_token_hook first,
    // then appMetadata (admin-controlled, never userMetadata).
    final roleStr = _extractRoleFromJwt(session.accessToken) ??
        session.user.appMetadata['app_role'] as String?;
    return AppRoleExt.fromString(roleStr);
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
        final role = _resolveRole(session);
        state = AuthState(user: session.user, role: role);
        return role;
      }
      return null;
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<AppRole?> refreshSession() async {
    state = state.copyWith(isLoading: true);
    try {
      final res = await supabase.auth.refreshSession();
      final session = res.session;
      if (session != null) {
        final role = _resolveRole(session);
        state = AuthState(user: session.user, role: role);
        return role;
      }
      state = const AuthState();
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
