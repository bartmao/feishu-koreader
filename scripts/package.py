"""Build reproducible releases from an explicit allowlist, never device state."""
import argparse
import hashlib
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PLUGIN_FILES = tuple('feishu.koplugin/' + name for name in (
    'LICENSE', '_meta.lua', 'main.lua', 'certs/NOTICE.md', 'certs/cacert.pem',
    'feishu/client.lua', 'feishu/common.lua', 'feishu/epub.lua', 'feishu/errors.lua',
    'feishu/menu.lua', 'feishu/store.lua', 'feishu/tls.lua', 'feishu/transport.lua',
))
DOC_FILES = ('README.md', 'LICENSE', 'CHANGELOG.md', 'VALIDATION.md', 'VERSION')
DEV_FILES = ('.gitignore', 'requirements-dev.txt', 'scripts/package.py',
             'tests/test_plugin.py', 'tests/test_package.py')


def source_file(root, name):
    path = root / name
    # Reject symlink files and parents within the checkout.
    current = path
    while current != root:
        if current.is_symlink():
            raise ValueError('Symlinked release input: ' + name)
        current = current.parent
    if not path.is_file():
        raise ValueError('Missing release input: ' + name)
    path.resolve().relative_to(root)
    return path


def build(root=ROOT, output_dir=None):
    root = Path(root).resolve()
    version = source_file(root, 'VERSION').read_text().strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?', version):
        raise ValueError('Invalid VERSION')
    files = {n: source_file(root, n) for n in PLUGIN_FILES + DOC_FILES + DEV_FILES}
    output_dir = Path(output_dir) if output_dir is not None else root / 'dist'
    output_dir.mkdir(parents=True, exist_ok=True)
    checksums, artifacts = [], []
    for kind, names in (('plugin', PLUGIN_FILES + DOC_FILES),
                        ('source', PLUGIN_FILES + DOC_FILES + DEV_FILES)):
        target = output_dir / ('feishu-koreader-' + version + '-' + kind + '.zip')
        temporary = target.with_suffix('.zip.part')
        try:
            with zipfile.ZipFile(temporary, 'w') as archive:
                for name in sorted(names):
                    info = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
                    info.compress_type = zipfile.ZIP_DEFLATED
                    info.external_attr = 0o100644 << 16
                    archive.writestr(info, files[name].read_bytes())
            with zipfile.ZipFile(temporary) as archive:
                if archive.testzip() is not None:
                    raise ValueError('Invalid ZIP: ' + target.name)
            temporary.replace(target)
        finally:
            if temporary.exists():
                temporary.unlink()
        checksums.append(hashlib.sha256(target.read_bytes()).hexdigest() + '  ' + target.name)
        artifacts.append(target)
    (output_dir / 'SHA256SUMS').write_text('\n'.join(checksums) + '\n')
    return artifacts


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, help='Default: repository dist/ directory')
    args = parser.parse_args()
    for artifact in build(output_dir=args.output_dir):
        print(artifact)
