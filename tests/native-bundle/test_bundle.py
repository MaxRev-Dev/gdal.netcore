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
CONTRACT = ROOT / 'shared/scripts/test-native-bundle.py'

class BundleTest(unittest.TestCase):
    @unittest.skipIf(os.name == 'nt', 'fixture tools use POSIX executables')
    def test_linux_contract_accepts_the_arm64_system_dynamic_loader(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tools = root / 'tools'
            tools.mkdir()
            cc = tools / 'cc'
            cc.write_text(f'#!{sys.executable}\nimport pathlib,sys\np = pathlib.Path(sys.argv[sys.argv.index("-o") + 1]); p.write_text("#!/bin/sh\\nexit 0\\n"); p.chmod(0o755)\n')
            readelf = tools / 'readelf'
            readelf.write_text(f'#!{sys.executable}\nfor name in ["libgdal.so.39", "libproj-maxrev.so.25", "libc.so.6", "ld-linux-aarch64.so.1"]: print(" (NEEDED) Shared library: [" + name + "]")\n')
            cc.chmod(0o755)
            readelf.chmod(0o755)
            payload = {'lib/libgdal.so.39': b'gdal', 'lib/libproj-maxrev.so.25': b'proj'}
            manifest = {'rid': 'linux-arm64', 'gdalVersion': '3.13.3', 'projVersion': '9.9.0',
                        'linkNames': {'gdal': 'libgdal.so.39', 'proj': 'libproj-maxrev.so.25'},
                        'files': {name: hashlib.sha256(data).hexdigest() for name, data in payload.items()}}
            archive = root / 'bundle.tar.gz'
            import io
            with tarfile.open(archive, 'w:gz') as tar:
                for name, data in {**payload, 'manifest.json': json.dumps(manifest).encode()}.items():
                    info = tarfile.TarInfo(name)
                    info.size = len(data)
                    tar.addfile(info, io.BytesIO(data))
            env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH'])
            result = subprocess.run([sys.executable, str(CONTRACT), str(archive)], capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)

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

    @unittest.skipIf(os.name == 'nt', 'fixture tools use POSIX executables')
    def test_windows_import_library_uses_original_exports_and_renamed_dll(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path, data in [('gdal/include/gdal.h', b'gdal'), ('proj/include/proj.h', b'proj'),
                               ('gdal/lib/gdal.lib', b'import'), ('proj/bin/proj_9.dll', b'original'),
                               ('proj/include/projapps_lib.h', b'projapps'), ('proj/share/proj/proj.db', b'db')]:
                dest = root / path
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(data)
            packages = root / 'packages'
            packages.mkdir()
            with zipfile.ZipFile(packages / 'runtime.nupkg', 'w') as package:
                package.writestr('runtime.nuspec', '<package><metadata><id>MaxRev.Gdal.WindowsRuntime.Minimal</id><version>3.13.3-dev.123</version></metadata></package>')
                package.writestr('runtimes/win-x64/native/gdal.dll', b'gdal')
                package.writestr('runtimes/win-x64/native/proj_9-maxrev.dll', b'renamed')
                package.writestr('runtimes/win-x64/native/hdf-maxrev.dll', b'hdf')
                package.writestr('runtimes/win-x64/native/mfhdf-maxrev.dll', b'mfhdf')
                for dll in ('aec-maxrev.dll', 'szip-maxrev.dll', 'z-maxrev.dll'):
                    package.writestr('runtimes/win-x64/native/' + dll, b'vcpkg')
                package.writestr('runtimes/win-x64/native/maxrev.gdal.core.libshared/proj.db', b'db')
            with zipfile.ZipFile(packages / 'core.nupkg', 'w') as package:
                package.writestr('core.nuspec', '<package><metadata><id>MaxRev.Gdal.Core</id><version>3.13.3-dev.123</version></metadata></package>')
                package.writestr('runtimes/any/native/gdal-data/data.csv', b'data')
            formats = root / 'formats'
            formats.mkdir()
            (formats / 'gdal-formats-win.txt').write_text('GTiff\n')
            tools = root / 'tools'
            tools.mkdir()
            dumpbin = tools / 'dumpbin'
            dumpbin.write_text(f'#!{sys.executable}\nimport pathlib,sys\nassert pathlib.Path(sys.argv[-1]).read_bytes() == b"original"\nprint("   1    0 00001000 proj_info")\n')
            lib = tools / 'lib'
            lib.write_text(f'#!{sys.executable}\nimport pathlib,sys\ndefinition = pathlib.Path(next(x[5:] for x in sys.argv if x.startswith("/def:"))).read_text()\nassert "LIBRARY proj_9-maxrev.dll" in definition and "proj_info" in definition\npathlib.Path(next(x[5:] for x in sys.argv if x.startswith("/out:"))).write_bytes(b"import")\n')
            dumpbin.chmod(0o755)
            lib.chmod(0o755)
            env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH'])
            command = [sys.executable, str(SCRIPT), '--rid', 'win-x64', '--packages', str(packages), '--gdal-prefix', str(root / 'gdal'), '--proj-prefix', str(root / 'proj'), '--formats', str(formats), '--commit', 'a' * 40, '--output', str(root / 'out')]
            result = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            with tarfile.open(root / 'out/gdal-native-3.13.3-dev.123-win-x64.tar.gz') as tar:
                self.assertEqual(tar.extractfile('lib/proj.lib').read(), b'import')
                self.assertEqual(tar.extractfile('lib/hdf-maxrev.dll').read(), b'hdf')
                self.assertEqual(tar.extractfile('lib/mfhdf-maxrev.dll').read(), b'mfhdf')
                self.assertEqual(tar.extractfile('include/projapps_lib.h').read(), b'projapps')

            runtime = packages / 'runtime.nupkg'
            original_package = runtime.read_bytes()
            for dll in ('zlib-maxrev.dll', 'sz-maxrev.dll'):
                with self.subTest(dll=dll):
                    runtime.write_bytes(original_package)
                    with zipfile.ZipFile(runtime, 'a') as package:
                        package.writestr('runtimes/win-x64/native/' + dll, b'duplicate compression DLL')
                    result = subprocess.run(command, capture_output=True, text=True, env=env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Expected one vcpkg DLL per zlib/libaec runtime', result.stderr)
                    self.assertIn(dll, result.stderr)

            runtime.write_bytes(original_package)
            with zipfile.ZipFile(runtime, 'a') as package:
                package.writestr('runtimes/win-x64/native/maxrev.gdal.core.libshared/proj_9.dll', b'duplicate')
            result = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Expected one renamed PROJ DLL at the native root', result.stderr)

if __name__ == '__main__':
    unittest.main()
