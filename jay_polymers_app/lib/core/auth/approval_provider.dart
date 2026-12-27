import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'auth_provider.dart';
import '../supabase/supabase_client.dart';

enum AccountLifecycleState { pending, active, disabled, unknown }

final approvalLifecycleProvider =
    FutureProvider.autoDispose<AccountLifecycleState>((ref) async {
  final authState = ref.watch(authProvider);
  if (!authState.isAuthenticated) return AccountLifecycleState.unknown;

  final role = authState.role;
  final user = authState.user;

  if (user == null) return AccountLifecycleState.unknown;

  // When role claim is omitted (e.g., pending/disabled accounts from custom_access_token_hook),
  // resolve lifecycle directly from profiles & dealer_memberships without granting any role.
  if (role == null) {
    final prof = await supabase
        .from('profiles')
        .select('lifecycle_state')
        .eq('id', user.id)
        .maybeSingle();
    if (prof != null) {
      final pState = (prof['lifecycle_state'] as String? ?? '').toUpperCase();
      if (pState == 'PENDING') return AccountLifecycleState.pending;
      if (pState == 'DISABLED') return AccountLifecycleState.disabled;
    }

    final memberships = await supabase
        .from('dealer_memberships')
        .select('lifecycle_state, customers(lifecycle_state)')
        .eq('user_id', user.id);
    bool hasPending = false;
    bool hasDisabled = false;
    for (final raw in (memberships as List)) {
      final m = raw as Map<String, dynamic>;
      final mState = (m['lifecycle_state'] as String? ?? '').toUpperCase();
      final cState = ((m['customers'] as Map<String, dynamic>?)?['lifecycle_state'] as String? ?? '').toUpperCase();
      if (mState == 'PENDING' || cState == 'PENDING') hasPending = true;
      if (mState == 'DISABLED' || mState == 'REVOKED' || cState == 'DISABLED') hasDisabled = true;
    }
    if (hasPending) return AccountLifecycleState.pending;
    if (hasDisabled) return AccountLifecycleState.disabled;
    return AccountLifecycleState.unknown;
  }

  if (role == AppRole.customer) {
    final rows = await supabase
        .from('dealer_memberships')
        .select('lifecycle_state, customers(lifecycle_state)')
        .eq('user_id', user.id);

    final list = rows as List;
    if (list.isEmpty) {
      return AccountLifecycleState.unknown;
    }

    bool hasPending = false;
    bool hasDisabled = false;
    for (final raw in list) {
      final m = raw as Map<String, dynamic>;
      final mState = (m['lifecycle_state'] as String? ?? '').toUpperCase();
      final cust = m['customers'] as Map<String, dynamic>?;
      final cState = (cust?['lifecycle_state'] as String? ?? '').toUpperCase();
      if (mState == 'ACTIVE' && cState == 'ACTIVE') {
        return AccountLifecycleState.active;
      }
      if (mState == 'DISABLED' || mState == 'REVOKED' || cState == 'DISABLED') {
        hasDisabled = true;
      } else if (mState == 'PENDING' || cState == 'PENDING') {
        hasPending = true;
      }
    }
    if (hasPending) return AccountLifecycleState.pending;
    if (hasDisabled) return AccountLifecycleState.disabled;
    return AccountLifecycleState.unknown;
  } else {
    final data = await supabase
        .from('profiles')
        .select('lifecycle_state, is_active')
        .eq('id', user.id)
        .maybeSingle();
    if (data == null) return AccountLifecycleState.unknown;
    final state = (data['lifecycle_state'] as String? ?? '').toUpperCase();
    if (state == 'ACTIVE') return AccountLifecycleState.active;
    if (state == 'DISABLED') return AccountLifecycleState.disabled;
    if (state == 'PENDING') return AccountLifecycleState.pending;
    return AccountLifecycleState.unknown;
  }
});

final approvalStatusProvider = FutureProvider.autoDispose<bool>((ref) async {
  final state = await ref.watch(approvalLifecycleProvider.future);
  return state == AccountLifecycleState.active;
});
