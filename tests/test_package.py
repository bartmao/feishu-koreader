"""Ensure releases contain source only, without local device/research data."""
import hashlib
import importlib.util
from pathlib import Path
import shutil
import tempfile
import uuid
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('package_release', ROOT / 'scripts/package.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


class PackageTests(unittest.TestCase):
    def make_checkout(self, root):
        for name in package.PLUGIN_FILES + package.DOC_FILES + package.DEV_FILES:
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, target)

    def test_allowlist_checksum_and_reproducibility(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'checkout'
            self.make_checkout(root)
            sentinel = uuid.uuid4().hex
            for name in ('feishu.koplugin/credentials.json', 'feishu.koplugin/private.epub',
                         'tests/fixture.private.json', 'research/response.json'):
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(sentinel)
            artifacts = package.build(root)
            before = [p.read_bytes() for p in artifacts]
            for artifact in artifacts:
                with zipfile.ZipFile(artifact) as archive:
                    expected = set(package.PLUGIN_FILES + package.DOC_FILES)
                    if artifact.name.endswith('-source.zip'):
                        expected.update(package.DEV_FILES)
                    self.assertEqual(set(archive.namelist()), expected)
                    self.assertIsNone(archive.testzip())
                    self.assertTrue(all(sentinel.encode() not in archive.read(n)
                                        for n in archive.namelist()))
            self.assertEqual((root / 'dist/SHA256SUMS').read_text().splitlines(),
                             [hashlib.sha256(p.read_bytes()).hexdigest() + '  ' + p.name
                              for p in artifacts])
            self.assertEqual(before, [p.read_bytes() for p in package.build(root)])

    def test_symlinked_input_rejected_before_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'checkout'
            self.make_checkout(root)
            private = Path(tmp) / 'private.txt'
            private.write_text('private fixture')
            target = root / 'feishu.koplugin/main.lua'
            target.unlink()
            target.symlink_to(private)
            with self.assertRaises(ValueError):
                package.build(root)
            self.assertFalse((root / 'dist').exists())

    def test_missing_input_and_invalid_version_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'checkout'
            self.make_checkout(root)
            (root / 'VERSION').write_text('../escape')
            with self.assertRaises(ValueError):
                package.build(root)
            (root / 'VERSION').write_text('0.1.3')
            (root / 'feishu.koplugin/main.lua').unlink()
            with self.assertRaises(ValueError):
                package.build(root)


if __name__ == '__main__':
    unittest.main()
