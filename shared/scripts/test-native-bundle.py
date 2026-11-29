#!/usr/bin/env python3
"""Compile and run the native contract solely against an extracted bundle."""
import json
import hashlib
import os
from pathlib import Path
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
        env['DYLD_LIBRARY_PATH' if rid.startswith('osx-') else 'LD_LIBRARY_PATH'] = str(lib)
    subprocess.run([str(exe), manifest['gdalVersion'], manifest['projVersion']],
                   cwd=root, env=env, check=True, timeout=300)
