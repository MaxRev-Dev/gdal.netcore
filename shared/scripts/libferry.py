#!/usr/bin/env python3
"""Stage the native files of a package with libferry (https://github.com/MaxRev-Dev/libferry).

libferry finds every library that the seeds need, copies them, renames the bundled
ones to <name>-maxrev (the header of unique-native-names.sh says why) and checks the
result. Run by the collect-deps-makefile of each platform; standard library only.
"""
import argparse
import hashlib
import io
import json
import shutil
import subprocess
import tarfile
import tempfile
import time
import urllib.request
from http.client import HTTPException
from pathlib import Path

# The libferry release and the SHA-256 of its archives. Change them together.
VERSION = '0.1.0'
SHA256 = {
    'linux-x64': 'a9e6223845621793ba5b0896622889566c5f125ee08ec86694e6231a6eba2684',
    'linux-arm64': '6cfc05f577102e450606c5e4237381cc9965b4976a47f7c3b41128ca7d31e488',
    'osx-x64': 'e99469dd5a5e805ff13102f54078cc28ca97ecea1cd02d10260d6ac903dc94c2',
    'osx-arm64': '576aca21c1eed24cee7927eb7101a136eb9860398270217732070dabfc2c9c93',
}


def download(rid, folder):
    """Download the pinned release and return the path of its program."""
    url = f'https://github.com/MaxRev-Dev/libferry/releases/download/v{VERSION}/libferry-{rid}.tar.gz'
    for attempt in range(1, 6):
        try:
            with urllib.request.urlopen(url, timeout=30) as response:
                archive = response.read()
            break
        except (OSError, HTTPException) as error:
            print(f'libferry download failed ({attempt}/5): {error}', flush=True)
            if attempt == 5:
                raise
            time.sleep(5)
    if hashlib.sha256(archive).hexdigest() != SHA256[rid]:
        raise SystemExit(f'error: {url} does not match its pinned SHA-256')
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        member = next(m for m in tar if m.isfile() and Path(m.name).stem == 'libferry')
        program = folder / Path(member.name).name
        program.write_bytes(tar.extractfile(member).read())
    program.chmod(0o755)
    return program


def run(*command):
    code = subprocess.run(command).returncode
    if code:
        raise SystemExit(f'error: {Path(command[0]).name} failed with exit code {code}')


def is_script(path):
    with open(path, 'rb') as file:
        return file.read(2) == b'#!'


def config_text(args, bundle):
    """libferry's TOML settings. JSON strings and string lists are valid TOML."""
    tools = f'tools/{args.rid}'
    lines = [
        'schema_version = 1',
        f'target = "{args.rid}"',
        f'output = {json.dumps(str(bundle))}',
        f'search_roots = {json.dumps([str(root.resolve()) for root in args.search_root])}',
        '[layout]',
        f'library_dir = "runtimes/{args.rid}/native"',
        f'executable_dir = "{tools}"',
        'macho_identity_style = "rpath"',  # plugins load @rpath/libgdal.<N>.dylib; no effect on Linux
        '[rename]',
        'mode = "suffix"',
        'suffix = "-maxrev"',
        f'keep = {json.dumps(args.keep)}',
    ]
    if args.glibc_floor:
        lines += ['[policy]', f'glibc_floor = "{args.glibc_floor}"']
    for seed in args.seeds:
        path = json.dumps(str(seed.absolute()))
        if is_script(seed):  # such as gdal-config, goes next to the tools
            lines += ['[[extras]]', f'source = {path}', 'kind = "data"', f'destination = "{tools}/{seed.name}"']
        else:
            lines += ['[[seeds]]', f'path = {path}']
    return '\n'.join(lines) + '\n'


def remove_rpath(tool, rid):
    """Remove the search path that libferry gives a tool, ../../runtimes/<rid>/native.

    Apps get the tools in their output root, so that path leaves the app folder and could
    load a planted library. MaxRev.Gdal.CLI.PathInitializer sets the library path instead.
    """
    if rid.startswith('linux-'):
        run('patchelf', '--remove-rpath', tool)
    elif rid.startswith('osx-'):
        run('install_name_tool', '-delete_rpath', f'@loader_path/../../runtimes/{rid}/native', tool)
        run('codesign', '--force', '--sign', '-', tool)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--rid', required=True, choices=SHA256)
    parser.add_argument('--output', required=True, type=Path,
                        help='package root; gets runtimes/<rid>/native and tools/<rid>')
    parser.add_argument('--search-root', required=True, action='append', type=Path,
                        help='folder with libraries, searched in order; a library in none of them is an error')
    parser.add_argument('--keep', default=[], action='append', help='file name pattern not to rename')
    parser.add_argument('--glibc-floor', help='newest glibc version the files may need')
    parser.add_argument('seeds', nargs='+', type=Path, help='libraries, tools and scripts to ship under their own names')
    args = parser.parse_args()

    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp).resolve()
        libferry = download(args.rid, work)
        bundle, config, plan = work / 'bundle', work / 'config.toml', work / 'plan.json'
        config.write_text(config_text(args, bundle), encoding='utf-8')
        run(libferry, 'plan', '--config', config, '--plan-file', plan)
        run(libferry, 'apply', '--plan-file', plan)
        run(libferry, 'check', '--config', config)
        for tool in (bundle / 'tools' / args.rid).iterdir():
            if not is_script(tool):
                remove_rpath(tool, args.rid)
        shutil.copytree(bundle, args.output, dirs_exist_ok=True)


if __name__ == '__main__':
    main()
