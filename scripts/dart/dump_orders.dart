import 'dart:io';
import 'package:supabase/supabase.dart';
import 'lib/core/config/app_config.dart';

void main() async {
  final supabase = SupabaseClient(AppConfig.supabaseUrl, AppConfig.supabaseAnonKey);
  
  final ordersRes = await supabase.from('orders').select('id, created_at, status, order_line_items(id)');
  final orders = ordersRes as List;
  
  print('Total Orders: ${orders.length}');
  for (final o in orders) {
    final items = o['order_line_items'] as List;
    print('Order ID: ${o['id']}, Status: ${o['status']}, Date: ${o['created_at']}, Items: ${items.length}');
  }
  exit(0);
}
