from dataclasses import replace
from pathlib import Path
import tempfile
import unittest

from check_android import (
    PACKAGE,
    check,
    parse_package,
    resolve_android_tools,
    select_build_tools,
)


class AndroidChecks(unittest.TestCase):
    def setUp(self):
        self.badging = f"package: name='{PACKAGE}' versionCode='2' versionName='1.0'"
        self.cert = 'Signer #1 certificate SHA-256 digest: ' + 'a' * 64
        self.apk = parse_package(self.badging, self.cert)

    def test_only_isolated_local_id_allowed_in_ci(self):
        check(replace(self.apk, package=PACKAGE + '.local', debug=True))
        with self.assertRaises(ValueError):
            check(self.apk)

    def test_upgrade_checks(self):
        installed = replace(self.apk, version=1)
        check(self.apk, installed)
        for invalid in (
            installed,
            replace(self.apk, package=PACKAGE + '.staging'),
            replace(self.apk, signers=frozenset({'b' * 64})),
            parse_package(self.badging, 'Signer #1 certificate DN: CN=Android Debug\n' + self.cert),
            parse_package(self.badging + '\napplication-debuggable', self.cert),
        ):
            with self.subTest(candidate=invalid), self.assertRaises(ValueError):
                check(invalid, installed)

    def test_valid_production_upgrade_metadata(self):
        installed = parse_package(
            f"package: name='{PACKAGE}' versionCode='1' versionName='1.0.0'",
            'Signer #1 certificate DN: CN=Jay Polymers\nSigner #1 certificate SHA-256 digest: ' + 'c' * 64,
        )
        candidate = parse_package(
            f"package: name='{PACKAGE}' versionCode='2' versionName='1.0.1'",
            'Signer #1 certificate DN: CN=Jay Polymers\nSigner #1 certificate SHA-256 digest: ' + 'c' * 64,
        )
        check(candidate, installed)

    def test_windows_and_linux_badging_formatting_variants(self):
        variants = [
            f"package: name='{PACKAGE}' versionCode='3' versionName='1.0'\r\napplication-debuggable\r\n",
            f'package: versionName="1.0" versionCode="3" name="{PACKAGE}"\n',
            f"package: versionCode=3 name='{PACKAGE}' compileSdkVersion='36'\n",
        ]
        cert_variants = [
            f'Signer #1 certificate SHA-256 digest: {"A" * 64}\r\n',
            f'Signer #1 (minSdkVersion=24, maxSdkVersion=2147483647) certificate SHA-256 digest: {"a" * 64}\n',
            f'Signer (v3) #1 certificate SHA256 digest: {":".join(["ab"] * 32)}\n',
        ]
        for b in variants:
            for c in cert_variants:
                with self.subTest(badging=b, cert=c):
                    parsed = parse_package(b, c)
                    self.assertEqual(parsed.package, PACKAGE)
                    self.assertEqual(parsed.version, 3)
                    self.assertEqual(len(parsed.signers), 1)

    def test_multiple_signers_parsed_and_compared(self):
        d1 = '1' * 64
        d2 = '2' * 64
        certs = (
            f'Signer #1 certificate DN: CN=Primary\n'
            f'Signer #1 certificate SHA-256 digest: {d1}\n'
            f'Signer #2 certificate DN: CN=Rotated\n'
            f'Signer #2 certificate SHA-256 digest: {d2}\n'
        )
        apk = parse_package(self.badging, certs)
        self.assertEqual(apk.signers, frozenset({d1, d2}))
        with self.assertRaises(ValueError):
            check(apk, replace(self.apk, version=1, signers=frozenset({d1})))

    def test_partial_or_malformed_evidence_is_rejected(self):
        cases = [
            ('', self.cert, 'package'),
            (f"package: versionCode='2' versionName='1.0'", self.cert, 'package name'),
            (f"package: name='{PACKAGE}' versionName='1.0'", self.cert, 'versionCode'),
            (f"package: name='{PACKAGE}' versionCode='abc'", self.cert, 'versionCode'),
            (f"package: name='{PACKAGE}' versionCode='0'", self.cert, 'positive'),
            (self.badging, '', 'SHA-256'),
            (self.badging, 'Signer #1 certificate SHA-256 digest: not-hex', 'Malformed'),
            (self.badging, 'Signer #1 certificate SHA-256 digest: ' + 'a' * 63, 'Malformed'),
            (self.badging, 'Signer #1 certificate SHA-256 digest: ab:cd:ef', 'Malformed'),
        ]
        for badging, cert, expected in cases:
            with self.subTest(badging=badging, cert=cert):
                with self.assertRaises(ValueError) as ctx:
                    parse_package(badging, cert)
                self.assertIn(expected.lower(), str(ctx.exception).lower())

    def test_select_build_tools_skips_incomplete_versions(self):
        with tempfile.TemporaryDirectory(prefix='bt_test_') as tmp_str:
            root = Path(tmp_str)
            bad = root / '37.0.0'
            (bad / 'lib').mkdir(parents=True)
            # Missing aapt/aapt2 and apksigner.jar

            good = root / '36.0.0'
            (good / 'lib').mkdir(parents=True)
            (good / 'lib' / 'apksigner.jar').write_bytes(b'')
            (good / 'aapt2').write_bytes(b'')

            older = root / '35.0.0'
            (older / 'lib').mkdir(parents=True)
            (older / 'lib' / 'apksigner.jar').write_bytes(b'')
            (older / 'aapt').write_bytes(b'')

            selected = select_build_tools(root, platform='linux')
            self.assertEqual(selected.name, '36.0.0')
            tool_bin, kind, jar = resolve_android_tools(selected, platform='linux')
            self.assertEqual(kind, 'aapt2')
            self.assertEqual(tool_bin.name, 'aapt2')
            self.assertEqual(jar.name, 'apksigner.jar')

            with self.assertRaises(FileNotFoundError):
                select_build_tools(root, platform='win32')


class ReleaseVerificationTests(unittest.TestCase):
    def test_exact_production_signer_package_and_version(self):
        from verify_release import Apk, PACKAGE, verify
        from dataclasses import replace
        signed = Apk(PACKAGE, 3, frozenset({'a' * 64}), False)
        verify(signed, 'a' * 64, '1.0.3+3')
        for apk, cert in [(signed, ''), (signed, 'b' * 64),
                          (replace(signed, package=PACKAGE+'.local'), 'a'*64),
                          (replace(signed, version=4), 'a'*64),
                          (replace(signed, debug=True), 'a'*64),
                          (replace(signed, signers={'a'*64, 'b'*64}), 'a'*64)]:
            with self.assertRaises(ValueError):
                verify(apk, cert, '1.0.3+3')


if __name__ == '__main__':
    unittest.main()
