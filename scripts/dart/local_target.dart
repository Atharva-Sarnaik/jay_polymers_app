import 'dart:io';

import '../../jay_polymers_app/lib/core/config/build_target.dart';

// Legacy scripts may run only on a disposable local Supabase instance.
BuildTarget localTarget(Map<String, String> environment) {
  final target = BuildTarget(
    environment: environment['APP_ENV'] ?? '',
    url: environment['SUPABASE_URL'] ?? '',
    clientKey: environment['SUPABASE_ANON_KEY'] ?? '',
  );
  if (target.environment != 'local' ||
      target.url != 'http://127.0.0.1:54321' ||
      target.error != null) {
    throw StateError('Maintenance requires an explicit isolated local target.');
  }
  return target;
}

final _target = localTarget(Platform.environment);
String get supabaseUrl => _target.url;
String get supabaseKey => _target.clientKey;

({String email, String password}) localOperator(List<String> arguments) {
  if (arguments.isNotEmpty) {
    throw ArgumentError('Do not pass credentials as command-line arguments.');
  }
  // Validate the destination before reading operator credentials.
  localTarget(Platform.environment);
  final email = Platform.environment['JP_LOCAL_ADMIN_EMAIL']?.trim() ?? '';
  final password = Platform.environment['JP_LOCAL_ADMIN_PASSWORD'] ?? '';
  if (email.isEmpty || password.isEmpty) {
    throw StateError('Missing synthetic local operator credentials.');
  }
  return (email: email, password: password);
}
