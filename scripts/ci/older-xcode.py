#!/usr/bin/env python3
"""Compile Steno with the compiler that GitHub and the releases use, or its closest relative.

GitHub's Macs have an older Xcode than the maintainer may have. Code that only the
newer one accepts would pass every check here and stop main after the merge. Apple's
Command Line Tools for that Xcode hold the same compiler and SDK, and those for the
one before it the same SDK and a compiler that is one small update older. This compiles
the package, its tests, the app and the app tests with either. It runs nothing.

Those tools have no macro for @Entry, so the app is compiled from a copy in which
each one is written out by hand.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess
import sys
import time

# What GitHub builds with. test_older_xcode.py compares it with every workflow.
XCODE, SDK = '26.3', '26.2'
# Xcode 26.3 has Swift 6.2.4, and 26.2 has 6.2.3.
SWIFT = ('6.2.4', '6.2.3')
TOOLS = Path('/Library/Developer/CommandLineTools')
ROOT = Path(__file__).resolve().parents[2]
# As in build-tests.sh.
STRICT = ['-warnings-as-errors', '-Wwarning', 'DeprecatedDeclaration']
ENTRY = re.compile(r'^([ \t]*)@Entry\s+var\s+(\w+)[ \t]*(?::([^=\n]+))?(?:=(.+))?', re.MULTILINE)


def tools_problem(tools):
    """Why these tools can't stand in for GitHub's Xcode, or None."""
    try:
        version = subprocess.run([tools / 'usr/bin/swiftc', '--version'], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return f'there are no Command Line Tools in {tools}'
    found = re.search(r'Apple Swift version (\S+)', version)
    if not found or found[1] not in SWIFT:
        return f'the Command Line Tools have Swift {found[1] if found else "of an unknown version"}, not {SWIFT[0]}'
    if not (tools / f'SDKs/MacOSX{SDK}.sdk').is_dir():
        return f'the Command Line Tools have no macOS {SDK} SDK'
    return None


def written_out(source):
    """The source with each @Entry as the code that the macro stands for."""
    def expand(match):
        indent, name, kind, value = match[1], match[2], (match[3] or '').strip(), (match[4] or '').strip()
        if not kind and value in ('true', 'false'):
            kind = 'Bool'
        if not value and kind.endswith('?'):
            value = 'nil'
        if not kind or not value:
            raise ValueError(f'give {name} a type, so that this check can write out its @Entry')
        return (f'{indent}var {name}: {kind} {{ get {{ self[EntryKey_{name}.self] }} set {{ self[EntryKey_{name}.self] = newValue }} }}\n'
                f'{indent}private struct EntryKey_{name}: EnvironmentKey {{ static var defaultValue: {kind} {{ {value} }} }}')
    result = ENTRY.sub(expand, source)
    if re.search(r'^[^/\n"]*@Entry\b', result, re.MULTILINE):
        raise ValueError('an @Entry is written in a way that this check cannot read')
    return result


def copy_sources(root, copy):
    """The Swift files of the app and of its tests, as project.yml groups them.
    Only these are compiled, so a file left in the copy by an earlier run does no harm."""
    project = (root / 'project.yml').read_text()
    shared = re.findall(r'''^\s*- path: ["']?(StenoKit/Tests/[^"'\s]+\.swift)["']?\s*$''', project, re.MULTILINE)
    if len(shared) != project.count('StenoKit/Tests/'):
        raise ValueError('project.yml lists package test files in a way that this check cannot read')
    app, tests = [], []
    for path in sorted([*(root / 'Steno').rglob('*.swift'), *(root / 'StenoTests').rglob('*.swift'), *(root / name for name in shared)]):
        name = path.relative_to(root)
        target = copy / name
        target.parent.mkdir(parents=True, exist_ok=True)
        try:
            target.write_text(written_out(path.read_text()))
        except ValueError as error:
            raise ValueError(f'{name}: {error}') from None
        if name.parts[0] != 'Steno' or name.parts[1] == 'Acceptance':
            tests.append(str(name))
        if name.parts[0] == 'Steno' and not name.name.startswith('Acceptance'):
            app.append(str(name))
    if not app or not tests:
        raise ValueError('the app or its tests have no Swift files')
    return app, tests


def run(label, command, log, folder, environment):
    started = time.monotonic()
    with log.open('w') as output:
        status = subprocess.run(command, cwd=folder, env=environment, stdout=output, stderr=subprocess.STDOUT).returncode
    print(f'{label}: {"compiled" if status == 0 else "FAILED"} in {time.monotonic() - started:.0f} s', flush=True)
    if status != 0:
        text = log.read_text(errors='replace')
        errors = list(dict.fromkeys(line for line in text.splitlines() if re.search(r'\berror:', line)))
        print('\n'.join(errors[:20]) or text[-4000:], flush=True)
    return status == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--output', type=Path, help='a folder for builds and logs. It can be used again')
    parser.add_argument('--available', action='store_true', help='only say whether this Mac has the right tools')
    args = parser.parse_args()
    if not args.available and args.output is None:
        parser.error('--output is required')
    problem = tools_problem(TOOLS)
    if problem:
        print(f'{problem}. Install "Command Line Tools for Xcode {XCODE}" from developer.apple.com/download/all', file=sys.stderr)
        return 3
    if args.available:
        return 0

    output = args.output.resolve()
    logs, copy, modules = output / 'logs', output / 'copy', output / 'modules'
    for folder in (logs, copy, modules):
        folder.mkdir(parents=True, exist_ok=True)
    environment = {**os.environ, 'DEVELOPER_DIR': str(TOOLS)}
    testing = ['-F', str(TOOLS / 'Library/Developer/Frameworks'), '-plugin-path', str(TOOLS / 'usr/lib/swift/host/plugins/testing'),
               '-Xfrontend', '-disable-cross-import-overlays']
    package = ['xcrun', 'swift', 'build', '--build-tests', '--disable-index-store', '--package-path', str(ROOT / 'StenoKit'),
               '--scratch-path', str(output / 'package'), '--sdk', str(TOOLS / f'SDKs/MacOSX{SDK}.sdk')]
    for option in [*STRICT, *testing]:
        package += ['-Xswiftc', option]
    try:
        app, tests = copy_sources(ROOT, copy)
    except (OSError, ValueError) as error:
        print(f'Error: {error}', file=sys.stderr)
        return 1
    if not run('the package and its tests', package, logs / 'package.log', ROOT, environment):
        return 1

    built = output / 'package/arm64-apple-macosx/debug'
    common = [str(TOOLS / 'usr/bin/swiftc'), '-D', 'DEBUG', '-swift-version', '6', '-target', 'arm64-apple-macosx13.0',
              '-sdk', str(TOOLS / f'SDKs/MacOSX{SDK}.sdk'), '-I', str(built / 'Modules'),
              '-Xcc', f'-fmodule-map-file={built}/StenoAudioRestart.build/module.modulemap', '-j', str(os.cpu_count() or 4), *STRICT]

    def check_app():
        return run('the app', [*common, '-typecheck', '-module-name', 'Steno', *app], logs / 'app.log', copy, environment)

    def check_tests():
        module = [*common, '-emit-module', '-enable-testing', '-module-name', 'Steno',
                  '-emit-module-path', str(modules / 'Steno.swiftmodule'), *app]
        return (run("the app's interface", module, logs / 'interface.log', copy, environment)
                and run('the app tests', [*common, '-typecheck', '-module-name', 'StenoTests', '-D', 'STENO_ACCEPTANCE',
                                          '-I', str(modules), *testing, *tests], logs / 'app-tests.log', copy, environment))

    with ThreadPoolExecutor(2) as pool:
        passed = [future.result() for future in [pool.submit(check_app), pool.submit(check_tests)]]
    if not all(passed):
        print(f'Error: the older compiler does not accept this code, so Xcode {XCODE} on GitHub would probably refuse it too.', file=sys.stderr)
        return 1
    print('The older compiler accepts the Debug code of the package, the app and their tests.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
