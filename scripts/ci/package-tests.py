#!/usr/bin/env python3
"""Run the package tests, and prove that every declared test ran.

Swift can pass while running fewer tests than the sources declare. This compares
the two by name, and allows only the skips listed here.
"""
import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import watched_run  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = ROOT / 'StenoKit'
# The only package tests and suites that may be skipped, each with its reason.
OPTIONAL = {
    'Real retained decoding preserves authoritative text across preview modes and production sinks':
        'replays chosen recordings, by hand only',
    'The shipped engines load the model and transcribe the test clip':
        'needs a speech engine built inside the checkout',
    'PromptIsolationIntegrationTests': 'needs the real engine, through scripts/test-prompt-isolation.sh',
}
# This test looks for work that holds up Swift's shared threads. A Mac with many
# cores has threads to spare, so it runs once more with a single one.
ONE_THREAD = 'helperPipeReadsDoNotOccupyCooperativeExecutor'
# How a test program ends when it has no test of that name.
NO_MATCH = 69
# A test goes by its description, or by its function when it has none.
DECLARATION = re.compile(r'^[ \t]*@Test(?:\(\s*"((?:[^"\\]|\\.)*)"|(?=[\s(]))', re.M)
FUNCTION = re.compile(r'\bfunc\s+(`[^`]+`|\w+)')
SUMMARY = re.compile(r'^. Test run with \d+ tests? in \d+ suites? (passed|failed) ', re.M)
PASSED = re.compile(r'^. Test (?!run with \d+ tests? in )(.+?)(?: with \d+ test cases?)? passed after [\d.]+ seconds', re.M)
COUNTED = re.compile(r'^. Test run with (\d+) tests? in ', re.M)
STARTED = re.compile(r'^. Test (?!run started|case passing )(.+?) started\.$', re.M)
FAILED = re.compile(r'^. Test (?!run with )(.+?)(?: with \d+ test cases?)? (?:failed after |recorded an issue )', re.M)
SKIPPED = re.compile(r'^. (Test|Suite) (.+?) skipped(?:\.|: .*)$', re.M)


def declared_tests(folder):
    names = Counter()
    for path in folder.rglob('*.swift'):
        text = path.read_text()
        for match in DECLARATION.finditer(text):
            name = match[1] and re.sub(r'\\(["\\])', r'\1', match[1])
            names[name or FUNCTION.search(text, match.end())[1].strip('`') + '()'] += 1
    return names


def verify(declared, log):
    """What was skipped, and everything that keeps this log from proving the declared tests."""
    def plain(name):
        return name[1:-1] if name.startswith('"') and name.endswith('"') else name
    errors = [] if declared else ['the sources declare no tests']
    summaries = SUMMARY.findall(log)
    if not summaries or set(summaries) != {'passed'}:
        errors.append('a test failed' if summaries else 'no test summary in the output')
    passed = Counter(map(plain, PASSED.findall(log)))
    found = {(kind, plain(name)) for kind, name in SKIPPED.findall(log)}
    skipped = sorted(name for _, name in found)
    errors += [f'skipped, but not listed as optional: {name}' for name in skipped if name not in OPTIONAL]
    optional = Counter({name: 1 for kind, name in found if kind == 'Test' and name in OPTIONAL})
    # A skipped suite does not name its tests, so each of them is listed as optional too.
    suites = [name for kind, name in found if kind == 'Suite' and name in OPTIONAL]
    optional.update({name: 1 for name in OPTIONAL if suites and name in declared and name not in optional and name not in passed})
    missing = declared - passed - optional
    # Swift sometimes loses a piece of its own output. A test that started has still passed when
    # Swift counted every declared test and all of them passed.
    if not errors and sum(map(int, COUNTED.findall(log))) == sum(declared.values()):
        missing -= Counter(map(plain, STARTED.findall(log))) - Counter(map(plain, FAILED.findall(log))) - passed
    errors += [f'declared, but did not pass: {name}' for name in sorted(missing.elements())]
    errors += [f'ran, but is not declared or ran twice: {name}' for name in sorted((passed - declared).elements())]
    return skipped, errors


def test_programs(products, tools):
    """The command that runs each test bundle, as `swift test` starts it. Some versions of Swift
    build one bundle for the package, others one for each test target."""
    helper = tools / 'libexec/swift/pm/swiftpm-testing-helper'
    for folder in sorted(products.glob('*.xctest')):
        bundle = folder / 'Contents/MacOS' / folder.stem
        yield [str(helper), '--test-bundle-path', str(bundle), '--filter', ONE_THREAD, str(bundle), '--testing-library', 'swift-testing']


def alone_with_one_thread(swift_options, log):
    """Whether ONE_THREAD passes with a single shared thread. Only the test program gets the setting:
    `swift test` is written in Swift too, and the version in Xcode 26.3 never gets anywhere with it."""
    def answer(*command):
        return Path(subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip())
    products = answer('swift', 'build', '--show-bin-path', *swift_options)
    platform = answer('xcrun', '--show-sdk-platform-path') / 'Developer'
    environment = {**os.environ, 'LIBDISPATCH_COOPERATIVE_POOL_STRICT': '1', 'LLVM_PROFILE_FILE': os.devnull,
                   'DYLD_FRAMEWORK_PATH': f'{platform}/Library/Frameworks:{platform}/Library/PrivateFrameworks',
                   'DYLD_LIBRARY_PATH': f'{products}:{platform}/usr/lib'}
    passed = 0
    for number, command in enumerate(test_programs(products, answer('xcrun', '--find', 'swift').parents[1])):
        part = log.with_name(f'{log.stem}-{number + 1}{log.suffix}')
        status, stuck = watched_run.run(command, part, echo=True, environment=environment)
        text = part.read_text(errors='replace')
        if stuck:
            return False
        if status == NO_MATCH and 'Test run with 1 test ' not in text:
            continue
        if status != 0 or 'Test run with 1 test ' not in text or set(SUMMARY.findall(text)) != {'passed'}:
            return False
        passed += 1
    return passed == 1


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--log', type=Path, required=True)
    parser.add_argument('--scratch-path', type=Path)
    args = parser.parse_args()
    declared = declared_tests(PACKAGE / 'Tests')
    # The same options as build-tests.sh, or everything compiles again.
    command = ['swift', 'test', '--package-path', str(PACKAGE), '--enable-code-coverage', '--disable-index-store',
               '-Xswiftc', '-warnings-as-errors', '-Xswiftc', '-Wwarning', '-Xswiftc', 'DeprecatedDeclaration']
    if args.scratch_path:
        command += ['--scratch-path', str(args.scratch_path)]
    status, stuck = watched_run.run(command, args.log, echo=True)
    skipped, errors = verify(declared, args.log.read_text(errors='replace'))
    if status != 0:
        errors.insert(0, f'swift test exited with status {status}')
    if stuck:
        errors.insert(0, f'the run was {stuck}')
    if not errors:
        options = ['--package-path', str(PACKAGE)]
        if args.scratch_path:
            options += ['--scratch-path', str(args.scratch_path)]
        if not alone_with_one_thread(options, args.log.with_name(f'{args.log.stem}-one-thread{args.log.suffix}')):
            errors.append(f'with one shared thread, {ONE_THREAD} did not pass: something waits on a thread that other work needs')
    for name in skipped:
        print(f'Skipped: {name}: {OPTIONAL.get(name, "not listed as optional")}')
    if errors:
        print('Error: the package tests did not all run and pass:', *errors, sep='\n  ', file=sys.stderr)
        return 1
    print(f'All {sum(declared.values())} declared package tests ran: {len(skipped)} skipped by design.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
