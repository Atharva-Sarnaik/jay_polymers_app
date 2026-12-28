import 'dart:convert';
import 'dart:io';

import '../lib/core/config/build_target.dart';

Map<String, String> releaseDefines(Map<String, String> env) {
  final target = BuildTarget(
    environment: 'production',
    url: env['CLIENT_URL'] ?? '',
    clientKey: env['CLIENT_KEY'] ?? '',
  );
  final error = target.error;
  if (error != null) throw StateError(error);
  return {
    'APP_ENV': target.environment,
    'SUPABASE_URL': target.url,
    'SUPABASE_ANON_KEY': target.clientKey,
  };
}

void main(List<String> args) {
  final defines = releaseDefines(Platform.environment);
  File(args.single).writeAsStringSync(jsonEncode(defines));
}
