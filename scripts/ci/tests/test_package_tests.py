"""Package tests that did not run cannot pass."""
from collections import Counter
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('package_tests', ROOT / 'scripts/ci/package-tests.py')
PACKAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGE)
SUITE = 'PromptIsolationIntegrationTests'
ALONE, INSIDE = 'The shipped engines load the model and transcribe the test clip', \
    'Real retained decoding preserves authoritative text across preview modes and production sinks'
DECLARED = Counter(['Adds a term', 'Keeps "kind of" literal', 'savesOnce()', 'Every size', ALONE, INSIDE, 'Reads a score'])
LOG = f'''➜ Suite {SUITE} skipped.
◇ Test "Adds a term" started.
✔ Test "Adds a term" passed after 0.001 seconds.
✔ Test "Keeps "kind of" literal" passed after 0.001 seconds.
✔ Test savesOnce() passed after 0.001 seconds.
✔ Test "Every size" with 14 test cases passed after 0.001 seconds.
➜ Test "{ALONE}" skipped: "By hand only"
✔ Test run with 6 tests in 2 suites passed after 1.2 seconds.
✔ Test "Reads a score" passed after 0.001 seconds.
✔ Test run with 1 test in 1 suite passed after 0.1 seconds.
'''


class PackageTestNames(unittest.TestCase):
    def errors(self, log, declared=DECLARED):
        return PACKAGE.verify(declared, log)[1]

    def test_all_declared_tests_ran(self):
        self.assertEqual(PACKAGE.verify(DECLARED, LOG), (sorted([SUITE, ALONE]), []))

    def test_a_missing_test_fails(self):
        self.assertEqual(self.errors(LOG, DECLARED + Counter(['New'])), ['declared, but did not pass: New'])
        self.assertEqual(self.errors(LOG.replace(f'➜ Suite {SUITE} skipped.\n', '')), [f'declared, but did not pass: {INSIDE}'])

    def test_a_result_that_swift_lost_counts_only_when_the_totals_agree(self):
        passed = '✔ Test "Adds a term" passed after 0.001 seconds.\n'
        lost = LOG.replace(passed, '')
        gone = ['declared, but did not pass: Adds a term']
        self.assertEqual(self.errors(lost), [])
        self.assertEqual(self.errors(lost.replace('with 6 tests', 'with 5 tests')), gone)
        self.assertEqual(self.errors(lost.replace('◇ Test "Adds a term" started.\n', '')), gone)
        self.assertEqual(self.errors(LOG.replace(passed, '✘ Test "Adds a term" failed after 0.001 seconds with 1 issue.\n')), gone)
        self.assertIn('a test failed', self.errors(lost.replace('2 suites passed', '2 suites failed')))

    def test_another_target_cannot_stand_in_for_one_that_never_ran(self):
        twice = LOG.replace('"Reads a score"', '"Adds a term"')
        self.assertEqual(self.errors(twice), ['declared, but did not pass: Reads a score', 'ran, but is not declared or ran twice: Adds a term'])

    def test_no_tests_at_all_fails(self):
        self.assertTrue(self.errors('✔ Test run with 0 tests in 0 suites passed after 0.1 seconds.\n', Counter()))

    def test_an_unlisted_skip_fails(self):
        for line in ('➜ Test "Adds a term" skipped.', '➜ Test savesOnce() skipped: "Not today"', '➜ Suite "Terms" skipped.',
                     '➜ Test "Keeps "kind of" literal" skipped.'):
            with self.subTest(line=line):
                self.assertTrue(any('not listed as optional' in error for error in self.errors(LOG + line + '\n')))

    def test_a_failed_run_and_an_empty_log_fail(self):
        self.assertIn('a test failed', self.errors(LOG.replace('2 suites passed', '2 suites failed')))
        self.assertIn('no test summary in the output', self.errors(''))

    def test_names_are_read_from_the_sources(self):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / 'A.swift').write_text('''
    @Test("Keeps \\\\"kind of\\\\" literal", .timeLimit(.minutes(1)))
    func keeps() {}
    @Test func savesOnce() {}
    @Test(
        "Every size", arguments: [1, 2])
    func size(_ size: Int) {}
    @Test(arguments: [1, 2]) func `other sizes`(_ size: Int) {}
    // @Test("Not this one")
'''.replace('\\\\', '\\'))
            self.assertEqual(PACKAGE.declared_tests(Path(folder)), Counter(['Keeps "kind of" literal', 'savesOnce()', 'Every size', 'other sizes()']))

    def test_optional_tests_exist(self):
        sources = ''.join(path.read_text() for path in (PACKAGE.PACKAGE / 'Tests').rglob('*.swift'))
        for name in PACKAGE.OPTIONAL:
            self.assertTrue(f'"{name}"' in sources or f'struct {name} ' in sources, name)

    def one_thread(self, *outcomes):
        """The answer for test bundles that end like this, and every command that got the setting."""
        strict = []
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for number in range(len(outcomes)):
                # Some versions of Xcode put the debug information beside the test program.
                (root / f'{number}.xctest/Contents/MacOS/{number}.dSYM/Contents').mkdir(parents=True)
                (root / f'{number}.xctest/Contents/MacOS/{number}').touch()

            def ask(command, **options):
                self.assertNotIn('LIBDISPATCH_COOPERATIVE_POOL_STRICT', options.get('env') or {})
                return subprocess.CompletedProcess(command, 0, stdout='/tools/usr/bin/swift' if '--find' in command else folder)

            def run(command, log, echo, environment):
                status, stuck, text = outcomes[len(strict)]
                self.assertEqual(environment['LIBDISPATCH_COOPERATIVE_POOL_STRICT'], '1')
                strict.append(command)
                log.write_text(text)
                return status, stuck

            with patch.object(PACKAGE.subprocess, 'run', ask), patch.object(PACKAGE.watched_run, 'run', run):
                return PACKAGE.alone_with_one_thread([], root / 'alone.log'), strict

    def test_only_the_test_program_gets_a_single_thread(self):
        def ended(count, how='passed'):
            return f'✔ Test run with {count} test{"" if count == 1 else "s"} in 0 suites {how} after 0.1 seconds.\n'
        passed, other = (0, None, ended(1)), (PACKAGE.NO_MATCH, None, '')
        answer, strict = self.one_thread(other, passed)
        self.assertTrue(answer)
        for command in strict:
            self.assertEqual(command[0], '/tools/usr/libexec/swift/pm/swiftpm-testing-helper')
            self.assertEqual(command[command.index('--filter') + 1], PACKAGE.ONE_THREAD)
        for outcomes in ([], [other], [(1, None, ended(1, 'failed'))], [(1, None, '')], [(0, None, '')], [passed, passed],
                         [passed, (1, None, ended(1, 'failed'))], [(1, None, ended(1, 'failed')), passed], [passed, (0, None, ended(0))],
                         [passed, (PACKAGE.NO_MATCH, None, ended(1, 'failed'))],
                         [(0, 'stopped, because nothing finished', ended(1))], [passed, (-2, 'stopped, because nothing finished', '')]):
            with self.subTest(outcomes=outcomes):
                self.assertFalse(self.one_thread(*outcomes)[0])


if __name__ == '__main__':
    unittest.main()
