import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from package_preview import package


class PreviewPackageTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / 'app'
        self.output = Path(self.temp.name) / 'preview'
        self.source = 'a' * 40
        self.tested = 'b' * 40

    def seed(self, target):
        if target == 'android':
            root = self.app / 'build/app/outputs/flutter-apk'
            names = ['app-debug.apk']
        else:
            root = self.app / 'build/windows/x64/runner/Release'
            names = ['smart_compressor.exe', 'sc_media_worker.exe',
                     'flutter_windows.dll', 'data/icudtl.dat', 'data/app.so',
                     'data/flutter_assets/NOTICES.Z', 'extra-runtime.dll']
        for name in names:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
        return root

    def run_package(self, target):
        package(self.app, self.output, target, self.source, self.tested)

    def test_complete_windows_bundle_and_hashes(self):
        self.seed('windows')
        self.run_package('windows')
        manifest = json.loads((self.output / 'manifest.json').read_text())
        self.assertEqual(manifest['source_commit'], self.source)
        self.assertEqual(manifest['tested_commit'], self.tested)
        self.assertTrue((self.output / 'Windows/extra-runtime.dll').is_file())
        for entry in manifest['files']:
            content = (self.output / entry['path']).read_bytes()
            self.assertEqual(entry['bytes'], len(content))
            self.assertEqual(entry['sha256'], hashlib.sha256(content).hexdigest())

    def test_android_includes_signature_warning(self):
        self.seed('android')
        self.run_package('android')
        self.assertTrue((self.output / 'SmartCompressor-preview.apk').is_file())
        self.assertIn('НЕ удаляйте', (self.output / 'README.txt').read_text(encoding='utf-8'))

    def test_missing_worker_fails_before_output(self):
        root = self.seed('windows')
        (root / 'sc_media_worker.exe').unlink()
        with self.assertRaises(FileNotFoundError):
            self.run_package('windows')
        self.assertFalse(self.output.exists())

    def test_missing_assets_fail_before_output(self):
        root = self.seed('windows')
        (root / 'data/flutter_assets/NOTICES.Z').unlink()
        with self.assertRaises(FileNotFoundError):
            self.run_package('windows')
        self.assertFalse(self.output.exists())

    def test_empty_apk_fails_before_output(self):
        root = self.seed('android')
        (root / 'app-debug.apk').write_bytes(b'')
        with self.assertRaises(FileNotFoundError):
            self.run_package('android')
        self.assertFalse(self.output.exists())

    def test_rejects_build_symlinks(self):
        root = self.seed('android')
        try:
            (root / 'outside').symlink_to(self.temp.name, target_is_directory=True)
        except OSError:
            self.skipTest('OS does not permit creating test symlinks')
        with self.assertRaises(ValueError):
            self.run_package('android')
        self.assertFalse(self.output.exists())

    def test_rejects_bad_revision_and_existing_destination(self):
        self.seed('android')
        with self.assertRaises(ValueError):
            package(self.app, self.output, 'android', 'main', self.tested)
        self.output.mkdir()
        with self.assertRaises(FileExistsError):
            self.run_package('android')


if __name__ == '__main__':
    unittest.main()
