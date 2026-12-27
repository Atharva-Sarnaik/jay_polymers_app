import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/models/models.dart';
import '../supabase/supabase_client.dart';

final appSettingsProvider = FutureProvider.autoDispose<AppSettings>((ref) async {
  final rows = await supabase.from('app_settings').select().limit(2) as List;
  if (rows.isEmpty) {
    throw StateError('Business settings are missing. Contact an administrator.');
  }
  if (rows.length > 1) {
    throw StateError('Ambiguous business settings (multiple rows found). Contact an administrator.');
  }
  return AppSettings.fromJson(rows.first as Map<String, dynamic>);
});
