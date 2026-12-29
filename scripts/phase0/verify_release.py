"""Fail a production build before its APK can leave Gradle."""
import os
from pathlib import Path
import sys

from check_android import PACKAGE, Apk, _normalize_digest, inspect_apk


def verify(apk: Apk, expected: str, version: str) -> None:
    fingerprint = _normalize_digest(expected)
    if not fingerprint or apk.signers != {fingerprint}:
        raise ValueError("Missing or mismatched production signing certificate")
    if apk.package != PACKAGE or apk.debug:
        raise ValueError("Unexpected Android package or debug signing")
    code = version.split("+")[-1]
    if not code.isdecimal() or apk.version != int(code):
        raise ValueError("Unexpected versionCode")


if __name__ == "__main__":
    path = Path(sys.argv[1])
    # Use the same apksigner output format verified by Android CI.
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools" / "36.1.0"
    verify(inspect_apk(tools, path), os.environ["ANDROID_CERT_SHA256"], os.environ["APP_VERSION"])
    print("Production package, version code and certificate verified.")
