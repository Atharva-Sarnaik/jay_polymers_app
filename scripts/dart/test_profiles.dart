import 'dart:io';
import 'package:supabase/supabase.dart';

void main() async {
  final supabaseUrl = Platform.environment['SUPABASE_URL'] ??
      (throw StateError('Missing SUPABASE_URL env var'));
  final serviceKey = Platform.environment['SUPABASE_SERVICE_ROLE_KEY'] ??
      (throw StateError('Missing SUPABASE_SERVICE_ROLE_KEY env var'));
  final supabase = SupabaseClient(supabaseUrl, serviceKey);

  final res = await supabase.from('profiles').select().limit(1);
  print(res);
}
