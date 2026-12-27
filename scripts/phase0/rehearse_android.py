"""Install two synthetic debug APKs on a dedicated, empty Phase 0 AVD."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import time
import xml.etree.ElementTree as ET

from check_android import PACKAGE, check, inspect_apk

LOCAL = PACKAGE + '.local'
AVD = 'JP_Phase0_API36'
DATABASE = 'app_flutter/jay_polymers_local_127_0_0_1.db'
CART = 'flutter.active_cart_v1_local_127_0_0_1'


def rehearse(serial, tools, fixture, candidate):
    if not re.fullmatch(r'emulator-[0-9]+', serial):
        raise ValueError('Use the dedicated Android emulator only')

    def adb(*args):
        return subprocess.run(['adb', '-s', serial, *args], check=True,
                              capture_output=True, timeout=120).stdout

    def confirm_emulator():
        if adb('emu', 'avd', 'name').splitlines()[0].strip() != AVD.encode():
            raise ValueError('Unexpected AVD')

    def install(apk, upgrade=False):
        confirm_emulator()
        result = adb('install', *(['-r'] if upgrade else []), str(apk))
        if b'Success' not in result:
            raise RuntimeError('APK installation failed')
        adb('shell', 'am', 'start', '-W', '-n', LOCAL + '/' + PACKAGE + '.MainActivity')

    def read_file(name):
        return adb('exec-out', 'run-as', LOCAL, 'cat', name)

    def snapshot():
        with tempfile.TemporaryDirectory(prefix='jp-android-') as temp:
            db = Path(temp) / 'copy.db'
            db.write_bytes(read_file(DATABASE))
            with closing(sqlite3.connect(db.as_uri() + '?mode=ro', uri=True)) as connection:
                connection.row_factory = sqlite3.Row
                orders = connection.execute(
                    'SELECT * FROM local_orders ORDER BY id'
                ).fetchall()
                lines = connection.execute(
                    'SELECT * FROM local_order_line_items ORDER BY variant_id'
                ).fetchall()
        prefs = ET.fromstring(read_file('shared_prefs/FlutterSharedPreferences.xml'))
        cart = json.loads(prefs.findtext(f"string[@name='{CART}']"))
        headers = [(row['id'], row['pending_sync'], row['remote_id']) for row in orders]
        items = [(row['order_id'], row['variant_id'], row['qty'], row['mrp_snapshot'],
                  row['std_discount_rate_snapshot']) for row in lines]
        if headers != [('phase0-pending', 1, None)] or items != [
                ('phase0-pending', f'fixture-{n}', n, 123.45, 4.5) for n in (1, 2)]:
            raise AssertionError('Unexpected pending order or line snapshots')
        if [(item['id'], item['qty']) for item in cart] != [('fixture-2', 2)]:
            raise AssertionError('Synthetic saved cart differs')
        return orders, lines, cart

    confirm_emulator()
    if LOCAL.encode() in adb('shell', 'pm', 'list', 'packages', LOCAL):
        raise ValueError('Use a fresh AVD. The local package is already present.')
    first, second = [inspect_apk(tools, f) for f in (fixture, candidate)]
    for app in [first, second]:
        check(app)
        if not app.debug:
            raise ValueError('This rehearsal requires local debug builds')
    if first.signers != second.signers or first.version >= second.version:
        raise ValueError('Signing identity or version mismatch')
    install(fixture)
    for _ in range(60):
        time.sleep(1)
        if (read_file(DATABASE).startswith(b'SQLite format 3') and
                CART.encode() in read_file('shared_prefs/FlutterSharedPreferences.xml')):
            break
    else:
        raise RuntimeError('Synthetic records did not persist')
    before = snapshot()
    print('Verified one pending order, two lines and a saved cart before upgrade.')
    install(candidate, upgrade=True)
    time.sleep(6)
    if not adb('shell', 'pidof', LOCAL).strip():
        raise RuntimeError('Upgraded app did not stay running')
    if snapshot() != before:
        raise AssertionError('Upgrade changed pending data')
    print(f'In-place local upgrade {first.version} -> {second.version} preserved the fixture.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', required=True)
    parser.add_argument('--build-tools', required=True, type=Path)
    parser.add_argument('--fixture', required=True, type=Path)
    parser.add_argument('--candidate', required=True, type=Path)
    args = parser.parse_args()
    rehearse(args.serial, args.build_tools, args.fixture, args.candidate)
