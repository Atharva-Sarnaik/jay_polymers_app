import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'auth_provider.dart';
import '../supabase/supabase_client.dart';

final approvalStatusProvider = FutureProvider.autoDispose<bool>((ref) async {
  final authState = ref.watch(authProvider);
  if (!authState.isAuthenticated) return false;

  final role = authState.role;
  final user = authState.user;

  if (user == null || role == null) return false;

  if (role == AppRole.admin) return true; // Admins are always approved

  if (role == AppRole.customer) {
    final data = await supabase
        .from('customers')
        .select('is_active')
        .eq('id', user.id)
        .maybeSingle();

    return (data?['is_active'] as bool?) ?? false;
  } else {
    // Sales Rep or Accountant uses profiles table
    final data = await supabase
        .from('profiles')
        .select('is_active')
        .eq('id', user.id)
        .maybeSingle();

    return (data?['is_active'] as bool?) ?? false;
  }
});
