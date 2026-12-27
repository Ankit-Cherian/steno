"""Sharding must never lose, repeat or hide a hosted test."""
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / 'scripts/ci/hosted-tests.py'
SPEC = importlib.util.spec_from_file_location('hosted_tests', SCRIPT)
HOSTED = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(HOSTED)

SOURCES = {
    'Slow.swift': '@Suite("Slow")\nstruct SlowTests {\n    @Test func first() {}\n    @Test("Named", arguments: [1, 2])\n'
                  '    func second(value: Int) {}\n}\n',
    'Other.swift': '@MainActor struct OtherTests {\n    @Test\n    func first() {}\n}\n@Test("Free") func alone() {}\n',
    'Coverage.swift': 'struct TestTargetCoverageTests {\n    @Test func everyTestFileIsCompiled() {}\n}\n',
}
TIMINGS = {'unlisted': 1.0, 'suites': {'SlowTests': 5.0, 'RenamedTests': 50.0}}
COVERAGE = (HOSTED.COVERAGE + '()', 'Passed')
ALL = [('SlowTests/first()', 'Passed'), ('SlowTests/second(value:)', 'Passed'), ('OtherTests/first()', 'Passed'), COVERAGE, ('alone()', 'Passed')]

# Stands in for xcodebuild and xcresulttool: it applies the test selection the
# way Xcode does and records the tests that a scenario says were reported.
FAKE = '''#!{python}
import json, os, pathlib, sys
arguments, scenario = sys.argv[1:], json.loads(os.environ['SCENARIO'])
if arguments[0] == 'xcresulttool':
    print(pathlib.Path(arguments[-1]).read_text())
    raise SystemExit(0)
assert arguments[0] == 'test-without-building'
only = [a.split('/', 1)[1] for a in arguments if a.startswith('-only-testing:')]
skip = [a.split('/', 1)[1] for a in arguments if a.startswith('-skip-testing:')]
assert not (only and skip)
suite = lambda name: name.split('/')[0]
chosen = [t for t in scenario['tests'] if (suite(t[0]) in only if only else suite(t[0]) not in skip)]
if not only:
    chosen += scenario.get('extra', [])
renders = pathlib.Path(os.environ['TEST_RUNNER_STENO_UI_RENDER_OUTPUT'])
(renders / 'sheet.txt').write_text(' '.join(only))
if only and scenario.get('matrix', 'rows') is not None:
    (renders / 'render-matrix.csv').write_text(scenario.get('matrix', 'rows'))
cases = [dict(nodeType='Test Case', nodeIdentifier=name, result=result) for name, result in chosen]
bundle = arguments[arguments.index('-resultBundlePath') + 1]
if not (only and scenario.get('crash')):
    pathlib.Path(bundle).write_text(json.dumps(dict(testNodes=[dict(nodeType='Unit test bundle', children=cases)])))
raise SystemExit(65 if any(result == 'Failed' for _, result in chosen) else scenario.get('status', 0))
'''


class HostedTestRunTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-hosted-shards-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for name, text in SOURCES.items():
            (self.root / 'StenoTests').mkdir(exist_ok=True)
            (self.root / 'StenoTests' / name).write_text(text)
        (self.root / 'Products').mkdir()
        (self.root / 'Products/Steno.xctestrun').write_text('')
        (self.root / 'bin').mkdir()
        for tool in ('xcodebuild', 'xcrun'):
            (self.root / 'bin' / tool).write_text(FAKE.replace('{python}', sys.executable))
            (self.root / 'bin' / tool).chmod(0o755)
        # The script reads the timings file beside it, so it runs from a copy.
        (self.root / 'ci').mkdir()
        script, replaced = re.subn(r"^REQUIRED = \(.*?\)$", "REQUIRED = ('SlowTests',)", SCRIPT.read_text(), flags=re.M | re.S)
        self.assertEqual(replaced, 1)
        (self.root / 'ci/hosted-tests.py').write_text(script)
        (self.root / 'ci/watched_run.py').write_text(SCRIPT.with_name('watched_run.py').read_text())
        (self.root / 'ci/hosted-test-timings.json').write_text(json.dumps(TIMINGS))

    def run_shards(self, **scenario):
        scenario.setdefault('tests', ALL)
        return subprocess.run(
            [sys.executable, str(self.root / 'ci/hosted-tests.py'), '--xctestrun-directory', str(self.root / 'Products'),
             '--output', str(self.root / 'output'), '--renders', str(self.root / 'renders'), '--shards', '2',
             '--sources', str(self.root / 'StenoTests')],
            capture_output=True, text=True,
            env={**os.environ, 'PATH': f"{self.root / 'bin'}{os.pathsep}{os.environ['PATH']}", 'SCENARIO': json.dumps(scenario)})

    def assert_fails(self, message, **scenario):
        result = self.run_shards(**scenario)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(message, result.stderr)

    def test_every_declared_test_runs_once(self):
        result = self.run_shards()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('All 5 declared hosted tests are accounted for once across 2 processes: 5 passed, 0 skipped.', result.stdout)
        # Images from every shard are kept, even when two share a name.
        self.assertEqual(sorted(path.name for path in (self.root / 'renders').iterdir()), ['render-matrix.csv', 'shard-2-sheet.txt', 'sheet.txt'])

    def assert_optional_test_may_be_skipped(self, name):
        (self.root / 'StenoTests/Survey.swift').write_text('struct OverlayTransitionFrameTests {\n    @Test func survey() {}\n}\n')
        result = self.run_shards(tests=ALL + [(f'OverlayTransitionFrameTests/{name}', 'Skipped')])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f'Skipped: OverlayTransitionFrameTests/{name}: saves pictures', result.stdout)
        self.assertIn('5 passed, 1 skipped.', result.stdout)

    def test_optional_test_may_be_skipped_and_is_counted_apart(self):
        self.assert_optional_test_may_be_skipped('survey()')

    def test_optional_test_with_arguments_may_be_skipped(self):
        self.assert_optional_test_may_be_skipped('survey(look:)')

    def test_any_other_skipped_test_fails(self):
        self.assert_fails('skipped, but not listed as optional: alone()', tests=ALL[:-1] + [('alone()', 'Skipped')])

    def test_a_namesake_of_an_optional_test_is_not_optional(self):
        (self.root / 'StenoTests/Survey.swift').write_text('struct NewTests {\n    @Test func survey() {}\n}\n')
        self.assert_fails('skipped, but not listed as optional: NewTests/survey()', tests=ALL + [('NewTests/survey()', 'Skipped')])

    def test_expected_failure_fails(self):
        self.assert_fails('did not pass (Expected Failure): alone()', tests=ALL[:-1] + [('alone()', 'Expected Failure')])

    def test_only_a_listed_test_may_show_a_known_fault(self):
        [name, *_] = HOSTED.KNOWN_ISSUES
        for result, errors in (('Expected Failure', 0), ('Failed', 1), ('Unknown', 1)):
            with self.subTest(result=result):
                declared = HOSTED.Counter([HOSTED.function_name(f'{name}()')])
                found = [error for error in HOSTED.verify(declared, [[(f'{name}()', result)]]) if not error.startswith('required suite')]
                self.assertEqual(len(found), errors, found)

    def test_known_faults_are_still_marked_in_their_tests(self):
        for identifier, reason in HOSTED.KNOWN_ISSUES.items():
            suite, name = identifier.split('/')
            with self.subTest(test=identifier):
                self.assertTrue(reason.strip())
                texts = [path.read_text() for path in (ROOT / 'StenoTests').rglob('*.swift')]
                self.assertTrue(any(re.search(rf'\bstruct\s+{suite}\b', text) and re.search(rf'\bfunc {name}\b', text) and 'withKnownIssue(' in text
                                    for text in texts))

    def test_dropped_test_fails(self):
        self.assert_fails('declared but not run: second (1)', tests=[test for test in ALL if 'second' not in test[0]])

    def test_a_required_suite_that_was_deleted_or_only_skipped_fails(self):
        (self.root / 'StenoTests/Slow.swift').unlink()
        (self.root / 'ci/hosted-test-timings.json').write_text(json.dumps({'unlisted': 1.0, 'suites': {'OtherTests': 5.0}}))
        self.assert_fails('required suite did not run: SlowTests', tests=ALL[2:])
        (self.root / 'output').rename(self.root / 'first-output')
        (self.root / 'StenoTests/Coverage.swift').unlink()
        self.assert_fails('required suite did not run: TestTargetCoverageTests', tests=[ALL[2], ALL[4]])

    def test_dropped_test_that_shares_its_name_fails(self):
        self.assert_fails('declared but not run: first (1)', tests=ALL[1:])

    def test_test_that_ran_in_two_shards_fails(self):
        self.assert_fails('ran 2 times: SlowTests/first()', extra=[ALL[0]])

    def test_undeclared_test_fails(self):
        self.assert_fails('run but not declared: stale (1)', extra=[('OldTests/stale()', 'Passed')])

    def test_failed_test_fails(self):
        self.assert_fails('failed: SlowTests/first()', tests=[('SlowTests/first()', 'Failed')] + ALL[1:])

    def test_unknown_result_fails(self):
        self.assert_fails('did not pass (Cancelled)', tests=[('SlowTests/first()', 'Cancelled')] + ALL[1:])

    def test_nonzero_exit_fails_even_when_every_test_passed(self):
        self.assert_fails('shard 1 exited with status 70', status=70)

    def test_missing_or_empty_pictures_fail_even_when_an_old_set_is_there(self):
        (self.root / 'renders').mkdir()
        (self.root / 'renders/render-matrix.csv').write_text('old rows')
        self.assert_fails('pictures of the windows are missing', matrix=None)
        (self.root / 'output').rename(self.root / 'first-output')
        self.assert_fails('pictures of the windows are missing', matrix='')

    def test_the_coverage_test_may_be_skipped_only_where_macos_guards_the_sources(self):
        self.assert_fails('skipped, but not listed as optional: TestTargetCoverageTests', tests=[(name, 'Skipped' if name == COVERAGE[0] else result)
                                                                                                for name, result in ALL])
        home = self.root / 'home'
        for folder, environment, allowed in (('Desktop/Steno', {}, True), ('Documents/a/b', {}, True), ('Desktop/Steno', {'CI': 'true'}, False),
                                             ('code/Steno', {}, False), ('../Desktop/Steno', {}, False)):
            with self.subTest(folder=folder, environment=environment):
                optional = HOSTED.optional_tests(home / folder, home, environment)
                errors = HOSTED.verify(HOSTED.Counter(everyTestFileIsCompiled=1), [[(COVERAGE[0], 'Skipped')]], optional)
                self.assertEqual(not any('Coverage' in error for error in errors), allowed)
        self.assertIn('required suite did not run: TestTargetCoverageTests', HOSTED.verify(HOSTED.Counter(), []))

    def test_shard_without_a_result_bundle_fails(self):
        self.assert_fails('shard 2 has no readable result bundle', crash=True)


class HostedTestPlanTests(unittest.TestCase):
    def test_unlisted_suites_stay_in_the_first_shard(self):
        shards = HOSTED.plan({'unlisted': 1, 'suites': {'A': 9, 'B': 5, 'C': 4, 'Gone': 99}}, {'A', 'B', 'C', 'New'}, 3)
        # C balances into the first shard, so it is not named; New and a renamed Gone run there too.
        self.assertEqual(shards, [['A'], ['B']])
        self.assertEqual(HOSTED.selection(shards, 0),
                         ['-skip-testing:StenoTests/A', '-skip-testing:StenoTests/B'])
        self.assertEqual(HOSTED.selection(shards, 2), ['-only-testing:StenoTests/B'])

    def test_suite_types_are_found_with_any_attributes(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / 'T.swift').write_text(
                '@Suite("Two words") struct Inline {}\n@MainActor\nfinal class Plain {}\n// struct Comment\n'
                '@Suite("Live", .serialized) @MainActor struct Several {}\n')
            self.assertEqual(HOSTED.declared_types(Path(directory)), {'Inline', 'Plain', 'Several'})

    def test_a_shard_without_suites_is_refused(self):
        # With no names to select, Xcode would run every test in that shard.
        with self.assertRaises(HOSTED.HostedTestError):
            HOSTED.plan({'unlisted': 1, 'suites': {'A': 9}}, {'A'}, 3)

    def test_checked_in_timings_fill_the_shards_that_ci_uses(self):
        timings = json.loads(HOSTED.TIMINGS.read_text())
        shards = HOSTED.plan(timings, HOSTED.declared_types(ROOT / 'StenoTests'), 4)
        self.assertTrue(all(shards))

    def test_required_suites_still_exist(self):
        self.assertEqual(set(HOSTED.REQUIRED) - HOSTED.declared_types(ROOT / 'StenoTests'), set())

    def test_optional_tests_still_exist_and_have_a_reason(self):
        for identifier, reason in {**HOSTED.OPTIONAL, HOSTED.COVERAGE: HOSTED.GUARDED[0]}.items():
            suite, name = identifier.split('/')
            with self.subTest(test=identifier):
                self.assertTrue(reason.strip())
                texts = [path.read_text() for path in (ROOT / 'StenoTests').rglob('*.swift')]
                self.assertTrue(any(re.search(rf'\bstruct\s+{suite}\b', text) and HOSTED.declared_tests_in(text, suite)[name]
                                    for text in texts))

    def test_every_declaration_in_the_repository_is_found(self):
        declared = HOSTED.declared_tests(ROOT / 'StenoTests')
        lines = sum(line.lstrip().startswith('@Test') for path in (ROOT / 'StenoTests').rglob('*.swift')
                    for line in path.read_text().splitlines())
        self.assertEqual(sum(declared.values()), lines)


if __name__ == '__main__':
    unittest.main()
