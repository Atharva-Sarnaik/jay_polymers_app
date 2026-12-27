import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/features/auth/login_screen.dart';
import 'package:jay_polymers_app/main.dart' as app;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../test/support/preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native startup reaches a signed-out local login', (tester) async {
    const target = AppConfig.target;
    expect(target.environment, 'local');
    expect(target.url, 'http://127.0.0.1:54321');
    expect(target.clientKey, 'sb_publishable_synthetic_test_only');
    // Never reuse a device session or a stored cart in this smoke test.
    resetTestPreferences();
    await app.main();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('LOCAL · Jay Polymers'), findsOneWidget);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(Supabase.instance.client.auth.currentSession, isNull);
  });
}
