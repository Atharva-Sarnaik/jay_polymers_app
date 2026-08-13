import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../shared/models/models.dart';

/// Fetches the [Customer] record linked to the currently logged in user via their email address.
final currentCustomerProvider = FutureProvider.autoDispose<Customer?>((ref) async {
  final user = supabase.auth.currentUser;
  if (user == null || user.email == null) return null;

  try {
    final data = await supabase
        .from('customers')
        .select()
        .eq('email', user.email!)
        .maybeSingle();

    if (data == null) return null;
    return Customer.fromJson(data);
  } catch (e) {
    return null;
  }
});
