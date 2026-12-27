"""A merge can't rest on an old, partial or borrowed result."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


LAND = load('land', 'scripts/land.py')
FAKE = load('fake_github', 'scripts/ci/tests/test_main_runs.py')
RUNS = LAND.RUNS
CHECK = '''import json, os, pathlib, subprocess, sys
log = pathlib.Path(os.environ['STUB_LOG'])
arguments = sys.argv[1:]
log.open('a').write(json.dumps(arguments) + '\\n')
scope = arguments[arguments.index('--scope') + 1]
found = [path for path in subprocess.check_output(['git', 'ls-files', '--others'], text=True).split() if path]
assert not found, found
assert not os.path.exists(os.environ['STENO_CHECK_DIRECTORY']), 'an earlier build is still there'
pathlib.Path('build').mkdir()
pathlib.Path('build/tool').write_text('left over')
pathlib.Path(os.environ['STENO_CHECK_DIRECTORY'], 'run.1').mkdir(parents=True)
steps = json.loads(os.environ['STUB_STEPS'])[scope]
result = {'commit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip(), 'clean': True, 'scope': scope,
          'steps': [{'name': name} for name in steps], 'not_run': [], 'settings_changed': False, 'macos': '27.2', 'xcode': 'Xcode 27.2'}
result.update(json.loads(os.environ.get('STUB_RESULT', '{}')))
if os.environ.get('STUB_WRITES', '1') == '1':
    pathlib.Path(arguments[arguments.index('--result') + 1]).write_text(json.dumps(result))
sys.exit(int(os.environ.get('STUB_STATUS', '0')))
'''


class GitHub(FAKE.GitHub):
    """Adds what a pull request needs to the stand-in for GitHub's runs."""

    def __init__(self, main):
        super().__init__()
        self.main, self.statuses, self.pulls, self.checks, self.writes, self.lost, self.refusing = main, {}, {}, {}, [], False, ''

    def __call__(self, path, method='GET', **fields):
        short = path.removeprefix(f'repos/{FAKE.NAME}/')
        if method == 'POST':
            if self.refusing and self.refusing in short:
                raise LAND.Refused('GitHub refused')
            self.writes.append((short, fields))
            if short.startswith('statuses/') and not self.lost:
                self.statuses.setdefault(short.split('/')[1], []).insert(0, fields)
            return {}
        if short.startswith('git/matching-refs/heads/'):
            branch = 'refs/heads/' + short.removeprefix('git/matching-refs/heads/')
            return [{'ref': fields['ref'], 'object': {'sha': fields['sha']}} for written, fields in self.writes
                    if written == 'git/refs' and fields['ref'].startswith(branch)]
        if short.startswith('pulls/'):
            return self.pulls[int(short.split('/')[1])]
        if short.startswith('commits/'):
            commit = short.split('/')[1]
            if '/statuses' in short:
                return self.statuses.get(commit, [])
            name = short.split('check_name=')[1].split('&')[0].replace('%20', ' ')
            conclusion = self.checks.get(name, 'success')
            return {'check_runs': [{'conclusion': conclusion, 'app': {'slug': 'github-actions'}}] if conclusion else []}
        return super().__call__(path)


class LandTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='land-test-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        original = Path.cwd()
        os.chdir(self.repo)
        self.addCleanup(os.chdir, original)
        self.log = self.root / 'checks.log'
        environment = patch.dict(os.environ, {'STUB_LOG': str(self.log), 'STUB_STEPS': json.dumps(LAND.STEPS)})
        environment.start()
        self.addCleanup(environment.stop)
        for name in [name for name in os.environ if name.startswith(('GIT_', 'STENO_'))]:
            del os.environ[name]
        LAND.git('init', '-q', '-b', 'main')
        for key, value in {'user.name': 'Test', 'user.email': 'test@users.noreply.github.com', 'commit.gpgsign': 'false', 'core.hooksPath': '/dev/null'}.items():
            LAND.git('config', key, value)
        self.write('scripts/check.py', CHECK)
        self.write('scripts/check.sh', 'python3 scripts/check.py "$@"\n')
        self.write(RUNS.RECORD, json.dumps({'since': '2027-01-01', 'failures': []}))
        self.write(LAND.FINDINGS, json.dumps({'every_reason_depends_on': ['runtime-helper/'], 'findings': [
            {'id': 'local-path', 'reason': 'Only the app starts the helper.', 'depends_on': ['Steno/Helper.swift']}]}))
        self.write('Steno/Helper.swift', 'one\n')
        self.write('README.md', 'one\n')
        self.write('Steno/View.swift', 'one\n')
        self.base = self.commit()
        LAND.git('checkout', '-q', '-b', 'topic')
        self.write('Steno/View.swift', 'two\n')
        self.head = self.commit()
        self.github = GitHub(self.base)
        self.pull(1)
        self.land = LAND.Land(FAKE.NAME, self.github, temporary=self.root)
        self.land.store.mkdir()

    def write(self, path, text):
        (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / path).write_text(text)

    def commit(self):
        LAND.git('add', '-A')
        LAND.git('commit', '-q', '-m', 'Change')
        return LAND.git('rev-parse', 'HEAD')

    def pull(self, number, login='owner', repository=FAKE.NAME, **changes):
        self.github.pulls[number] = {'state': 'open', 'draft': False, 'base': {'ref': 'main'}, 'user': {'login': login},
                                     'head': {'sha': self.head, 'repo': {'full_name': repository}}, **changes}

    def call(self, command, *arguments, **options):
        # A fresh object each time, as each command line has. It asks GitHub again.
        self.land = LAND.Land(FAKE.NAME, self.github, temporary=self.root)
        with contextlib.redirect_stdout(io.StringIO()) as output:
            getattr(self.land, command)(*arguments, **options)
        return output.getvalue()

    def refuse(self, reason, command, *arguments, **options):
        with self.assertRaises((LAND.Refused, RUNS.EvidenceError)) as caught:
            self.call(command, *arguments, **options)
        self.assertIn(reason, str(caught.exception))

    def state(self):
        status = self.land.latest_status(self.head)
        return status and status['state']

    def scopes(self):
        return [json.loads(line)[1] for line in self.log.read_text().splitlines()]

    def merge(self):
        real = subprocess.run
        commands = []

        def run(command, **options):
            if command[:3] == ['gh', 'pr', 'merge']:
                commands.append(command)
                return subprocess.CompletedProcess(command, 0)
            return real(command, **options)
        with patch.object(LAND.subprocess, 'run', run):
            self.call('merge', 1)
        return commands

    def test_a_tested_commit_can_be_posted_and_merged(self):
        self.call('test')
        self.assertIsNone(self.state(), 'testing alone tells GitHub nothing')
        self.call('post', 1)
        self.assertEqual(self.state(), 'success')
        [command] = self.merge()
        self.assertEqual(command[-2:], ['--match-head-commit', self.head])
        self.assertIn('--admin', command, 'nobody can approve their own pull request')

    def test_only_a_clean_commit_ahead_of_main_is_tested(self):
        self.write('new.swift', '')
        self.refuse('commit everything first', 'test')
        (self.repo / 'new.swift').unlink()
        LAND.git('checkout', '-q', 'main')
        self.refuse('already on main', 'test')
        self.write('README.md', 'newer main\n')
        self.github.main = self.commit()
        LAND.git('checkout', '-q', 'topic')
        self.refuse('main has moved', 'test')

    def test_a_commit_that_would_publish_an_address_is_not_tested(self):
        LAND.git('-c', 'user.email=person@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'With another address')
        self.refuse('would publish an email address', 'test')
        for address in ('person@example.invalid', 'person@example-noreply.github.com', 'person@noreply.github.com', 'users.noreply.github.com',
                        'a@b@users.noreply.github.com', '@users.noreply.github.com', ''):
            self.assertTrue(LAND.private_address(address), address)
        for address in ('1+person@users.noreply.github.com', 'person@users.NoReply.github.com', 'noreply@github.com'):
            self.assertFalse(LAND.private_address(address), address)

    def test_an_untested_commit_cannot_be_posted(self):
        self.refuse('has not passed on this Mac', 'post', 1)
        self.call('test')
        self.write('Steno/View.swift', 'three\n')
        self.head = self.commit()
        self.pull(1)
        self.refuse('has not passed on this Mac', 'post', 1)

    def test_a_retest_that_fails_or_stops_leaves_no_green(self):
        for environment in ({'STUB_STATUS': '1'}, {'STUB_WRITES': '0'}):
            with self.subTest(environment):
                self.call('test')
                self.call('post', 1)
                with patch.dict(os.environ, environment):
                    self.refuse('did not pass', 'test')
                self.assertEqual(self.state(), 'pending')
                self.refuse('has not passed on this Mac', 'post', 1)
                self.refuse('no passing', 'merge', 1)

    def test_a_green_that_cannot_be_withdrawn_stops_the_retest(self):
        self.call('test')
        self.call('post', 1)
        self.github.lost = True
        self.refuse('does not show the pending result', 'test')
        self.assertEqual(len(self.scopes()), 1)
        self.refuse('has not passed on this Mac', 'merge', 1)

    def test_a_partial_or_foreign_result_does_not_count(self):
        for change, reason in (({'not_run': ['recorded speech check: no recordings']}, 'not everything ran'),
                               ({'commit': '0' * 40}, 'something else'), ({'clean': False}, 'something else'), ({'scope': 'documents'}, 'needs the app checks'),
                               ({'steps': [{'name': 'quick checks'}]}, 'does not list every step'), ({'steps': []}, 'does not list every step'),
                               ({'settings_changed': True}, 'settings changed')):
            with self.subTest(change):
                with patch.dict(os.environ, {'STUB_RESULT': json.dumps(change)}):
                    self.refuse(reason, 'test')
                self.refuse('has not passed on this Mac', 'post', 1)
                # The saved result is held to the same rules as a new one.
                self.call('test')
                self.call('post', 1)
                saved = self.land.receipt_path(self.head)
                saved.write_text(json.dumps({**json.loads(saved.read_text()), **change}))
                self.refuse(reason, 'post', 1)
                self.refuse(reason, 'merge', 1)

    def test_the_whole_branch_decides_the_scope(self):
        self.write('README.md', 'two\n')
        self.head = self.commit()
        self.call('test')
        self.write('runtime-helper/helper.cpp', '')
        self.commit()
        self.write('README.md', 'three\n')
        self.head = self.commit()
        self.call('test')
        self.assertEqual(self.scopes(), ['app', 'engine'])

    def test_a_smaller_scope_can_be_raised_but_not_lowered(self):
        self.call('test', 'documents')
        self.call('test', 'engine')
        self.assertEqual(self.scopes(), ['app', 'engine'])

    def test_every_test_builds_from_nothing_in_a_new_folder(self):
        # The stand-in for check.sh leaves an ignored file and a build, and fails if it finds one.
        self.write('.gitignore', 'build/\n')
        self.head = self.commit()
        self.call('test')
        self.call('test')
        self.assertEqual(list(self.land.work.iterdir()), [])
        with patch.dict(os.environ, {'STUB_STATUS': '1'}):
            self.refuse('Logs: ', 'test')
        [logs] = self.land.work.iterdir()
        self.assertEqual([path.name for path in logs.iterdir()], ['run.1'])

    def test_a_newer_main_makes_a_result_useless(self):
        self.call('test')
        self.call('post', 1)
        LAND.git('checkout', '-q', 'main')
        self.write('README.md', 'newer\n')
        self.github.main = self.commit()
        self.refuse('main has moved', 'post', 1)
        self.refuse('main has moved', 'merge', 1)

    def test_an_open_failure_on_main_stops_everything_until_it_is_explained(self):
        self.call('test')
        self.call('post', 1)
        run = self.github.run('ci.yml', {FAKE.MAC26: FAKE.FAILED, **FAKE.GATE}, {}, sha=self.base)
        self.refuse('nobody has said why', 'merge', 1)
        self.assertEqual(self.state(), 'pending', "GitHub's own button must not offer the merge")
        for command, arguments in (('test', ()), ('post', (1,)), ('merge', (1,))):
            self.refuse('nobody has said why', command, *arguments)
        entry = {'run': run['id'], 'job': self.github.job(run, 1, FAKE.MAC26)['id'], 'name': FAKE.MAC26,
                 'cause': 'It read the status too early.', 'fix': 'It waits for the status.'}
        # Moving the start past it hides nothing.
        self.write(RUNS.RECORD, json.dumps({'since': '2027-01-11', 'failures': []}))
        self.head = self.commit()
        self.pull(1)
        self.refuse('may only move', 'test')
        self.write(RUNS.RECORD, json.dumps({'since': '2027-01-01', 'failures': [entry]}))
        self.head = self.commit()
        self.pull(1)
        self.call('test')
        self.call('post', 1)
        self.assertEqual(self.state(), 'success')

    def test_a_missing_mac_on_main_stops_nothing(self):
        self.github.run('ci.yml', {FAKE.MAC26: FAKE.NO_MAC, **FAKE.GATE}, sha=self.base)
        self.call('test')
        self.call('post', 1)
        self.assertEqual(len(self.merge()), 1)

    def test_a_merge_needs_both_of_githubs_gates(self):
        self.call('test')
        self.call('post', 1)
        for gate in RUNS.GATES.values():
            for conclusion in ('failure', 'skipped', None):
                with self.subTest(gate=gate, conclusion=conclusion):
                    self.github.checks = {gate: conclusion}
                    self.refuse(f'{gate} has not passed', 'merge', 1)

    def test_a_file_that_an_accepted_finding_depends_on_needs_an_answer_before_the_result_is_posted(self):
        self.assertEqual(LAND.Land.findings_to_reconsider(self.head, self.base), {})
        self.write('Steno/Helper.swift', 'two\n')
        self.head = self.commit()
        self.pull(1)
        self.call('test')
        for answer in ('', 'yes', ' ' * 30):
            with self.assertRaises(LAND.Refused) as caught:
                self.call('post', 1, still_true=answer)
            self.assertIn('Only the app starts the helper.', str(caught.exception))
            self.assertIn('Steno/Helper.swift', str(caught.exception))
            self.assertIsNone(self.state())
        answer = 'The helper is still started only by the app.'
        self.call('post', 1, still_true=answer)
        [command] = self.merge()
        self.assertIn(answer, command[command.index('--body') + 1])
        saved = self.land.answer_path(self.head)
        saved.write_text(json.dumps({**json.loads(saved.read_text()), 'answer': ''}))
        self.refuse('Only the app starts the helper.', 'merge', 1)

    def test_a_dropped_or_new_finding_needs_an_answer_too(self):
        for findings in ([], [{'id': 'local-path', 'reason': 'New reason.', 'depends_on': ['Steno/Other.swift']}]):
            with self.subTest(findings=findings):
                self.write(LAND.FINDINGS, json.dumps({'findings': findings}))
                self.assertEqual(set(LAND.Land.findings_to_reconsider(self.commit(), self.base)), {'local-path'})

    def test_any_file_of_the_helper_reopens_every_finding(self):
        # One header on its own can make a function reachable that no reason expected.
        for path, reopened in (('runtime-helper/new.h', True), ('runtime-helper/deep/new.inl', True), ('runtime-helper/résumé.h', True),
                               ('runtime-helper/a\tb.h', True), ('runtime-helper.md', False), ('Steno/runtime-helper/x.h', False)):
            with self.subTest(path=path):
                LAND.git('checkout', '-q', self.head)
                self.write(path, 'x\n')
                self.assertEqual(set(LAND.Land.findings_to_reconsider(self.commit(), self.base)), {'local-path'} if reopened else set())

    def test_only_the_owners_own_branch_is_posted_from_here(self):
        self.call('test')
        for change in ({'login': 'someone'}, {'login': 'dependabot[bot]'}, {'repository': 'someone/project'}):
            with self.subTest(change):
                self.pull(1, **change)
                self.refuse("someone else's change", 'post', 1)
        self.pull(1, state='closed')
        self.refuse('not open', 'post', 1)
        self.pull(1, base={'ref': 'other'})
        self.refuse('does not go into main', 'post', 1)

    def test_someone_elses_change_needs_both_reviewed_runs(self):
        self.pull(1, login='someone', repository='someone/project')
        self.refuse('nothing was started', 'hosted', 1, ask=lambda _: 'yes')
        self.assertEqual(self.github.writes, [])
        self.call('hosted', 1, ask=lambda _: self.head[:7])
        self.assertEqual([path for path, _ in self.github.writes],
                         ['git/refs', 'actions/workflows/ci.yml/dispatches', 'actions/workflows/security.yml/dispatches'])
        reviewed = {'sha': self.head, 'head_branch': LAND.Land.hosted_branch(self.head), 'event': 'workflow_dispatch', 'now': True}
        self.github.run('ci.yml', {}, **reviewed)
        self.refuse('security.yml never ran', 'post', 1, from_github=True)
        self.github.run('security.yml', {FAKE.CPP: FAKE.NO_MAC, **FAKE.GATE}, **reviewed)
        self.refuse('no machine', 'post', 1, from_github=True)
        running = self.github.run('security.yml', {}, status='in_progress', **reviewed)
        self.refuse('still running', 'post', 1, from_github=True)
        running['status'] = 'completed'
        self.call('post', 1, from_github=True)
        [command] = self.merge()
        self.assertNotIn('--admin', command, "someone else's change still needs a review")

    def test_a_green_retry_does_not_excuse_someone_elses_failed_run(self):
        self.pull(1, login='someone', repository='someone/project')
        reviewed = {'sha': self.head, 'head_branch': LAND.Land.hosted_branch(self.head), 'event': 'workflow_dispatch', 'now': True}
        self.github.run('ci.yml', {FAKE.MAC26: FAKE.FAILED, **FAKE.GATE}, {}, **reviewed)
        self.github.run('security.yml', {}, **reviewed)
        self.refuse('failed', 'post', 1, from_github=True)

    def test_a_start_that_only_half_worked_can_be_repeated(self):
        self.pull(1, login='someone', repository='someone/project')
        self.github.refusing = 'security.yml'
        self.refuse('GitHub refused', 'hosted', 1, ask=lambda _: self.head[:7])
        self.github.run('ci.yml', {}, sha=self.head, head_branch=LAND.Land.hosted_branch(self.head), event='workflow_dispatch', status='queued')
        self.github.refusing, self.github.writes = '', self.github.writes[:1]
        self.call('hosted', 1, ask=lambda _: self.head[:7])
        self.assertEqual([path for path, _ in self.github.writes], ['git/refs', 'actions/workflows/security.yml/dispatches'])

    def test_a_change_cannot_bring_its_own_checks_or_use_macs_that_cost_money(self):
        self.github.visibility = 'private'
        self.pull(1, login='someone', repository='someone/project')
        self.refuse('not public', 'hosted', 1, ask=lambda _: self.head[:7])
        self.github.visibility = 'public'
        original = self.head
        for path in ('runtime-helper/helper.cpp', '.github/workflows/ci.yml', '.github/actions/run/action.yml', 'scripts/land.py', 'scripts/ci/check-policy.py',
                     'scripts/ci/tests/test_land.py', 'scripts/new.sh'):
            with self.subTest(path):
                LAND.git('checkout', '-q', '--detach', original)
                self.write(path, 'changed\n')
                self.head = self.commit()
                self.pull(1, login='someone')
                self.refuse("can't check all of this", 'hosted', 1, ask=lambda _: self.head[:7])
                self.refuse("can't check all of this", 'post', 1, from_github=True, still_true='The helper is still started only by the app.')
        self.assertEqual(self.github.writes, [])

    def test_the_owners_change_is_only_tested_here(self):
        self.refuse('your own change', 'hosted', 1, ask=lambda _: self.head[:7])
        self.refuse('your own change', 'post', 1, from_github=True)

    def test_restart_asks_only_for_macs_that_never_came(self):
        missing = self.github.run('ci.yml', {FAKE.MAC15: FAKE.NO_MAC, **FAKE.GATE}, sha=self.base, now=True)
        self.github.run('security.yml', {FAKE.SWIFT: FAKE.NO_MAC, FAKE.CPP: FAKE.FAILED, **FAKE.GATE}, sha=self.base, now=True)
        self.assertIn('really failed', self.call('restart'))
        self.assertEqual([path for path, _ in self.github.writes], [f'actions/runs/{missing["id"]}/rerun-failed-jobs'])

    def test_restart_asks_for_at_most_one_run_of_each_workflow(self):
        dispatch = 'actions/workflows/ci.yml/dispatches'
        gap, old = {FAKE.MAC15: FAKE.NO_MAC, **FAKE.GATE}, {'now': True, 'hour': -240}
        for case, runs, asked in (('one passed', [({}, {'now': True}), (gap, {'now': True})], []),
                                  ('one is running', [(gap, {'now': True}), ({}, {'now': True, 'status': 'queued'})], []),
                                  ('two gaps', [(gap, {'now': True}), (gap, {'now': True})], ['actions/runs/200/rerun-failed-jobs']),
                                  ('an old gap', [(gap, old)], [dispatch]), ('an old pass', [({}, old)], [dispatch]), ('no run', [], [dispatch])):
            with self.subTest(case):
                self.github.runs, self.github.writes, self.github.number = [], [], 0
                self.github.jobs = {}
                numbers = [self.github.run('ci.yml', attempt, sha=self.base, **options)['id'] for attempt, options in runs]
                self.github.run('security.yml', {}, sha=self.base, now=True)
                self.call('restart')
                self.assertEqual([path for path, _ in self.github.writes],
                                 [path.replace('200', str(numbers[-1])) if numbers else path for path in asked])
        self.github.visibility = 'private'
        self.refuse('not public', 'restart')

    def test_one_command_at_a_time(self):
        with self.land.only_one(), self.assertRaises(LAND.Refused), LAND.Land(FAKE.NAME, self.github, temporary=self.root).only_one():
            self.fail('the second command started')

    def test_the_expected_steps_are_the_ones_the_check_runs(self):
        source = (ROOT / 'scripts/check.sh').read_text()
        for name in LAND.STEPS['engine']:
            self.assertIn(f"step '{name}'", source)
        cleaning = source.count("step 'clean the ")
        self.assertEqual(source.count("  step '") + source.count("\nstep '"), len(LAND.STEPS['engine']) + cleaning)


if __name__ == '__main__':
    unittest.main()
