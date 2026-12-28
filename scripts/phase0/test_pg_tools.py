import tempfile
import unittest
from pathlib import Path

from pg_tools import pg_ctl_start_options, pg_executable_name, resolve_pg_tool, verify_pg_tools


class PgToolsTests(unittest.TestCase):
    def test_executable_names_by_platform(self):
        for plat in ('nt', 'win32', 'windows'):
            self.assertEqual(pg_executable_name('initdb', plat), 'initdb.exe')
            self.assertEqual(pg_executable_name('pg_ctl.exe', plat), 'pg_ctl.exe')
            self.assertEqual(pg_executable_name('psql', plat), 'psql.exe')
        for plat in ('posix', 'linux', 'darwin'):
            self.assertEqual(pg_executable_name('initdb', plat), 'initdb')
            self.assertEqual(pg_executable_name('pg_ctl.exe', plat), 'pg_ctl')
            self.assertEqual(pg_executable_name('psql', plat), 'psql')

    def test_rejects_path_traversal_tool_name(self):
        for bad in ('', '../psql', 'bin/psql', r'bin\psql'):
            with self.assertRaises(ValueError):
                pg_executable_name(bad, 'posix')

    def test_resolves_in_paths_with_spaces_linux_and_windows(self):
        with tempfile.TemporaryDirectory(prefix='pg bin spaces ') as tmp_str:
            bin_dir = Path(tmp_str)
            for name in ('initdb', 'pg_ctl', 'psql'):
                (bin_dir / name).write_text('', encoding='utf-8')
                (bin_dir / f'{name}.exe').write_text('', encoding='utf-8')

            linux = verify_pg_tools(bin_dir, ('initdb', 'pg_ctl', 'psql'), platform_name='linux')
            self.assertEqual(linux['initdb'].name, 'initdb')
            self.assertEqual(linux['pg_ctl'].name, 'pg_ctl')
            self.assertEqual(linux['psql'].name, 'psql')
            self.assertIn(' ', str(linux['psql']))

            win = verify_pg_tools(bin_dir, ('initdb', 'pg_ctl', 'psql'), platform_name='win32')
            self.assertEqual(win['initdb'].name, 'initdb.exe')
            self.assertEqual(win['pg_ctl'].name, 'pg_ctl.exe')
            self.assertEqual(win['psql'].name, 'psql.exe')

    def test_missing_executable_raises_clear_error(self):
        with tempfile.TemporaryDirectory(prefix='pg_missing_') as tmp_str:
            bin_dir = Path(tmp_str)
            (bin_dir / 'psql').write_text('', encoding='utf-8')
            with self.assertRaises(FileNotFoundError) as ctx:
                verify_pg_tools(bin_dir, ('initdb', 'pg_ctl', 'psql'), platform_name='linux')
            self.assertIn('initdb', str(ctx.exception))
            self.assertIn('pg_ctl', str(ctx.exception))

            with self.assertRaises(FileNotFoundError):
                resolve_pg_tool(bin_dir, 'initdb', platform_name='win32')

    def test_invalid_pg_bin_directory_raises_clear_error(self):
        with self.assertRaises(FileNotFoundError) as ctx:
            verify_pg_tools(Path('/nonexistent/pg/bin/path'), platform_name='linux')
        self.assertIn('--pg-bin', str(ctx.exception))

    def test_start_options_disable_unix_socket_on_posix(self):
        self.assertEqual(pg_ctl_start_options(5432, 'win32'), '-h 127.0.0.1 -p 5432')
        self.assertEqual(
            pg_ctl_start_options(5432, 'linux'),
            "-h 127.0.0.1 -p 5432 -c unix_socket_directories=''",
        )


if __name__ == '__main__':
    unittest.main()
