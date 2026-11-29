#!/usr/bin/env python3
"""Record build commands and render their timings and VSTest TRX results."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

sys.stdout.reconfigure(encoding='utf-8')


def record(args):
    start = time.time()
    status_path = None
    try:
        with tempfile.NamedTemporaryFile(delete=False) as marker:
            status_path = marker.name
        env = os.environ.copy()
        env['BUILD_TIMING_STATUS_FILE'] = status_path
        result = subprocess.run(args.command, env=env).returncode
    finally:
        elapsed = time.time() - start
        try:
            status = Path(status_path).read_text().strip() or 'executed'
            if 'result' not in locals() or result != 0:
                status = 'failed'
            path = Path(args.times)
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open('a', encoding='utf-8') as output:
                output.write(f'{args.component}\t{elapsed:.1f}\t{status}\t{int(start)}\n')
        except OSError as error:
            print(f'Could not record timing: {error}', file=sys.stderr)
        if status_path:
            Path(status_path).unlink(missing_ok=True)
    return result


def summary(args):
    print(f'## {args.title}\n')
    path = Path(args.times)
    if path.is_file():
        print('| Component | Duration | State |\n| --- | ---: | --- |')
        for line in path.read_text(encoding='utf-8-sig').splitlines():
            fields = line.split('\t')
            if len(fields) != 4:
                continue
            name, seconds, state, timestamp = fields
            if args.run_start and int(timestamp) < args.run_start:
                state = 'restored Docker layer (original timing)'
            print(f'| {name} | {seconds} s | {state} |')
        print()
    else:
        print('Timing data unavailable.\n')
    if args.trx:
        files = sorted(Path(args.trx).rglob('*.trx'))
        if not files:
            print('Test results unavailable (the test may not have started or produced a TRX file).')
        for file in files:
            try:
                root = ET.parse(file).getroot()
                counters = next((node for node in root.iter() if node.tag.endswith('}Counters') or node.tag == 'Counters'), None)
                if counters is None:
                    raise ValueError('missing counters')
                a = counters.attrib
                skipped = int(a.get('total', '0')) - int(a.get('executed', a.get('total', '0')))
                print(f"**{file.name}** - Passed: {a.get('passed', '0')}, Failed: {a.get('failed', '0')}, Skipped: {skipped}\n")
                for node in root.iter():
                    if node.tag.endswith('UnitTestResult') and node.get('outcome', '').lower() in ('failed', 'error', 'timeout', 'aborted'):
                        name = node.get('testName', '(unnamed test)').replace('\n', ' ').replace('|', '\\|')
                        print(f'- Failed: `{name.replace(chr(96), chr(39))}`')
            except (ET.ParseError, OSError, ValueError) as error:
                print(f'Could not read {file.name}: {error}')
    return 0


parser = argparse.ArgumentParser()
sub = parser.add_subparsers(dest='action', required=True)
run = sub.add_parser('run')
run.add_argument('--times', required=True)
run.add_argument('--component', required=True)
run.add_argument('command', nargs=argparse.REMAINDER)
report = sub.add_parser('summary')
report.add_argument('--times', required=True)
report.add_argument('--title', required=True)
report.add_argument('--trx')
report.add_argument('--run-start', type=int, default=0)
args = parser.parse_args()
if args.action == 'run':
    if args.command and args.command[0] == '--':
        args.command.pop(0)
    sys.exit(record(args))
sys.exit(summary(args))
