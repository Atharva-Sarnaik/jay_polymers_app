import 'dart:convert';
import 'dart:io';

import '../../jay_polymers_app/lib/core/config/build_target.dart';

void main(List<String> args) {
  final values = jsonDecode(File(args.single).readAsStringSync()) as Map;
  final target = BuildTarget(
    environment: values['APP_ENV'] as String,
    url: values['SUPABASE_URL'] as String,
    clientKey: values['SUPABASE_ANON_KEY'] as String,
  );
  if (!target.isProduction || target.error != null) {
    stderr.writeln(
      'Invalid production environment, project or public client key.',
    );
    exitCode = 1;
  }
}
