"""The two test builds overlap, and neither can fail unnoticed."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]

# Each stand-in waits until the other has started, so running them one after the
# other times out and fails.
STUB = '''#!/bin/bash
echo "$(basename "$0") $*" >> "$STUB_DIR/calls"
touch "$STUB_DIR/$(basename "$0").started"
for _ in {1..1200}; do
  if [[ -e "$STUB_DIR/swift.started" && -e "$STUB_DIR/xcodebuild.started" ]]; then
    echo "output of $(basename "$0")"
    name="STATUS_$(basename "$0")"
    exit "${!name:-0}"
  fi
  sleep 0.05
done
exit 99
'''


class BuildTestsTests(unittest.TestCase):
    def run_builds(self, *arguments, **statuses):
        temporary = tempfile.TemporaryDirectory(prefix='build-tests-test-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        (root / 'repo/scripts/ci').mkdir(parents=True)
        shutil.copyfile(ROOT / 'scripts/ci/build-tests.sh', root / 'repo/scripts/ci/build-tests.sh')
        (root / 'bin').mkdir()
        for name in ('swift', 'xcodebuild'):
            (root / 'bin' / name).write_text(STUB)
            (root / 'bin' / name).chmod(0o755)
        environment = {'PATH': f'{root}/bin:/usr/bin:/bin', 'STUB_DIR': str(root),
                       **{f'STATUS_{name}': str(status) for name, status in statuses.items()}}
        result = subprocess.run(['bash', str(root / 'repo/scripts/ci/build-tests.sh'), *arguments], env=environment,
                                capture_output=True, text=True, timeout=180)
        return result, (root / 'calls').read_text().splitlines()

    def test_both_builds_run_once_at_the_same_time(self):
        result, calls = self.run_builds()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sorted(call.split()[0] for call in calls), ['swift', 'xcodebuild'])
        for name in ('swift', 'xcodebuild'):
            self.assertIn(f'output of {name}', result.stdout)

    def test_output_and_settings_file_reach_both_builds(self):
        output = tempfile.TemporaryDirectory(prefix='build-tests-output-')
        self.addCleanup(output.cleanup)
        result, calls = self.run_builds('--output', output.name, '--xcconfig', '/tmp/identity.xcconfig')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        swift, xcodebuild = sorted(calls)
        self.assertTrue(swift.endswith(f'--scratch-path {output.name}/package'), swift)
        self.assertIn(f'-derivedDataPath {output.name}/DerivedData', xcodebuild)
        self.assertIn('-xcconfig /tmp/identity.xcconfig', xcodebuild)
        self.assertTrue(Path(output.name, 'app-build.log').exists())

    def test_either_failed_build_fails_the_step_and_both_logs_are_shown(self):
        for statuses, message in (({'swift': 1}, 'the package tests did not build'),
                                  ({'xcodebuild': 65}, 'the app and its hosted tests did not build'),
                                  ({'swift': 1, 'xcodebuild': 65}, 'the app and its hosted tests did not build')):
            with self.subTest(statuses=statuses):
                result, _ = self.run_builds(**statuses)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                for name in ('swift', 'xcodebuild'):
                    self.assertIn(f'output of {name}', result.stdout)


if __name__ == '__main__':
    unittest.main()
