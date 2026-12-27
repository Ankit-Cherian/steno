#!/usr/bin/env python3
"""Run the built hosted tests in several app processes at once, and prove none was lost.

Most hosted test time is spent waiting for real animations and timers, one test
after another. Separate processes on the same runner wait at the same time.

Every shard after the first runs a named list of suites. The first runs every
test outside those lists, so a new, renamed or unlisted test always runs. The
timings file only balances the shards. When the shards finish, the tests
recorded in their result bundles must match the @Test declarations in the
sources exactly, with nothing missing and nothing run twice. Each must have
passed; only a test named in OPTIONAL may be skipped, and every suite in
REQUIRED must still be there. The pictures of every window must be there too.
"""

import argparse
from collections import Counter
import concurrent.futures
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import watched_run  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
TIMINGS = Path(__file__).with_name('hosted-test-timings.json')
TARGET = 'StenoTests'
# Written by AppRenderingTests after it has drawn every window.
MATRIX = 'render-matrix.csv'
DECLARATION = re.compile(r'^[ \t]*@Test(?=[\s(])', re.M)
FUNCTION = re.compile(r'\bfunc\s+(`[^`]+`|\w+)')
# The only tests that may be skipped, each with its reason. A test that needs a
# drawing window server is not optional: GitHub's Macs have one.
OPTIONAL = {
    'OverlayTransitionFrameTests/survey': 'saves pictures for a person to look at, and runs only when given a folder for them',
}
# The only tests that may end in an expected failure: each shows a fault that Steno still has.
# Swift fails a test like this once the fault is gone, and then it leaves this list.
KNOWN_ISSUES = {
    'DictationInterleavingTests/knownIssues': 'some things that happen in the middle of a dictation still go wrong; the table names each',
    'DictationPrivateWordsTests/leavingThePasswordFieldEarly': 'the mark for private words is lost when the field is left at once',
}
# A test can't read sources in the folders that macOS guards, so this one may also be
# skipped there. CI and scripts/land.py keep the sources elsewhere, and need it.
COVERAGE = 'TestTargetCoverageTests/everyTestFileIsCompiled'
GUARDED = ('Desktop', 'Documents', 'Downloads')

# The suites that drive real windows through their transitions. Deleting or
# emptying one must be deliberate.
REQUIRED = ('GroveBreakUIRenderingTests', 'HistoryTransitionTests', 'InsightsTransitionTests', 'LiveSwitchTransitionTests',
            'MenuPanelTransitionTests', 'OnboardingTransitionTests', 'SettingsTransitionTests', 'ShellTransitionTests',
            'TodayTransitionTests')


class HostedTestError(Exception):
    pass


def declared_tests_in(text, file_name):
    names = Counter()
    starts = [match.end() for match in DECLARATION.finditer(text)]
    for start, end in zip(starts, starts[1:] + [len(text)]):
        function = FUNCTION.search(text, start, end)
        if not function:
            raise HostedTestError(f'a @Test in {file_name} has no function')
        names[function.group(1).strip('`')] += 1
    return names


def declared_tests(sources):
    """How many times each test function name is declared under sources."""
    names = Counter()
    for path in sorted(sources.rglob('*.swift')):
        names += declared_tests_in(path.read_text(), path.name)
    if not names:
        raise HostedTestError(f'no @Test declarations under {sources}')
    return names


def declared_types(sources):
    pattern = re.compile(r'^(?![ \t]*//).*?\b(?:struct|class|enum|actor)[ \t]+(\w+)', re.M)
    return {name for path in sources.rglob('*.swift') for name in pattern.findall(path.read_text())}


def plan(timings, types, count):
    """Suites for each shard after the first, which takes everything else."""
    load = [float(timings['unlisted'])] + [0.0] * (count - 1)
    shards = [[] for _ in range(count)]
    # A listed suite that no longer exists is ignored; its tests, under any new
    # name, already belong to the first shard.
    suites = {name: seconds for name, seconds in timings['suites'].items() if name in types}
    for name, seconds in sorted(suites.items(), key=lambda item: (-item[1], item[0])):
        index = min(range(count), key=lambda candidate: (load[candidate], candidate))
        load[index] += seconds
        shards[index].append(name)
    if any(not shard for shard in shards[1:]):
        raise HostedTestError('not enough listed suites for that many shards')
    return shards[1:]


def selection(shards, index):
    if index == 0:
        return [f'-skip-testing:{TARGET}/{name}' for shard in shards for name in shard]
    return [f'-only-testing:{TARGET}/{name}' for name in shards[index - 1]]


def recorded_tests(document):
    """Each test case in a result bundle's test report, as (identifier, result)."""
    found = []

    def visit(node):
        if node.get('nodeType') == 'Test Case':
            found.append((node['nodeIdentifier'], node['result']))
            return
        for child in node.get('children', []):
            visit(child)

    for node in document['testNodes']:
        visit(node)
    return found


def without_arguments(identifier):
    return re.sub(r'\(.*\)$', '', identifier)


def function_name(identifier):
    return without_arguments(identifier.rsplit('/', 1)[-1]).strip('`')


def optional_tests(sources, home, environment):
    guarded = 'CI' not in environment and any(sources.resolve().is_relative_to(home.resolve() / folder) for folder in GUARDED)
    return {**OPTIONAL, COVERAGE: 'the sources are in a folder that macOS guards'} if guarded else OPTIONAL


def verify(declared, reports, optional=OPTIONAL):
    """Compare what every shard recorded with what the sources declare."""
    recorded = [test for report in reports for test in report]
    errors = []
    for identifier, count in sorted(Counter(identifier for identifier, _ in recorded).items()):
        if count > 1:
            errors.append(f'ran {count} times: {identifier}')
    for identifier, result in recorded:
        if result == 'Failed':
            errors.append(f'failed: {identifier}')
        elif result == 'Skipped':
            if without_arguments(identifier) not in optional:
                errors.append(f'skipped, but not listed as optional: {identifier}')
        elif result != 'Passed' and not (result == 'Expected Failure' and without_arguments(identifier) in KNOWN_ISSUES):
            errors.append(f'did not pass ({result}): {identifier}')
    passed = {identifier.split('/')[0] for identifier, result in recorded if result == 'Passed'}
    required = [*REQUIRED, *([] if COVERAGE in optional else [COVERAGE.split('/')[0]])]
    errors += [f'required suite did not run: {name}' for name in required if name not in passed]
    ran = Counter(function_name(identifier) for identifier in {identifier for identifier, _ in recorded})
    for name, count in sorted((declared - ran).items()):
        errors.append(f'declared but not run: {name} ({count})')
    for name, count in sorted((ran - declared).items()):
        errors.append(f'run but not declared: {name} ({count})')
    return errors


def run_shard(index, arguments, output, xctestrun, coverage):
    renders = output / f'shard-{index + 1}-renders'
    renders.mkdir()
    environment = dict(os.environ, TEST_RUNNER_STENO_UI_RENDER_OUTPUT=str(renders))
    command = ['xcodebuild', 'test-without-building', '-xctestrun', str(xctestrun),
               '-destination', 'platform=macOS', '-derivedDataPath', str(output / f'shard-{index + 1}-data'),
               '-resultBundlePath', str(output / f'shard-{index + 1}.xcresult'),
               '-parallel-testing-enabled', 'NO']
    if coverage:
        command += ['-enableCodeCoverage', 'YES']
    started = time.monotonic()
    status, stuck = watched_run.run(command + arguments, output / f'hosted-tests-{index + 1}.log', environment=environment)
    return status, stuck, time.monotonic() - started


def collect_renders(output, destination, count):
    """Put the pictures of every shard together, and say which files hold something."""
    destination.mkdir(parents=True, exist_ok=True)
    found = set()
    for index in range(1, count + 1):
        source = output / f'shard-{index}-renders'
        for path in sorted(item for item in source.rglob('*') if item.is_file()):
            target = destination / path.relative_to(source)
            if path.stat().st_size:
                found.add(str(path.relative_to(source)))
            if target.exists():
                target = target.with_name(f'shard-{index}-{target.name}')
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(path, target)
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--xctestrun-directory', type=Path, required=True, help='Build/Products from build-for-testing')
    parser.add_argument('--output', type=Path, required=True, help='a new directory for logs and result bundles')
    parser.add_argument('--renders', type=Path, required=True, help='where rendered images are collected')
    parser.add_argument('--shards', type=int, default=4)
    parser.add_argument('--sources', type=Path, default=ROOT / TARGET)
    parser.add_argument('--no-coverage', action='store_true')
    args = parser.parse_args()
    try:
        if args.shards < 2:
            raise HostedTestError('at least two shards are required')
        declared = declared_tests(args.sources)
        shards = plan(json.loads(TIMINGS.read_text()), declared_types(args.sources), args.shards)
        bundles = sorted(args.xctestrun_directory.resolve(strict=True).glob('*.xctestrun'))
        if len(bundles) != 1:
            raise HostedTestError(f'expected one .xctestrun file, found {len(bundles)}')
        output = args.output.resolve()
        output.mkdir(parents=True)
        with concurrent.futures.ThreadPoolExecutor(args.shards) as pool:
            runs = list(pool.map(lambda index: run_shard(index, selection(shards, index), output, bundles[0], not args.no_coverage),
                                 range(args.shards)))
        reports, errors = [], []
        for index, (status, stuck, seconds) in enumerate(runs, 1):
            print(f'::group::Hosted tests, shard {index}', flush=True)
            sys.stdout.buffer.write((output / f'hosted-tests-{index}.log').read_bytes())
            sys.stdout.buffer.flush()
            print('\n::endgroup::')
            report = subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(output / f'shard-{index}.xcresult')],
                                    capture_output=True)
            recorded = recorded_tests(json.loads(report.stdout)) if report.returncode == 0 else []
            reports.append(recorded)
            print(f'Shard {index}: {len(recorded)} tests in {seconds:.0f} seconds, exit status {status}')
            if stuck:
                errors.append(f'shard {index} was {stuck}')
            if status != 0:
                errors.append(f'shard {index} exited with status {status}')
            if report.returncode != 0:
                errors.append(f'shard {index} has no readable result bundle')
        optional = optional_tests(args.sources, Path.home(), os.environ)
        errors += verify(declared, reports, optional)
        if MATRIX not in collect_renders(output, args.renders, args.shards):
            errors.append(f'the pictures of the windows are missing: no {MATRIX}')
    except (OSError, ValueError, KeyError, HostedTestError) as error:
        print(f'Error: {error}', file=sys.stderr)
        return 1
    recorded = sorted(test for report in reports for test in report)
    for identifier, result in recorded:
        if result == 'Skipped':
            print(f'Skipped: {identifier}: {optional.get(without_arguments(identifier), "not listed as optional")}')
    if errors:
        print('Error: the hosted tests did not all run and pass:', file=sys.stderr)
        for error in errors:
            print(f'  {error}', file=sys.stderr)
        return 1
    results = Counter(result for _, result in recorded)
    print(f'All {sum(declared.values())} declared hosted tests are accounted for once across {args.shards} processes: '
          f'{results["Passed"]} passed, {results["Skipped"]} skipped.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
