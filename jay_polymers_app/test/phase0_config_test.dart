import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/config/build_target.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/main.dart' as app;

const publicKey = 'sb_publishable_synthetic_test_only';
const local = 'http://127.0.0.1:54321';
const staging = 'https://abcdefghijklmnopqrst.supabase.co';
const production = 'https://${BuildTarget.protectedHost}';
const testTally = 'http://127.0.0.1:19000';

BuildTarget target(
  String env,
  String url, {
  String key = publicKey,
  String tally = '',
}) => BuildTarget(
  environment: env,
  url: url,
  clientKey: key,
  testTallyUrl: tally,
);

String legacyKey(String role, String ref) {
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'role': role, 'ref': ref})),
  );
  return 'header.$payload.signature';
}

void main() {
  if (AppConfig.target.environment.isEmpty) {
    testWidgets('missing configuration stops startup before sync', (
      tester,
    ) async {
      await app.main();
      await tester.pump();
      expect(find.textContaining('Setup required'), findsOneWidget);
    });
  }

  test('environments require distinct explicit origins', () {
    expect(target('local', local).error, isNull);
    expect(target('local', 'http://10.0.2.2:54321').error, isNull);
    expect(target('staging', staging).error, isNull);
    expect(target('production', production).error, isNull);
    for (final invalid in [
      target('', local),
      target('prod', production),
      target('staging', production),
      target('local', production),
      target('production', staging),
      target('production', local),
      target('staging', local),
      target('staging', '$staging/redirect'),
      target('staging', '$production.'),
      target('staging', 'https://user@abcdefghijklmnopqrst.supabase.co'),
      target('staging', 'https://abcdefghijklmnopqrst.supabase.co:8443'),
      target('local', 'http://127.0.0.1:9000'),
      target('local', ''),
    ]) {
      expect(invalid.error, isNotNull);
    }
  });

  test('reject privileged, missing and mismatched legacy keys', () {
    const ref = 'abcdefghijklmnopqrst';
    expect(
      target('staging', staging, key: legacyKey('anon', ref)).error,
      isNull,
    );
    for (final key in [
      '',
      'REPLACE_ME',
      'sb_secret_synthetic_test_only',
      'a...b',
      'a.!.c',
      legacyKey('service_role', ref),
      legacyKey('anon', 'other'),
    ]) {
      expect(target('staging', staging, key: key).error, isNotNull);
    }
  });

  test('only the protected production target opens legacy orders and cart', () {
    final prod = target('production', production);
    expect(prod.cartKey, 'active_cart_v1');
    expect(prod.databaseName, 'jay_polymers.db');
    final builds = [
      prod,
      target('staging', staging),
      target('local', local),
      target('staging', 'https://bbbbbbbbbbbbbbbbbbbb.supabase.co'),
      target('production', staging),
    ];
    expect(builds.map((t) => t.cartKey).toSet(), hasLength(builds.length));
    expect(builds.map((t) => t.databaseName).toSet(), hasLength(builds.length));
  });

  test(
    'Tally stays isolated unless explicitly targeting the local test port',
    () {
      final live = Uri.parse('http://localhost:9000');
      final sandbox = Uri.parse(testTally);
      expect(target('production', production).allowsTally(live), isTrue);
      expect(
        target('production', production, tally: testTally).error,
        isNotNull,
      );
      expect(target('local', local, tally: live.toString()).error, isNotNull);
      expect(target('local', local).allowsTally(sandbox), isFalse);
      final isolated = target('staging', staging, tally: testTally);
      expect(isolated.allowsTally(live), isFalse);
      expect(isolated.allowsTally(sandbox), isTrue);
      expect(isolated.allowsTally(Uri.parse('$testTally/path')), isFalse);
    },
  );

  test(
    'a nonproduction build never sends XML to the seeded live port',
    () async {
      var sent = 0;
      final result = await http.runWithClient(
        () => TallyClient.testConnection('http://localhost:9000', 'Sandbox'),
        () => MockClient((_) async {
          sent++;
          return http.Response('<ENVELOPE/>', 200);
        }),
      );
      expect(sent, 0);
      expect(result.connected, isFalse);
      expect(result.message, contains('blocked'));
    },
  );
}
