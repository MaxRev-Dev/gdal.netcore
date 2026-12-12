#!/usr/bin/env python3
"""Assemble a native SDK from the actual NuGet payload and installed headers."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def package_metadata(archive):
    name = next(n for n in archive.namelist() if n.endswith('.nuspec'))
    root = ET.fromstring(archive.read(name))
    values = {node.tag.split('}')[-1]: node.text for node in root.iter()}
    return values['id'], values['version']


def copy_bytes(root, name, data):
    dest = root / name
    if dest.exists() and dest.read_bytes() != data:
        raise ValueError(f'Conflicting bundle files: {name}')
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)


def make_bundle(args):
    config = dict(line.split('=', 1) for line in (ROOT / 'shared/GdalCore.opt').read_text().splitlines()
                  if re.match(r'^(GDAL_VERSION|PROJ_VERSION|GLIBC_FLOOR)=', line))
    baseline = json.loads((ROOT / 'shared/vcpkg-configuration.json').read_text())['default-registry']['baseline']
    os_name, arch = args.rid.split('-')
    package_ids = {'linux': f'MaxRev.Gdal.LinuxRuntime.Minimal.{arch}',
                   'osx': f'MaxRev.Gdal.MacosRuntime.Minimal.{arch}',
                   'win': 'MaxRev.Gdal.WindowsRuntime.Minimal'}
    packages = {}
    for path in args.packages.glob('*.nupkg'):
        with zipfile.ZipFile(path) as archive:
            identity, version = package_metadata(archive)
            if identity.lower() in (package_ids[os_name].lower(), 'maxrev.gdal.core'):
                packages[identity.lower()] = (path, version)
    runtime = packages[package_ids[os_name].lower()]
    core = packages['maxrev.gdal.core']
    if runtime[1] != core[1]:
        raise ValueError('Runtime and Core package versions differ')
    version = runtime[1]
    with tempfile.TemporaryDirectory() as temp:
        bundle = Path(temp)
        native_prefix = f'runtimes/{args.rid}/native/'
        with zipfile.ZipFile(runtime[0]) as archive:
            entries = archive.namelist()
            if os_name == 'win':
                proj_dlls = [name for name in entries
                             if re.fullmatch(r'(?:lib)?proj.*\.dll', Path(name).name, re.IGNORECASE)]
                proj_dll = f"proj_{config['PROJ_VERSION'].split('.')[0]}-maxrev.dll"
                if proj_dlls != [native_prefix + proj_dll]:
                    raise ValueError(f'Expected one renamed PROJ DLL at the native root, found {proj_dlls}')
                proj_dbs = [name for name in entries if Path(name).name.lower() == 'proj.db']
                if proj_dbs != [native_prefix + 'maxrev.gdal.core.libshared/proj.db']:
                    raise ValueError(f'Expected one packaged PROJ database, found {proj_dbs}')
                if archive.read(proj_dbs[0]) != (args.proj_prefix / 'share/proj/proj.db').read_bytes():
                    raise ValueError('Packaged PROJ database differs from the staged vcpkg database')
                print(f'Windows NuGet PROJ check passed: {proj_dll} and one matching proj.db')
                hdf_dlls = ['hdf-maxrev.dll', 'mfhdf-maxrev.dll']
                hdf_entries = sorted(name for name in entries
                                     if re.fullmatch(r'(?:hdf|mfhdf|xdr)(?:-maxrev)?\.dll', Path(name).name, re.IGNORECASE))
                if hdf_entries != [native_prefix + name for name in hdf_dlls]:
                    raise ValueError(f'Expected the renamed HDF4 DLLs at the native root, found {hdf_entries}')
                print('Windows NuGet HDF4 check passed: ' + ', '.join(hdf_dlls))
                compression_dlls = ['aec-maxrev.dll', 'szip-maxrev.dll', 'z-maxrev.dll']
                compression_entries = sorted(name for name in entries if re.fullmatch(
                    r'(?:lib)?(?:aec|sz(?:ip)?|z|zlib\d*)(?:-maxrev)?\.dll', Path(name).name, re.IGNORECASE))
                if compression_entries != [native_prefix + name for name in compression_dlls]:
                    raise ValueError(f'Expected one vcpkg DLL per zlib/libaec runtime at the native root, found {compression_entries}')
                print('Windows NuGet HDF4 compression check passed: ' + ', '.join(compression_dlls))
            for name in entries:
                if not name.startswith(native_prefix) or name.endswith('/'):
                    continue
                rel = name[len(native_prefix):]
                if rel.lower().endswith('proj.db'):
                    copy_bytes(bundle, 'share/proj/proj.db', archive.read(name))
                elif '/' not in rel:
                    copy_bytes(bundle, 'lib/' + rel, archive.read(name))
        with zipfile.ZipFile(core[0]) as archive:
            data_prefix = 'runtimes/any/native/gdal-data/'
            for name in archive.namelist():
                if name.startswith(data_prefix) and not name.endswith('/'):
                    copy_bytes(bundle, 'share/gdal/' + name[len(data_prefix):], archive.read(name))
        for prefix in (args.gdal_prefix, args.proj_prefix):
            include = prefix / 'include'
            if not include.is_dir():
                raise ValueError(f'Installed include directory missing: {include}')
            for path in include.rglob('*'):
                if path.is_file():
                    copy_bytes(bundle, 'include/' + path.relative_to(include).as_posix(), path.read_bytes())
        lib = bundle / 'lib'
        if os_name == 'osx':
            # Consumers may live outside lib/. Make their direct references
            # resolve through their own rpath; existing @loader_path references
            # between bundled libraries continue to resolve inside lib/.
            for dylib in sorted(lib.glob('*.dylib')):
                subprocess.run(['install_name_tool', '-id', '@rpath/' + dylib.name, str(dylib)], check=True)
                subprocess.run(['codesign', '--force', '--sign', '-', str(dylib)], check=True)
        if os_name == 'win':
            gdal_libs = list((args.gdal_prefix / 'lib').glob('*gdal*.lib'))
            if len(gdal_libs) != 1:
                raise ValueError(f'Expected one GDAL import library, found {gdal_libs}')
            shutil.copyfile(gdal_libs[0], lib / 'gdal.lib')
            # The NuGet copy has its PE names rewritten; dumpbin can reject its
            # relocated export-name RVA. Exported symbols come from the original
            # installed DLL, while the generated import library targets the copy.
            original = args.proj_prefix / 'bin' / proj_dll.replace('-maxrev.dll', '.dll')
            if not original.is_file():
                raise ValueError(f'Original PROJ DLL missing: {original}')
            result = subprocess.run(['dumpbin', '/exports', str(original)],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if result.returncode:
                raise RuntimeError(f'dumpbin failed ({result.returncode}):\n{result.stdout}')
            exports = result.stdout
            symbols = re.findall(r'^\s*\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\S+)', exports, re.M)
            if not symbols:
                raise ValueError('No PROJ DLL exports found')
            definition = bundle / 'proj.def'
            definition.write_text('LIBRARY ' + proj_dll + '\nEXPORTS\n' + '\n'.join(symbols) + '\n')
            subprocess.run(['lib', '/nologo', '/machine:x64', '/def:' + str(definition), '/out:' + str(lib / 'proj.lib')], check=True)
            definition.unlink()
            (lib / 'proj.exp').unlink(missing_ok=True)
            links = {'gdal': 'gdal.lib', 'proj': 'proj.lib'}
        else:
            pattern = {'linux': ('libgdal.so.*', 'libproj-maxrev.so.*'),
                       'osx': ('libgdal.*.dylib', 'libproj-maxrev*.dylib')}[os_name]
            links = {}
            for key, glob in zip(('gdal', 'proj'), pattern):
                matches = list(lib.glob(glob))
                if len(matches) != 1:
                    raise ValueError(f'Expected one {key} library, found {matches}')
                links[key] = matches[0].name
        required_files = ['share/proj/proj.db', 'share/gdal', 'include/gdal.h', 'include/proj.h']
        if os_name == 'win':
            required_files.append('include/projapps_lib.h')
        for required in required_files:
            if not (bundle / required).exists():
                raise ValueError(f'Required bundle content missing: {required}')
        formats = sorted(args.formats.glob(f'gdal-formats-{os_name if os_name != "linux" else "unix"}*.txt'))
        if not formats:
            raise ValueError('No generated driver inventories found')
        files = {p.relative_to(bundle).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                 for p in sorted(bundle.rglob('*')) if p.is_file()}
        manifest = {'bundleFormat': 1, 'version': version, 'rid': args.rid,
                    'gdalVersion': config['GDAL_VERSION'], 'projVersion': config['PROJ_VERSION'],
                    'vcpkgBaseline': baseline, 'sourceCommit': args.commit,
                    'drivers': {p.name: p.read_text(encoding='utf-8-sig').splitlines() for p in formats},
                    'linkNames': links, 'files': files}
        if os_name == 'linux':
            manifest['glibcFloor'] = config['GLIBC_FLOOR']
        (bundle / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        args.output.mkdir(parents=True, exist_ok=True)
        output = args.output / f'gdal-native-{version}-{args.rid}.tar.gz'
        with tarfile.open(output, 'w:gz') as archive:
            for path in sorted(bundle.rglob('*')):
                if path.is_file():
                    archive.add(path, arcname=path.relative_to(bundle).as_posix())
        print(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--rid', required=True, choices=['linux-x64', 'linux-arm64', 'osx-x64', 'osx-arm64', 'win-x64'])
    for flag in ('packages', 'gdal-prefix', 'proj-prefix', 'formats', 'output'):
        parser.add_argument('--' + flag, required=True, type=Path)
    parser.add_argument('--commit', required=True)
    make_bundle(parser.parse_args())
