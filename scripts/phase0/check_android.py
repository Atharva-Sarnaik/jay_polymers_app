"""Read APK metadata and signatures offline without installing anything."""
import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys

PACKAGE = 'com.jaypolymers.jay_polymers_app'


@dataclass(frozen=True)
class Apk:
    package: str
    version: int
    signers: frozenset[str]
    debug: bool


def parse_package(badging, certificates):
    package = re.search(r"^package: name='([^']+)' versionCode='([0-9]+)'", badging, re.M)
    signers = re.findall(
        r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})\s*$',
        certificates.lower(), re.M | re.I)
    if not package or not signers:
        raise ValueError('Missing package, version or signing certificate evidence')
    debug = ('application-debuggable' in badging or
             'cn=android debug' in certificates.lower())
    return Apk(package[1], int(package[2]), frozenset(signers), debug)


def inspect_apk(tools, apk):
    def output(*args):
        return subprocess.run(args, capture_output=True, text=True, encoding='utf-8',
                              errors='replace', check=True, timeout=90).stdout

    aapt = tools / ('aapt.exe' if sys.platform == 'win32' else 'aapt')
    signatures = output('java', '-jar', tools / 'lib' / 'apksigner.jar',
                        'verify', '--print-certs', apk)
    return parse_package(output(aapt, 'dump', 'badging', apk), signatures)


def check(candidate, installed=None):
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
        parser.exit(1, f'Android check stopped. {error}\n')
    print(f'Checked {candidate.package}, version {candidate.version}.')
    if installed:
        print('Package and signing identities match. Spare-device upgrade still required.')
