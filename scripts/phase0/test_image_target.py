"""Exercise the merged image uploader without accessing files or Supabase."""
import contextlib
import io
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import upload_all_2026_images_to_supabase as uploader


class ImageTargetTests(unittest.TestCase):
    def test_refuses_before_reading_catalog(self):
        for mode, url, args in [
            ('staging', 'https://example.invalid', []),
            ('local', 'https://example.invalid', ['--dry-run']),
            ('production', uploader.LOCAL_URL, []),
            ('local', uploader.LOCAL_URL, ['--service-key', 'synthetic']),
        ]:
            with self.subTest(mode=mode, url=url), patch.dict(
                os.environ, {'APP_ENV': mode, 'SUPABASE_URL': url}, clear=True
            ), patch.object(sys, 'argv', ['upload', *args]), patch.object(
                uploader, 'ImageCatalogIndex'
            ) as index, contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as caught:
                uploader.main()
            self.assertEqual(caught.exception.code, 2)
            index.assert_not_called()

    def test_ignores_generic_cloud_key(self):
        env = {'APP_ENV': 'local', 'SUPABASE_URL': uploader.LOCAL_URL,
               'SUPABASE_SERVICE_ROLE_KEY': 'synthetic'}
        with patch.dict(os.environ, env, clear=True), patch.object(sys, 'argv', ['upload']), \
                patch.object(uploader, 'ImageCatalogIndex'), patch.object(uploader, 'open_local') as request, \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(uploader.main(), 0)
            request.assert_not_called()

    def test_disallows_other_origins_and_redirects(self):
        req = uploader.urllib.request.Request(uploader.LOCAL_URL + '@example.invalid/')
        with self.assertRaises(ValueError):
            uploader.open_local(req)
        self.assertIsNone(uploader.NoRedirect().redirect_request())


if __name__ == '__main__':
    unittest.main()
