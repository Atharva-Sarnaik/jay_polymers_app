import 'package:supabase/supabase.dart';
import 'local_target.dart';

void main() async {
  final supabase = SupabaseClient(supabaseUrl, supabaseKey);

  final res = await supabase.from('profiles').select().limit(1);
  print(res);
}
