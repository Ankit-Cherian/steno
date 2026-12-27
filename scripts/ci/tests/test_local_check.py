"""The local check runs what a change needs, says what it did not run, and reports stranded helpers."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


def executable(path, source):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(source)
    path.chmod(0o755)


QUICK = ['policy-checks.sh']
APP = ['xcodegen', 'older-xcode.py', 'build-tests.sh', 'package-tests.py', 'test-whisper-prompt-verification.sh',
       'test-whisper-window-recovery.sh', 'hosted-tests.py']
ENGINE = ['runtime-checks.sh metal', 'runtime-checks.sh cpu', 'benchmark.sh', 'recorded-speech.sh']


class LocalCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='local-check-test-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / 'repo'
        for name in ('scripts/check.sh', 'scripts/ci/tools.sh', 'scripts/ci/change-scope.py'):
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, self.repo / name)
        executable(self.repo / 'Steno/Example.swift', '')
        executable(self.repo / 'StenoTests/ExampleTests.swift', '')
        (self.repo / '.gitignore').write_text('/build/\n/vendor/\n/recordings/\n*.xcodeproj/\n')
        self.log = self.root / 'commands.log'

        # Every step is a stand-in that records its call.
        shell = f'#!/bin/bash\nname="$(basename "$0")"\n[[ "$name" != runtime-checks.sh ]] || name="$name $2"\necho "$name" >> "{self.log}"\n'
        shell += '[[ "$name" != "$STUB_CHANGES_SETTINGS" ]] || echo changed > "$HOME/Library/Application Support/Steno/preferences.json"\n'
        shell += 'if [[ "$name" == "$STUB_FAILS" ]]; then echo "broken: $name"; exit 65; fi\necho "$name passed"\n'
        for name in ('ci/policy-checks.sh', 'ci/runtime-checks.sh', 'ci/benchmark.sh', 'ci/recorded-speech.sh', 'ci/build-tests.sh',
                     'test-whisper-prompt-verification.sh', 'test-whisper-window-recovery.sh'):
            executable(self.repo / 'scripts' / name, shell)
        python = f'''import os, pathlib, subprocess, sys
name = pathlib.Path(sys.argv[0]).name
if '--available' in sys.argv:
    sys.exit(os.environ.get('STUB_NO_TOOLS'))
with open({str(self.log)!r}, 'a') as log:
    log.write(name + '\\n')
if name == 'package-tests.py' and os.environ.get('STUB_LEFTOVER'):
    helper = os.environ['STUB_LEFTOVER']
    process = subprocess.Popen([helper, '60'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    pathlib.Path(helper + '.pid').write_text(str(process.pid))
if name == os.environ.get('STUB_CHANGES_SETTINGS'):
    pathlib.Path(os.environ['HOME'], 'Library/Application Support/Steno/preferences.json').write_text('changed')
sys.exit(65 if name == os.environ.get('STUB_FAILS') else 0)
'''
        for name in ('older-xcode.py', 'package-tests.py', 'hosted-tests.py'):
            executable(self.repo / 'scripts/ci' / name, python)

        version = next(line for line in (ROOT / 'scripts/ci/tools.sh').read_text().splitlines()
                       if 'XcodeGen/releases/download/' in line).split('/download/')[1].split('/')[0]
        executable(self.repo / 'build/ci-tools/xcodegen/xcodegen/bin/xcodegen', f'''#!/bin/sh
if [ "$1" = --version ]; then echo "Version: {version}"; exit 0; fi
echo xcodegen >> "{self.log}"
mkdir -p Steno.xcodeproj
printf '%s\\n' "${{STUB_PROJECT_CONTENT-/* Example.swift in Sources */ /* ExampleTests.swift in Sources */}}" > Steno.xcodeproj/project.pbxproj
''')
        commands = self.root / 'commands'
        for name, source in {
            'uname': 'echo Darwin', 'caffeinate': 'exit 0', 'xcodebuild': f'echo "xcodebuild $1" >> "{self.log}"',
            'swift': f'echo "swift $1 ${{@: -1}}" >> "{self.log}"',
            'defaults': 'echo "${STUB_IDENTIFIER:-io.stenoapp.steno.localcheck.Steno}"',
        }.items():
            executable(commands / name, f'#!/bin/bash\n{source}\n')
        home = self.root / 'home'
        self.settings = home / 'Library/Application Support/Steno/preferences.json'
        self.settings.parent.mkdir(parents=True)
        self.settings.write_text('original')
        self.environment = {**{name: value for name, value in os.environ.items() if not name.startswith(('STENO_', 'STUB_', 'GIT_'))},
                            'PATH': f'{commands}{os.pathsep}{os.environ["PATH"]}', 'HOME': str(home), 'STENO_LEFTOVER_SECONDS': '1',
                            'STENO_CHECK_DIRECTORY': str(self.root / 'work')}
        self.git('init', '-q', '-b', 'main')
        self.commit()
        self.git('update-ref', 'refs/remotes/origin/main', 'HEAD')

    def git(self, *arguments):
        subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false',
                        '-c', 'core.hooksPath=/dev/null', *arguments], cwd=self.repo, env=self.environment, check=True, capture_output=True)

    def commit(self):
        self.git('add', '-A')
        self.git('commit', '-q', '-m', 'Change')

    def add_engine(self, recordings=True):
        (self.repo / 'vendor/whisper.cpp').mkdir(parents=True)
        if recordings:
            (self.repo / 'recordings').mkdir()
            self.environment['STENO_RECORDINGS'] = str(self.repo / 'recordings')

    def fake_helper(self):
        # A sleeper inside a temporary steno-* directory, like a test's fake helper.
        directory = Path(tempfile.mkdtemp(prefix='steno-leftover-'))
        self.addCleanup(shutil.rmtree, directory, True)
        helper = directory / 'fake-runtime'
        # Started without env, so that its name is there from the first moment.
        executable(helper, f'#!{sys.executable}\nimport sys, time\ntime.sleep(float(sys.argv[1]))\n')
        def stop():
            pid_file = Path(str(helper) + '.pid')
            if pid_file.exists():
                try:
                    os.kill(int(pid_file.read_text()), signal.SIGKILL)
                except ProcessLookupError:
                    pass
        self.addCleanup(stop)
        return helper

    def run_check(self, *arguments, **environment):
        return subprocess.run(['bash', str(self.repo / 'scripts/check.sh'), *arguments], cwd=self.root,
                              env={**self.environment, **environment}, capture_output=True, text=True)

    def calls(self):
        return self.log.read_text().splitlines()

    def assert_passed(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_without_the_older_compiler_the_check_says_so(self):
        result = self.run_check('--scope', 'app', STUB_NO_TOOLS='Install the older tools')
        self.assert_passed(result)
        self.assertNotIn('older-xcode.py', self.calls())
        self.assertIn('build-tests.sh', self.calls())
        self.assertIn('NOT RUN: older Xcode: Install the older tools', result.stdout)
        self.assertNotIn('All local checks passed', result.stdout)

    def test_each_scope_runs_its_steps_in_order(self):
        self.add_engine()
        for scope, expected in (('documents', QUICK), ('app', QUICK + APP), ('engine', QUICK + APP + ENGINE)):
            with self.subTest(scope=scope):
                self.log.unlink(missing_ok=True)
                result = self.run_check('--scope', scope)
                self.assert_passed(result)
                self.assertEqual(self.calls(), expected)
                self.assertIn('All local checks passed.', result.stdout)

    def test_the_change_since_main_decides_the_scope(self):
        self.add_engine()
        for path, scope in (('docs/page.md', 'documents'), ('Steno/Example.swift', 'app'), ('runtime-helper/helper.cpp', 'engine')):
            with self.subTest(path=path):
                (self.repo / path).parent.mkdir(exist_ok=True)
                (self.repo / path).write_text('changed')
                self.assertIn(f'Scope: {scope}\n', self.run_check().stdout)

    def test_without_main_every_check_is_needed(self):
        self.git('update-ref', '-d', 'refs/remotes/origin/main')
        self.assertIn('Scope: engine\n', self.run_check().stdout)

    def test_every_failed_step_fails_the_check_and_stops_it(self):
        self.add_engine()
        everything = [name for name in QUICK + APP + ENGINE if name != 'xcodegen']
        for name in everything:
            with self.subTest(step=name):
                self.log.unlink(missing_ok=True)
                result = self.run_check('--scope', 'engine', '--result', str(self.root / 'result.json'), STUB_FAILS=name)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.calls()[-1], name)
                self.assertNotIn('passed.', result.stdout)
                self.assertFalse((self.root / 'result.json').exists())

    def test_a_missing_engine_or_recording_is_reported_as_not_run(self):
        output = self.root / 'result.json'
        result = self.run_check('--scope', 'engine', '--result', str(output))
        self.assert_passed(result)
        self.assertIn('NOT RUN: speech engine tests', result.stdout)
        self.assertNotIn('All local checks passed.', result.stdout)
        self.assertEqual(len(json.loads(output.read_text())['not_run']), 2)
        self.add_engine(recordings=False)
        result = self.run_check('--scope', 'engine', '--result', str(output))
        self.assert_passed(result)
        self.assertNotIn('All local checks passed.', result.stdout)
        self.assertEqual(json.loads(output.read_text())['not_run'], ['recorded speech check: the recordings are not on this Mac'])

    def test_the_result_names_the_commit_and_whether_the_checkout_was_clean(self):
        output = self.root / 'result.json'
        self.assert_passed(self.run_check('--scope', 'app', '--result', str(output)))
        document = json.loads(output.read_text())
        head = subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=self.repo, env=self.environment, capture_output=True, text=True).stdout.strip()
        self.assertEqual((document['commit'], document['clean'], document['scope'], document['not_run']), (head, True, 'app', []))
        self.assertEqual(len(document['steps']), 7)
        (self.repo / 'Steno/Example.swift').write_text('changed')
        self.assert_passed(self.run_check('--scope', 'app', '--result', str(output)))
        self.assertFalse(json.loads(output.read_text())['clean'])

    def test_a_build_with_the_real_bundle_id_is_never_tested(self):
        result = self.run_check('--scope', 'app', STUB_IDENTIFIER='io.stenoapp.steno')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls()[-1], 'build-tests.sh')

    def test_changed_settings_are_reported(self):
        self.add_engine()
        output = self.root / 'result.json'
        self.assertNotIn('settings changed', self.run_check('--scope', 'engine', '--result', str(output)).stderr)
        self.assertFalse(json.loads(output.read_text())['settings_changed'])
        # During any step, the last one included, and also when a step fails.
        for name in ('policy-checks.sh', 'hosted-tests.py', 'recorded-speech.sh'):
            with self.subTest(name):
                self.settings.write_text('original')
                self.assertIn('settings changed', self.run_check('--scope', 'engine', '--result', str(output), STUB_CHANGES_SETTINGS=name).stderr)
                self.assertTrue(json.loads(output.read_text())['settings_changed'])
        self.settings.write_text('original')
        self.assertIn('settings changed', self.run_check('--scope', 'app', STUB_CHANGES_SETTINGS='hosted-tests.py', STUB_FAILS='hosted-tests.py').stderr)

    def test_clean_option_cleans_both_builds_first(self):
        self.assert_passed(self.run_check('--scope', 'app', '--clean'))
        self.assertEqual(self.calls()[2:5], ['swift package clean', 'xcodebuild clean', 'older-xcode.py'])

    def test_helper_left_running_fails_the_check(self):
        helper = self.fake_helper()
        result = self.run_check('--scope', 'app', STUB_LEFTOVER=str(helper))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('test helper processes were left running', result.stderr)
        self.assertIn(str(helper), result.stderr)
        self.assertNotIn('All local checks passed.', result.stdout)

    def test_a_helper_that_stops_by_itself_is_not_a_fault(self):
        helper = self.fake_helper()
        executable(helper, f'#!{sys.executable}\nimport time\ntime.sleep(4)\n')
        self.assert_passed(self.run_check('--scope', 'app', STUB_LEFTOVER=str(helper), STENO_LEFTOVER_SECONDS='120'))

    def test_failed_step_still_reports_leftovers_and_keeps_failing(self):
        helper = self.fake_helper()
        result = self.run_check('--scope', 'app', STUB_LEFTOVER=str(helper), STUB_FAILS='hosted-tests.py')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(helper), result.stderr)

    def test_helper_running_before_the_check_is_not_blamed_on_it(self):
        helper = self.fake_helper()
        process = subprocess.Popen([str(helper), '60'])
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        self.assert_passed(self.run_check('--scope', 'app'))

    def test_a_source_missing_from_the_project_fails(self):
        for listed, missing in (('OtherTests', 'StenoTests/ExampleTests.swift'), ('ExampleTests', 'Steno/Example.swift')):
            with self.subTest(missing=missing):
                result = self.run_check('--scope', 'app', STUB_PROJECT_CONTENT=f'/* {listed}.swift in Sources */')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(missing, result.stderr)
                self.assertEqual(self.calls()[-1], 'xcodegen')

    def test_reports_the_helper_only_and_never_its_input(self):
        executable(self.root / 'commands/ps', f'''#!/bin/sh
if grep -q hosted-tests.py "{self.log}"; then
  echo '301 1 /usr/bin/swiftc -o /private/tmp/steno-check-abc/DerivedData/test'
  echo '302 1 /Applications/Example.app/Contents/MacOS/steno-whisper-runtime --model /tmp/steno-run/model'
  echo '303 1 /usr/bin/python3 -B /tmp/steno-test/fake-runtime private-argument'
  echo '304 1 /bin/sh -c echo /tmp/steno-run/fake-runtime'
  echo '305 1 /bin/sh /tmp/fake-whisper-check.sh private-argument'
  echo '306 1 /usr/bin/python3 /tmp/vad-integrity-1234/runtime private-argument'
  echo '307 299 /tmp/steno-another-checkout/steno-whisper-runtime'
fi
''')
        result = self.run_check('--scope', 'app')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('303 /tmp/steno-test/fake-runtime', result.stderr)
        self.assertIn('305 /tmp/fake-whisper-check.sh', result.stderr)
        self.assertIn('306 /tmp/vad-integrity-1234/runtime', result.stderr)
        for unrelated in ('301 ', '302 ', '304 ', '307 ', 'private-argument'):
            self.assertNotIn(unrelated, result.stderr)


if __name__ == '__main__':
    unittest.main()
