import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/updater/app_updater_service.dart';

void main() {
  group('AppReleaseManifest', () {
    test('parses valid manifest json and detects newer build', () {
      final manifest = AppReleaseManifest.fromJson({
        'build_number': 5,
        'version_name': '1.0.5',
        'apk_url': 'https://example.supabase.co/storage/v1/object/public/app-releases/app.apk',
        'release_notes': 'Bug fixes',
      });

      expect(manifest.buildNumber, 5);
      expect(manifest.versionName, '1.0.5');
      expect(manifest.isNewerThan(4), isTrue);
      expect(manifest.isNewerThan(5), isFalse);
      expect(manifest.isNewerThan(6), isFalse);
    });

    test('returns false when apk_url is empty', () {
      final manifest = AppReleaseManifest.fromJson({
        'build_number': 10,
        'version_name': '1.0.10',
        'apk_url': '',
      });

      expect(manifest.isNewerThan(1), isFalse);
    });
  });
}
