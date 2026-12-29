"""Read APK metadata and signatures offline without installing anything."""
from __future__ import annotations

import argparse
import os
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys

PACKAGE = 'com.jaypolymers.jay_polymers_app'

_PACKAGE_LINE_RE = re.compile(r'^package:\s+(.+)$', re.M)
_NAME_RE = re.compile(r"""(?:^|\s)name=(?:'([^']*)'|"([^"]*)"|([^\s'"]+))""")
_VERSION_CODE_RE = re.compile(r"""(?:^|\s)versionCode=(?:'([^']*)'|"([^"]*)"|([^\s'"]+))""")
_SIGNER_DIGEST_RE = re.compile(
    r'^\s*Signer(?:\s*\([^)]*\))?\s+#\d+(?:\s*\([^)]*\))?\s+certificate\s+SHA-?256\s+digest:\s*(\S.*?)\s*$',
    re.M | re.I,
)
_HEX64_RE = re.compile(r'^[0-9a-f]{64}$')
_COLON_HEX32_RE = re.compile(r'^[0-9a-f]{2}(?::[0-9a-f]{2}){31}$')
_VERSION_DIR_RE = re.compile(r'^\d+(?:\.\d+)*(?:[-+].*)?$')
_PACKAGE_ID_RE = re.compile(r'^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+$')


@dataclass(frozen=True)
class Apk:
    package: str
    version: int
    signers: frozenset[str]
    debug: bool


def _normalize_digest(raw: str) -> str | None:
    candidate = raw.strip().lower()
    if _HEX64_RE.fullmatch(candidate):
        return candidate
    if _COLON_HEX32_RE.fullmatch(candidate):
        return candidate.replace(':', '')
    return None


def _parse_version_key(name: str) -> tuple[int, ...]:
    nums = re.findall(r'\d+', name)
    return tuple(int(n) for n in nums) if nums else (0,)


def _tool_filename(base: str, platform: str | None = None) -> str:
    plat = sys.platform if platform is None else platform
    return f'{base}.exe' if plat == 'win32' else base


def resolve_android_tools(
    tools_dir: Path,
    *,
    platform: str | None = None,
) -> tuple[Path, str, Path]:
    """Return (badging_binary, tool_kind, apksigner_jar) for a build-tools dir."""
    if not tools_dir.is_dir():
        raise FileNotFoundError(f'Android build-tools directory not found: {tools_dir}')
    apksigner_jar = tools_dir / 'lib' / 'apksigner.jar'
    if not apksigner_jar.is_file():
        raise FileNotFoundError(f'Missing apksigner.jar in {tools_dir / "lib"}')
    for tool_name in ('aapt', 'aapt2'):
        candidate = tools_dir / _tool_filename(tool_name, platform=platform)
        if candidate.is_file():
            return candidate, tool_name, apksigner_jar
    raise FileNotFoundError(f'Missing aapt or aapt2 executable in {tools_dir}')


def select_build_tools(
    path: Path,
    *,
    platform: str | None = None,
) -> Path:
    """Validate a build-tools version dir, or pick the newest valid version child."""
    if not path.is_dir():
        raise FileNotFoundError(f'Android build-tools path does not exist: {path}')
    try:
        resolve_android_tools(path, platform=platform)
        return path
    except FileNotFoundError:
        pass

    valid: list[tuple[tuple[int, ...], str, Path]] = []
    for child in path.iterdir():
        if not child.is_dir() or not _VERSION_DIR_RE.match(child.name):
            continue
        try:
            resolve_android_tools(child, platform=platform)
            valid.append((_parse_version_key(child.name), child.name, child))
        except FileNotFoundError:
            continue
    if not valid:
        raise FileNotFoundError(
            f'No Android build-tools version under {path} contains both aapt/aapt2 and lib/apksigner.jar'
        )
    valid.sort(key=lambda item: (item[0], item[1]))
    return valid[-1][2]


def parse_package(badging: str, certificates: str) -> Apk:
    norm_badging = badging.replace('\r\n', '\n').replace('\r', '\n')
    norm_certs = certificates.replace('\r\n', '\n').replace('\r', '\n')

    pkg_match = _PACKAGE_LINE_RE.search(norm_badging)
    if not pkg_match:
        raise ValueError('Missing package metadata line in APK badging output')
    pkg_fields = pkg_match.group(1)

    name_match = _NAME_RE.search(pkg_fields)
    pkg_name = next((g for g in name_match.groups() if g is not None), '').strip() if name_match else ''
    if not pkg_name or not _PACKAGE_ID_RE.fullmatch(pkg_name):
        raise ValueError('Missing or invalid package name in APK badging output')

    ver_match = _VERSION_CODE_RE.search(pkg_fields)
    ver_raw = next((g for g in ver_match.groups() if g is not None), '').strip() if ver_match else ''
    if not ver_raw.isdigit():
        raise ValueError('Missing or invalid integer versionCode in APK badging output')
    version_code = int(ver_raw)
    if version_code <= 0:
        raise ValueError('APK versionCode must be a positive integer')

    raw_digests = _SIGNER_DIGEST_RE.findall(norm_certs)
    if not raw_digests:
        raise ValueError('Missing signing certificate SHA-256 evidence in apksigner output')

    signers: set[str] = set()
    for raw in raw_digests:
        normalized = _normalize_digest(raw)
        if normalized is None:
            raise ValueError('Malformed SHA-256 signing certificate digest in apksigner output')
        signers.add(normalized)

    debug = (
        re.search(r'^\s*application-debuggable\s*$', norm_badging, re.M | re.I) is not None
        or 'cn=android debug' in norm_certs.lower()
    )
    return Apk(pkg_name, version_code, frozenset(signers), debug)


def _sanitize_error_detail(text: str, limit: int = 300) -> str:
    clean = ' '.join((text or '').strip().split())
    if not clean:
        return 'no diagnostic output'
    return clean[:limit]


def inspect_apk(tools: Path, apk: Path) -> Apk:
    if not apk.is_file():
        raise FileNotFoundError(f'APK file not found: {apk}')
    selected = select_build_tools(tools)
    badging_bin, tool_kind, apksigner_jar = resolve_android_tools(selected)

    def run_stage(stage: str, *args: str) -> str:
        res = subprocess.run(
            list(args),
            capture_output=True,
            text=True,
            encoding='utf-8',
            errors='replace',
            check=False,
            timeout=90,
        )
        if res.returncode != 0:
            detail = _sanitize_error_detail(res.stderr or res.stdout)
            raise ValueError(f'{stage} failed (exit {res.returncode}): {detail}')
        return res.stdout

    signatures = run_stage(
        'apksigner signature verification',
        'java',
        '-jar',
        str(apksigner_jar),
        'verify',
        '--print-certs',
        str(apk),
    )
    badging = run_stage(
        f'{tool_kind} dump badging',
        str(badging_bin),
        'dump',
        'badging',
        str(apk),
    )
    return parse_package(badging, signatures)


def check(candidate: Apk, installed: Apk | None = None) -> None:
    if installed is None:
        if candidate.package != PACKAGE + '.local':
            raise ValueError('Local test APK does not have the isolated package ID')
        return
    if installed.package != PACKAGE or candidate.package != PACKAGE:
        raise ValueError('Application IDs do not match the expected client package')
    if installed.debug or candidate.debug:
        raise ValueError('Debug build or debug certificate requires a separate migration review')
    if candidate.signers != installed.signers:
        raise ValueError('Different signing certificates require an explicit upgrade review')
    if candidate.version <= installed.version:
        raise ValueError('Candidate version code must increase for a release')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-tools', required=True, type=Path)
    parser.add_argument('--candidate', required=True, type=Path)
    parser.add_argument('--installed', type=Path, help='Existing client APK for upgrade review')
    parser.add_argument('--signer', help='Verified installed release certificate SHA-256')
    parser.add_argument('--previous-version', type=int)
    args = parser.parse_args()
    try:
        candidate = inspect_apk(args.build_tools, args.candidate)
        installed = inspect_apk(args.build_tools, args.installed) if args.installed else None
        if args.signer is not None or args.previous_version is not None:
            digest = (args.signer or '').lower().replace(':', '')
            if installed or not re.fullmatch('[0-9a-f]{64}', digest) or not args.previous_version or args.previous_version < 1:
                raise ValueError('Supply the installed production certificate and positive version code')
            installed = Apk(PACKAGE, args.previous_version, frozenset([digest]), False)
        check(candidate, installed)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        if os.environ.get('GITHUB_ACTIONS') == 'true':
            message = _sanitize_error_detail(str(error)).replace('%', '%25')
            print(f'::error title=Android APK verification::{message}')
            summary = os.environ.get('GITHUB_STEP_SUMMARY')
            if summary:
                with open(summary, 'a', encoding='utf-8') as report:
                    report.write(f'Android APK verification failed. {message}\n')
        parser.exit(1, f'Android check stopped. {error}\n')
    print(f'Checked {candidate.package}, version {candidate.version}.')
    if installed:
        print('Package and signing identities match. Spare-device upgrade still required.')
