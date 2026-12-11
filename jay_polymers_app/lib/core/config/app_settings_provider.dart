import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/models/models.dart';
import '../supabase/supabase_client.dart';

final appSettingsProvider = FutureProvider.autoDispose<AppSettings>((ref) async {
  final data = await supabase.from('app_settings').select().limit(1).maybeSingle();
  if (data == null) return const AppSettings(id: '');
  return AppSettings.fromJson(data);
});
