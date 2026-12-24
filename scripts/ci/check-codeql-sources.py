#!/usr/bin/env python3
"""Fail unless a CodeQL database holds every source file its scan must read.

A traced build that misses a compiler call still produces a clean, smaller
result. This compares the source archive inside the finished database with the
files that the build had to compile.
"""

import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys
import zipfile

# Compiled only by the Acceptance configuration; project.yml excludes the same
# names from every other build.
ACCEPTANCE_PREFIX = 'Acceptance'
C_SUFFIXES = {'.c', '.cc', '.cpp', '.cxx'}


def database_sources(database, root):
    """Paths in the database's source archive that lie under root, relative to it."""
    prefix = str(root).lstrip('/').rstrip('/') + '/'
    with zipfile.ZipFile(database / 'src.zip') as archive:
        names = [name.lstrip('/') for name in archive.namelist() if not name.endswith('/')]
    return {name[len(prefix):] for name in names if name.startswith(prefix)}


def expected_swift(root):
    listed = subprocess.check_output(
        ['git', '-C', str(root), 'ls-files', '-z', '--', 'Steno', 'StenoKit/Sources/StenoKit', 'StenoKit/Package.swift'])
    paths = [Path(name) for name in listed.decode().split('\0') if name.endswith('.swift')]
    expected = {path.as_posix() for path in paths if not path.name.startswith(ACCEPTANCE_PREFIX)}
    for required in ('Steno/', 'StenoKit/Sources/StenoKit/', 'StenoKit/Package.swift'):
        if not any(path.startswith(required) for path in expected):
            raise ValueError(f'no expected source under {required}')
    return expected


def expected_cpp(root, build):
    """Every C and C++ file that the finished build has an object for, and the helper."""
    expected = {'runtime-helper/steno_whisper_runtime.cpp'}
    for entry in json.loads((build / 'compile_commands.json').read_text()):
        source = Path(entry['file'])
        # The compiler's own -o is relative to the entry's directory. CMake's
        # 'output' field is not: it starts at the top of the build.
        command = shlex.split(entry['command'])
        output = Path(entry['directory']) / command[command.index('-o') + 1]
        # Objective-C is outside CodeQL's C and C++ analysis. A target that this
        # build does not need has an entry but no object.
        if source.suffix in C_SUFFIXES and output.is_file():
            expected.add(source.resolve().relative_to(root).as_posix())
    if len(expected) < 2:
        raise ValueError('the native build compiled no C or C++ source')
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--language', required=True, choices=('swift', 'cpp'))
    parser.add_argument('--databases', required=True, help='the db-locations output of codeql-action/analyze')
    parser.add_argument('--root', type=Path, default=Path('.'))
    parser.add_argument('--build', type=Path, help='the CMake build directory, for cpp')
    args = parser.parse_args()
    try:
        root = args.root.resolve(strict=True)
        database = Path(json.loads(args.databases)[args.language])
        if args.language == 'swift':
            expected = expected_swift(root)
        else:
            if args.build is None:
                raise ValueError('--build is required for cpp')
            expected = expected_cpp(root, args.build.resolve(strict=True))
        missing = sorted(expected - database_sources(database, root))
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        print(f'Error: could not compare the scanned sources: {error}', file=sys.stderr)
        return 1
    if missing:
        print(f'Error: the {args.language} scan did not read {len(missing)} of {len(expected)} sources:', file=sys.stderr)
        for path in missing:
            print(f'  {path}', file=sys.stderr)
        return 1
    print(f'The {args.language} scan read all {len(expected)} expected sources.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
