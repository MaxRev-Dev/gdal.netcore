import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'shared/scripts/native-bundle.py'

class BundleTest(unittest.TestCase):
    def test_archive_uses_package_payload_and_hashes_all_payload_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for folder, name in [('gdal/include', 'gdal.h'), ('proj/include', 'proj.h')]:
                path = root / folder / name
                path.parent.mkdir(parents=True)
                path.write_text(name)
            formats = root / 'formats'
            formats.mkdir()
            (formats / 'gdal-formats-unix.txt').write_text('GTiff PNG\n')
            packages = root / 'packages'
            packages.mkdir()
            with zipfile.ZipFile(packages / 'runtime.nupkg', 'w') as package:
                package.writestr('runtime.nuspec', '<package><metadata><id>MaxRev.Gdal.LinuxRuntime.Minimal.x64</id><version>3.13.3-dev.123</version></metadata></package>')
                package.writestr('runtimes/linux-x64/native/libgdal.so.38', b'gdal')
                package.writestr('runtimes/linux-x64/native/libproj-maxrev.so.25', b'proj')
                package.writestr('runtimes/linux-x64/native/maxrev.gdal.core.libshared/proj.db', b'db')
            with zipfile.ZipFile(packages / 'core.nupkg', 'w') as package:
                package.writestr('core.nuspec', '<package><metadata><id>MaxRev.Gdal.Core</id><version>3.13.3-dev.123</version></metadata></package>')
                package.writestr('runtimes/any/native/gdal-data/data.csv', b'data')
            output = root / 'out'
            result = subprocess.run([sys.executable, str(SCRIPT), '--rid', 'linux-x64', '--packages', str(packages), '--gdal-prefix', str(root / 'gdal'), '--proj-prefix', str(root / 'proj'), '--formats', str(formats), '--commit', 'a' * 40, '--output', str(output)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            archive = output / 'gdal-native-3.13.3-dev.123-linux-x64.tar.gz'
            with tarfile.open(archive) as tar:
                files = {m.name: tar.extractfile(m).read() for m in tar.getmembers() if m.isfile()}
            manifest = json.loads(files.pop('manifest.json'))
            self.assertEqual(files['lib/libgdal.so.38'], b'gdal')
            self.assertEqual(files['lib/libproj-maxrev.so.25'], b'proj')
            self.assertEqual(files['share/proj/proj.db'], b'db')
            self.assertEqual(files['share/gdal/data.csv'], b'data')
            self.assertEqual(manifest['version'], '3.13.3-dev.123')
            self.assertEqual(manifest['linkNames'], {'gdal': 'libgdal.so.38', 'proj': 'libproj-maxrev.so.25'})
            self.assertEqual(manifest['files'], {name: hashlib.sha256(value).hexdigest() for name, value in sorted(files.items())})

if __name__ == '__main__':
    unittest.main()
