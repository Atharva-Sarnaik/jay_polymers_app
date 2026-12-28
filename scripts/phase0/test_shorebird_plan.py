import json
import unittest

from shorebird_plan import (
    EXPECTED_SHOREBIRD_APP_ID,
    parse_pubspec_version,
    parse_releases,
    parse_shorebird_app_id,
    plan_action,
)


class ShorebirdPlanTests(unittest.TestCase):
    def _json(self, releases, app_id=EXPECTED_SHOREBIRD_APP_ID):
        return json.dumps({'data': {'app_id': app_id, 'releases': releases}})

    def test_parses_pubspec_and_shorebird_yaml(self):
        self.assertEqual(parse_pubspec_version('name: app\nversion: 1.0.3+3\n'), '1.0.3+3')
        self.assertEqual(
            parse_shorebird_app_id(f'app_id: {EXPECTED_SHOREBIRD_APP_ID}\nauto_update: true\n'),
            EXPECTED_SHOREBIRD_APP_ID,
        )
        with self.assertRaises(ValueError):
            parse_pubspec_version('version: 1.0.3')

    def test_cli_failure_fails_closed(self):
        with self.assertRaises(ValueError) as ctx:
            plan_action(
                mode='auto',
                app_version='1.0.3+3',
                pinned_flutter_version='3.50.4',
                releases_exit_code=1,
                releases_output=self._json([]),
            )
        self.assertIn('exit code 1', str(ctx.exception))

    def test_malformed_empty_or_wrong_app_json_fails_closed(self):
        for bad in (
            '',
            'not json',
            '{"data": {}}',
            '{"data": {"releases": "bad"}}',
            '{"data": {"releases": [123]}}',
            '{"data": {"releases": [{}]}}',
            self._json([], app_id='00000000-0000-0000-0000-000000000000'),
        ):
            with self.subTest(raw=bad), self.assertRaises(ValueError):
                plan_action(
                    mode='auto',
                    app_version='1.0.3+3',
                    pinned_flutter_version='3.50.4',
                    releases_exit_code=0,
                    releases_output=bad,
                )

    def test_auto_chooses_release_only_on_valid_absence(self):
        plan = plan_action(
            mode='auto',
            app_version='1.0.4+4',
            pinned_flutter_version='3.50.4',
            releases_exit_code=0,
            releases_output=self._json([{'version': '1.0.3+3', 'flutter_version': '3.38.5'}]),
        )
        self.assertEqual(plan['action'], 'release')
        self.assertEqual(plan['flutter_version'], '3.50.4')
        self.assertFalse(plan['matched_existing'])

    def test_patch_requires_verified_sdk_even_with_override(self):
        for mode in ('auto', 'patch'):
            for meta in ({}, {'flutter_version': None}, {'flutterVersion': ' '},
                         {'flutter_version': '3.50.4', 'flutterVersion': '3.38.5'}):
                for requested in ('', '3.50.4'):
                    with self.subTest(mode=mode, meta=meta, requested=requested), self.assertRaises(ValueError):
                        plan_action(mode=mode, app_version='1.0.3+3', pinned_flutter_version='3.50.4',
                                    requested_flutter_version=requested, releases_exit_code=0,
                                    releases_output=self._json([{'version': '1.0.3+3', **meta}]))

    def test_patch_enforces_flutter_engine_compatibility(self):
        releases = self._json([{'version': '1.0.3+3', 'flutter_version': '3.38.5'}])
        with self.assertRaises(ValueError) as ctx:
            plan_action(
                mode='auto',
                app_version='1.0.3+3',
                pinned_flutter_version='3.50.4',
                releases_exit_code=0,
                releases_output=releases,
            )
        self.assertIn('3.38.5', str(ctx.exception))

        # Explicit matching flutter_version permits patching legacy release
        plan = plan_action(
            mode='patch',
            app_version='1.0.3+3',
            pinned_flutter_version='3.50.4',
            requested_flutter_version='3.38.5',
            releases_exit_code=0,
            releases_output=releases,
        )
        self.assertEqual(plan['action'], 'patch')
        self.assertEqual(plan['flutter_version'], '3.38.5')

    def test_duplicate_releases_and_invalid_mode_transitions_fail(self):
        dupes = self._json([
            {'version': '1.0.3+3', 'flutter_version': '3.50.4'},
            {'version': '1.0.3+3', 'flutter_version': '3.50.4'},
        ])
        with self.assertRaises(ValueError):
            plan_action(
                mode='auto',
                app_version='1.0.3+3',
                pinned_flutter_version='3.50.4',
                releases_exit_code=0,
                releases_output=dupes,
            )

        existing = self._json([{'version': '1.0.3+3', 'flutter_version': '3.50.4'}])
        with self.assertRaises(ValueError):
            plan_action(
                mode='release',
                app_version='1.0.3+3',
                pinned_flutter_version='3.50.4',
                releases_exit_code=0,
                releases_output=existing,
            )

        with self.assertRaises(ValueError):
            plan_action(
                mode='patch',
                app_version='1.0.4+4',
                pinned_flutter_version='3.50.4',
                releases_exit_code=0,
                releases_output=existing,
            )

    def test_expected_version_confirmation_and_app_id_guard(self):
        releases = self._json([])
        with self.assertRaises(ValueError):
            plan_action(
                mode='release',
                app_version='1.0.4+4',
                pinned_flutter_version='3.50.4',
                expected_version='1.0.3+3',
                releases_exit_code=0,
                releases_output=releases,
            )
        with self.assertRaises(ValueError):
            plan_action(
                mode='release',
                app_version='1.0.4+4',
                pinned_flutter_version='3.50.4',
                releases_exit_code=0,
                releases_output=releases,
                app_id='other-app-id',
            )

    def test_handles_cli_prefix_lines_around_single_json_object(self):
        raw = 'Checking releases...\n' + self._json([{'version': '1.0.3+3', 'flutter_version': '3.50.4'}]) + '\n'
        parsed = parse_releases(raw, expected_app_id=EXPECTED_SHOREBIRD_APP_ID)
        self.assertEqual(len(parsed), 1)
        self.assertEqual(parsed[0]['version'], '1.0.3+3')


if __name__ == '__main__':
    unittest.main()
