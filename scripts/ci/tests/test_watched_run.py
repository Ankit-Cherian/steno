"""A test that never ends is stopped and named."""
from pathlib import Path
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/ci'))
import watched_run  # noqa: E402

LOG = '''◇ Test run started.
◇ Test "Adds a term" started.
◇ Test savesOnce() started.
◇ Test "Keeps "kind of" literal" started.
◇ Test case passing 1 argument size → 2 to "Adds a term" started.
\u200b✔ Test "Adds a term" with 3 test cases passed after 0.001 seconds.
✘ Test savesOnce() failed after 2.1 seconds with 1 issue.
'''


class WatchedRunTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.log = Path(folder.name) / 'logs' / 'run.log'

    def run_python(self, program, **options):
        started = time.monotonic()
        result = watched_run.run([sys.executable, '-u', '-c', program], self.log, stop_after=0.5, **options)
        self.assertLess(time.monotonic() - started, 20)
        return result

    def test_a_started_test_without_an_end_is_named(self):
        self.assertEqual(watched_run.unfinished(LOG), ['"Keeps "kind of" literal"'])
        self.assertEqual(watched_run.unfinished(LOG + '➜ Test "Keeps "kind of" literal" skipped.\n'), [])

    def test_the_status_and_the_output_are_kept(self):
        self.assertEqual(self.run_python('import sys; print("done"); sys.exit(3)'), (3, None))
        self.assertEqual(self.log.read_text(), 'done\n')

    def test_a_silent_run_is_stopped_with_the_name_of_its_test(self):
        status, error = self.run_python('import time; print("◇ Test waits() started."); time.sleep(60)', quiet=1)
        self.assertNotEqual(status, 0)
        self.assertIn('Still running: waits()', error)

    def test_a_run_that_ignores_the_request_is_killed_with_its_children(self):
        status, error = self.run_python(
            'import signal, subprocess, sys, time\n'
            'signal.signal(signal.SIGINT, signal.SIG_IGN)\n'
            'subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])\n'
            'time.sleep(60)', quiet=1)
        self.assertEqual(status, -9)
        self.assertIn('No test was running', error)

    def test_a_slow_run_that_keeps_finishing_tests_is_left_alone(self):
        for line in ('\u200b✔ Test case passing 1 argument size → 2 to "Adds" (1) passed after 0.1 seconds.', '✘ Test saves() failed after 2 seconds.',
                     '◇ Suite "Saving" started.'):
            program = f'import time\nfor _ in range(6): print({line!r}); time.sleep(0.4)'
            self.assertEqual(self.run_python(program, quiet=1.5), (0, None), line)

    def test_a_test_that_never_ends_cannot_print_its_way_past_the_limit(self):
        status, error = self.run_python('import time\nprint("◇ Test waits() started.")\nwhile True: print("still here, Test passed"); time.sleep(0.1)', quiet=1)
        self.assertNotEqual(status, 0)
        self.assertIn('Still running: waits()', error)


if __name__ == '__main__':
    unittest.main()
