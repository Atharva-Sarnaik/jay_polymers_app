import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../shared/models/models.dart';

/// Fetches the [Customer] record linked to the currently logged-in user by ID.
final currentCustomerProvider = FutureProvider.autoDispose<Customer?>((ref) async {
  final user = supabase.auth.currentUser;
  if (user == null) return null;

  final data = await supabase
      .from('customers')
      .select()
      .eq('id', user.id)
      .maybeSingle();

  if (data == null) return null;
  return Customer.fromJson(data);
});
