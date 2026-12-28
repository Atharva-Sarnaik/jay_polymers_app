import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/config/build_target.dart';

import '../tool/phase10_client_config.dart';

void main() {
  const env = {
    'CLIENT_URL': 'https://${BuildTarget.protectedHost}',
    'CLIENT_KEY': 'sb_publishable_1234567890abcdefgh',
    'OTHER_SECRET': 'never-embed',
  };
  test('only production client settings are embedded', () {
    expect(releaseDefines(env), {
      'APP_ENV': 'production',
      'SUPABASE_URL': env['CLIENT_URL'],
      'SUPABASE_ANON_KEY': env['CLIENT_KEY'],
    });
  });
  test('release rejects missing, local and privileged configuration', () {
    expect(() => releaseDefines({}), throwsStateError);
    expect(
      () => releaseDefines({...env, 'CLIENT_URL': 'http://localhost:54321'}),
      throwsStateError,
    );
    expect(
      () => releaseDefines({...env, 'CLIENT_KEY': 'sb_secret_example'}),
      throwsStateError,
    );
  });
}
