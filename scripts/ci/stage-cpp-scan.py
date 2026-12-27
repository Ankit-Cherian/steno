#!/usr/bin/env python3
"""Collect the C and C++ files that Steno ships, for the scan that needs no build.

The engine comes from its pinned revision with Steno's patch applied. The files
are listed in cpp-scan-files.txt. The scan with a build, on main, fails when it
reads a file that the list leaves out.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys

SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parents[1]
LIST = SCRIPTS / 'cpp-scan-files.txt'


def listed():
    names = LIST.read_text().split()
    if len(names) != len(set(names)) or any('..' in name.split('/') or not name.startswith(('engine/', 'runtime-helper/')) for name in names):
        raise ValueError(f'{LIST.name} must name each file once, under engine/ or runtime-helper/')
    return names


def stage(engine, output):
    revision = json.loads((SCRIPTS / 'runtime-lock.json').read_text())['whisper']['revision']
    output.mkdir(parents=True)
    source = Path(subprocess.run(
        [sys.executable, str(SCRIPTS / 'prepare-patched-runtime.py'), '--root', str(engine),
         '--build-dir', str(output.with_name(output.name + '-engine')), '--revision', revision],
        check=True, stdout=subprocess.PIPE, text=True).stdout.strip())
    names = listed()
    for name in names:
        origin = source / name.removeprefix('engine/') if name.startswith('engine/') else ROOT / name
        target = output / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(origin, target)
    return len(names)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--engine', type=Path, required=True, help='a clean checkout of the pinned engine')
    parser.add_argument('--output', type=Path, required=True, help='a new directory')
    args = parser.parse_args()
    try:
        count = stage(args.engine, args.output)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f'Error: the files to scan could not be collected: {error}', file=sys.stderr)
        return 1
    print(f'Collected {count} files in {args.output}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
