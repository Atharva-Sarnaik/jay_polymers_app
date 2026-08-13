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

  try {
    if (role == AppRole.customer) {
      if (user.email == null) return false;
      final data = await supabase
          .from('customers')
          .select('is_active')
          .eq('email', user.email!)
          .maybeSingle();
          
      if (data == null) {
        // Automatically create the pending customer row 
        // since we couldn't do it during signup (session was null)
        await supabase.from('customers').insert({
          'id': user.id,
          'name': user.userMetadata?['full_name'] ?? 'Unknown',
          'email': user.email,
          'phone': user.userMetadata?['phone'],
          'is_active': false,
        });
        return false;
      }
      return (data['is_active'] as bool?) ?? false;
    } else {
      // Sales Rep or Accountant uses profiles table
      final data = await supabase
          .from('profiles')
          .select('is_active')
          .eq('id', user.id)
          .maybeSingle();
          
      if (data == null) {
        // Automatically create the pending profile row
        await supabase.from('profiles').insert({
          'id': user.id,
          'full_name': user.userMetadata?['full_name'] ?? 'Unknown',
          'role': role.name,
          'is_active': false,
        });
        return false;
      }
      return (data['is_active'] as bool?) ?? false;
    }
  } catch (e) {
    // If column doesn't exist or RLS blocks, assume false
    return false;
  }
});
