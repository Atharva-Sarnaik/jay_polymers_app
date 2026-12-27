import 'dart:io';

import '../../jay_polymers_app/lib/core/config/build_target.dart';
import '../dart/local_target.dart';

// No database or HTTP client. Test the exact guard used by the legacy tools.
void main() {
  const protected = 'https://${BuildTarget.protectedHost}';
  for (final (env, url, expected) in [
    ('', '', false),
    ('staging', 'https://abcdefghijklmnopqrst.supabase.co', false),
    ('production', protected, false),
    ('local', protected, false),
    ('local', 'http://127.0.0.1:54321', true),
  ]) {
    var allowed = false;
    try {
      localTarget({
        'APP_ENV': env,
        'SUPABASE_URL': url,
        'SUPABASE_ANON_KEY': 'sb_publishable_synthetic_test_only',
      });
      allowed = true;
    } on StateError {
      allowed = false;
    }
    if (allowed != expected) {
      throw StateError('Unexpected maintenance target result for $env');
    }
  }
  stdout.writeln('Maintenance target checks passed.');
}
