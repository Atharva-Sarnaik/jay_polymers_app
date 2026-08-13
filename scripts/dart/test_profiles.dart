import 'package:supabase/supabase.dart';

void main() async {
  final supabase = SupabaseClient(
    'https://rhyayyhodpsrzmqnlhvi.supabase.co',
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTczODY0Mjk3NywiZXhwIjoyMDU0MjE4OTc3fQ.ZtY9z238H8-v_p7iM2H25GikTjVzY7V4QWbM4K_Zp0g'
  );

  final res = await supabase.from('profiles').select().limit(1);
  print(res);
}
