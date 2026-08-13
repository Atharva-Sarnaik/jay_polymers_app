import 'dart:io';
import 'package:supabase/supabase.dart';
import 'lib/core/config/app_config.dart';

void main() async {
  final supabase = SupabaseClient(AppConfig.supabaseUrl, AppConfig.supabaseAnonKey);

  print('Logging in as admin...');
  await supabase.auth.signInWithPassword(email: 'admin@test.com', password: 'password123');

  print('Fetching orders without line items...');
  
  // Find orders where line items count is 0
  final ordersRes = await supabase.from('orders').select('id, order_line_items(id)');
  final orders = ordersRes as List;
  
  final emptyOrders = orders.where((o) => (o['order_line_items'] as List).isEmpty).toList();
  print('Found ${emptyOrders.length} empty ghost orders.');

  for (final o in emptyOrders) {
    print('Deleting ghost order ${o['id']}...');
    await supabase.from('orders').delete().eq('id', o['id']);
  }
  
  print('Done! Cleaned up ghost orders.');
  exit(0);
}
