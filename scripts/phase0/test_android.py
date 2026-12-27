import unittest
from dataclasses import replace

from check_android import PACKAGE, check, parse_package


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

    def test_partial_evidence_is_rejected(self):
        for badging, cert in [('', self.cert), (self.badging, '')]:
            with self.assertRaises(ValueError):
                parse_package(badging, cert)


if __name__ == '__main__':
    unittest.main()
