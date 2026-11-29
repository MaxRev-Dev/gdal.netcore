#!/usr/bin/env python3
"""Compile and run the native contract solely against an extracted bundle."""
import json
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

archive = Path(sys.argv[1]).resolve()
source = Path(__file__).resolve().parents[2] / 'tests/native-bundle/contract.c'
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    with tarfile.open(archive) as tar:
        # Bundle archives are produced by this build; reject traversal regardless.
        for member in tar.getmembers():
            if not member.isfile() or Path(member.name).is_absolute() or '..' in Path(member.name).parts:
                raise ValueError(f'Unsafe archive member: {member.name}')
        tar.extractall(root)
    manifest = json.loads((root / 'manifest.json').read_text())
    payload = {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
               for p in root.rglob('*') if p.is_file() and p != root / 'manifest.json'}
    if payload != manifest['files']:
        raise ValueError('Bundle payload does not match manifest hashes')
    lib = root / 'lib'
    links = [str(lib / manifest['linkNames'][key]) for key in ('gdal', 'proj')]
    env = os.environ.copy()
    env['GDAL_DATA'] = str(root / 'share/gdal')
    env['PROJ_DATA'] = str(root / 'share/proj')
    env.pop('PROJ_LIB', None)
    for variable in ('LD_LIBRARY_PATH', 'LD_PRELOAD', 'DYLD_LIBRARY_PATH',
                     'DYLD_FALLBACK_LIBRARY_PATH', 'DYLD_INSERT_LIBRARIES'):
        env.pop(variable, None)
    rid = manifest['rid']
    if rid.startswith('win-'):
        exe = root / 'contract.exe'
        subprocess.run(['cl', '/nologo', '/TC', '/I' + str(root / 'include'), str(source),
                        '/Fe:' + str(exe), '/link', *links], cwd=root, check=True)
        env['PATH'] = str(lib) + os.pathsep + env['PATH']
    else:
        exe = root / 'contract'
        rpath = '@loader_path/lib' if rid.startswith('osx-') else '$ORIGIN/lib'
        options = [] if rid.startswith('osx-') else ['-Wl,-rpath-link,' + str(lib)]
        subprocess.run(['cc', '-I' + str(root / 'include'), str(source), *links,
                        '-Wl,-rpath,' + rpath, *options, '-o', str(exe)], cwd=root, check=True)
        if rid.startswith('osx-'):
            output = subprocess.check_output(['otool', '-L', str(exe)], text=True)
            dependencies = [line.strip().split()[0] for line in output.splitlines()[1:] if line.strip()]
            for dependency in dependencies:
                if dependency.startswith('@rpath/') and (lib / Path(dependency).name).is_file():
                    continue
                if not dependency.startswith(('/usr/lib/', '/System/Library/')):
                    raise ValueError(f'Bundle dependency has an invalid install name: {dependency}')
            expected = {'@rpath/' + manifest['linkNames'][key] for key in ('gdal', 'proj')}
        else:
            output = subprocess.check_output(['readelf', '-d', str(exe)], text=True)
            dependencies = re.findall(r'\(NEEDED\).*?\[(.*?)\]', output)
            expected = {manifest['linkNames'][key] for key in ('gdal', 'proj')}
            system = {'libc.so.6', 'libm.so.6', 'libpthread.so.0', 'libdl.so.2',
                      'librt.so.1', 'libgcc_s.so.1', 'libstdc++.so.6', 'libresolv.so.2',
                      'ld-linux-aarch64.so.1', 'ld-linux-x86-64.so.2'}
            if any(name not in system and not (lib / name).is_file() for name in dependencies):
                raise ValueError(f'Unresolved bundle dependency in {dependencies}')
        if not expected.issubset(dependencies):
            raise ValueError(f'Link dependencies {dependencies} do not include {expected}')
    subprocess.run([str(exe), manifest['gdalVersion'], manifest['projVersion']],
                   cwd=root, env=env, check=True, timeout=300)
