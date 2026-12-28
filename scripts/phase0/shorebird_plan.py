"""Strict fail-closed planner for Shorebird Android release vs patch workflows.

Never swallows CLI errors, malformed JSON, ambiguous releases, or Flutter
engine/version mismatches between an existing Shorebird release and a patch.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
from typing import Any

EXPECTED_SHOREBIRD_APP_ID = 'e96d4b55-26c6-49d9-9de3-f0cf928c23a4'
_VERSION_RE = re.compile(r'^\d+\.\d+\.\d+\+\d+$')


def parse_pubspec_version(pubspec_text: str) -> str:
    for line in pubspec_text.splitlines():
        match = re.match(r'^version:\s*(\S+)\s*$', line.strip())
        if match:
            ver = match.group(1).strip()
            if not _VERSION_RE.fullmatch(ver):
                raise ValueError(f'Invalid pubspec version format: {ver!r}')
            return ver
    raise ValueError('Could not find version: entry in pubspec.yaml')


def parse_shorebird_app_id(shorebird_yaml_text: str) -> str:
    for line in shorebird_yaml_text.splitlines():
        match = re.match(r'^app_id:\s*(\S+)\s*$', line.strip())
        if match:
            return match.group(1).strip()
    raise ValueError('Could not find app_id: entry in shorebird.yaml')


def _extract_releases_payload(raw_output: str) -> dict[str, Any]:
    text = (raw_output or '').strip()
    if not text:
        raise ValueError('Shorebird releases list returned empty output.')

    parsed_objects: list[dict[str, Any]] = []
    try:
        whole = json.loads(text)
    except json.JSONDecodeError:
        whole = None

    if isinstance(whole, dict):
        parsed_objects.append(whole)
    elif isinstance(whole, list):
        return {'releases': whole}
    else:
        for line in text.splitlines():
            stripped = line.strip()
            if not stripped.startswith('{'):
                continue
            try:
                obj = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise ValueError(f'Malformed JSON line from Shorebird CLI: {exc.msg}') from exc
            if isinstance(obj, dict):
                parsed_objects.append(obj)

    if len(parsed_objects) != 1:
        raise ValueError(
            f'Expected exactly one JSON object from Shorebird CLI, found {len(parsed_objects)}.'
        )
    return parsed_objects[0]


def parse_releases(raw_output: str, expected_app_id: str | None = None) -> list[dict[str, Any]]:
    payload = _extract_releases_payload(raw_output)
    data = payload.get('data', payload)
    if not isinstance(data, dict):
        raise ValueError('Shorebird JSON response has non-object data field.')

    app_id = data.get('app_id') or payload.get('app_id')
    if expected_app_id and app_id is not None and str(app_id).strip() != expected_app_id:
        raise ValueError(
            f'Shorebird app_id mismatch: expected {expected_app_id}, got {app_id}.'
        )

    releases = data.get('releases')
    if not isinstance(releases, list):
        raise ValueError('Shorebird JSON response is missing a valid releases array.')

    validated: list[dict[str, Any]] = []
    for idx, entry in enumerate(releases):
        if not isinstance(entry, dict):
            raise ValueError(f'Shorebird releases[{idx}] is not an object.')
        version = entry.get('version')
        if not isinstance(version, str) or not version.strip():
            raise ValueError(f'Shorebird releases[{idx}] is missing a valid version string.')
        validated.append(entry)
    return validated


def plan_action(
    *,
    mode: str,
    app_version: str,
    pinned_flutter_version: str,
    requested_flutter_version: str = '',
    expected_version: str = '',
    releases_exit_code: int,
    releases_output: str,
    app_id: str = EXPECTED_SHOREBIRD_APP_ID,
) -> dict[str, Any]:
    if mode not in ('auto', 'release', 'patch'):
        raise ValueError(f'Unsupported mode: {mode!r} (expected auto, release, or patch).')
    if not _VERSION_RE.fullmatch(app_version):
        raise ValueError(f'Invalid app version format: {app_version!r}')
    if expected_version.strip() and expected_version.strip() != app_version:
        raise ValueError(
            f'Version confirmation mismatch: expected {expected_version.strip()}, pubspec has {app_version}.'
        )
    if app_id != EXPECTED_SHOREBIRD_APP_ID:
        raise ValueError(
            f'Unexpected Shorebird app_id {app_id!r}; refusing to target a different app.'
        )
    if releases_exit_code != 0:
        raise ValueError(
            f'shorebird releases list failed with exit code {releases_exit_code}. '
            'Refusing to guess whether this version already exists.'
        )

    releases = parse_releases(releases_output, expected_app_id=app_id)
    matches = [r for r in releases if r['version'].strip() == app_version]
    if len(matches) > 1:
        raise ValueError(
            f'Ambiguous Shorebird release history: {len(matches)} releases match version {app_version}.'
        )

    existing = matches[0] if matches else None
    requested_sdk = requested_flutter_version.strip()

    if mode == 'release':
        if existing is not None:
            raise ValueError(
                f'Shorebird release {app_version} already exists. Use patch mode or bump pubspec.yaml version.'
            )
        if requested_sdk and requested_sdk != pinned_flutter_version:
            raise ValueError(
                f'New release must use pinned Flutter {pinned_flutter_version}, not {requested_sdk}.'
            )
        return {
            'action': 'release',
            'app_version': app_version,
            'flutter_version': pinned_flutter_version,
            'matched_existing': False,
        }

    if mode == 'patch' and existing is None:
        raise ValueError(
            f'Cannot patch Shorebird release {app_version}: release does not exist.'
        )

    if existing is None:
        # mode == 'auto', valid exit 0, valid JSON, explicitly absent
        if requested_sdk and requested_sdk != pinned_flutter_version:
            raise ValueError(
                f'New release must use pinned Flutter {pinned_flutter_version}, not {requested_sdk}.'
            )
        return {
            'action': 'release',
            'app_version': app_version,
            'flutter_version': pinned_flutter_version,
            'matched_existing': False,
        }

    # Existing release found -> patch compatibility check
    sdk_fields = [existing[key] for key in ('flutter_version', 'flutterVersion') if key in existing]
    if not sdk_fields or not all(isinstance(v, str) and v.strip() for v in sdk_fields):
        raise ValueError('Missing Flutter SDK metadata. Verify the release engine before patching.')
    release_sdk = sdk_fields[0].strip()
    if any(v.strip() != release_sdk for v in sdk_fields):
        raise ValueError('Conflicting Flutter SDK metadata for patch.')
    target_sdk = requested_sdk or pinned_flutter_version
    if target_sdk != release_sdk:
        raise ValueError(
            f'Flutter SDK mismatch for patch of {app_version}: existing release uses {release_sdk}, '
            f'but workflow requested {target_sdk}. Pass flutter_version={release_sdk} explicitly '
            'or create a new release version built with the pinned SDK.'
        )
    return {
        'action': 'patch',
        'app_version': app_version,
        'flutter_version': release_sdk,
        'matched_existing': True,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mode', required=True, choices=('auto', 'release', 'patch'))
    parser.add_argument('--pubspec', type=Path, required=True)
    parser.add_argument('--flutter-version-file', type=Path, required=True)
    parser.add_argument('--shorebird-yaml', type=Path, required=True)
    parser.add_argument('--releases-json', type=Path, required=True)
    parser.add_argument('--releases-exit-code', type=int, required=True)
    parser.add_argument('--requested-flutter-version', default='')
    parser.add_argument('--expected-version', default='')
    parser.add_argument('--github-output', type=Path)
    args = parser.parse_args()

    try:
        app_version = parse_pubspec_version(args.pubspec.read_text(encoding='utf-8'))
        pinned_sdk = args.flutter_version_file.read_text(encoding='utf-8').strip()
        app_id = parse_shorebird_app_id(args.shorebird_yaml.read_text(encoding='utf-8'))
        raw_releases = args.releases_json.read_text(encoding='utf-8', errors='replace')
        plan = plan_action(
            mode=args.mode,
            app_version=app_version,
            pinned_flutter_version=pinned_sdk,
            requested_flutter_version=args.requested_flutter_version,
            expected_version=args.expected_version,
            releases_exit_code=args.releases_exit_code,
            releases_output=raw_releases,
            app_id=app_id,
        )
    except (OSError, ValueError) as exc:
        print(f'Shorebird release plan rejected: {exc}', file=sys.stderr)
        return 1

    if args.github_output:
        with args.github_output.open('a', encoding='utf-8') as out:
            out.write(f"action={plan['action']}\n")
            out.write(f"app_version={plan['app_version']}\n")
            out.write(f"flutter_version={plan['flutter_version']}\n")
            out.write(f"matched_existing={'true' if plan['matched_existing'] else 'false'}\n")

    print(json.dumps(plan))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
