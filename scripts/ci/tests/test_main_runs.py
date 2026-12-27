"""What counts as proof that main works, and what stays open until someone explains it."""
import datetime
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('main_runs', ROOT / 'scripts/ci/main_runs.py')
RUNS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNS)

NAME = 'owner/project'
SHA, OTHER = 'a' * 40, 'b' * 40
NOW = datetime.datetime(2027, 1, 10, 12, tzinfo=datetime.timezone.utc)
MAC15, MAC26, RUNTIME = RUNS.MACS['ci.yml']
SWIFT, CPP = RUNS.MACS['security.yml']


class GitHub:
    """Answers the same questions as GitHub, from runs described in a test."""

    def __init__(self):
        self.runs, self.jobs, self.notes, self.main, self.number, self.visibility = [], {}, {}, SHA, 0, 'public'
        self.asked, self.meanwhile = [], {}

    def run(self, workflow, *attempts, sha=SHA, conclusion=None, hour=0, now=False, **changes):
        """Each attempt says how its jobs differ from ones that passed. The times are fixed, unless the caller uses the real clock."""
        start = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=10) if now else NOW.replace(hour=0)
        time = lambda hours: f'{start + datetime.timedelta(hours=hours):%Y-%m-%dT%H:%M:%SZ}'
        self.number += 100
        run = {'id': self.number, 'path': f'.github/workflows/{workflow}', 'event': 'push', 'head_branch': 'main', 'head_sha': sha,
               'status': 'completed', 'run_attempt': len(attempts), 'created_at': time(hour), 'updated_at': time(hour + 8.5),
               'html_url': f'run {self.number}',
               'head_repository': {'full_name': NAME}, **changes}
        for number, changed in enumerate(attempts, 1):
            jobs = []
            for name in (*RUNS.LINUX[workflow], *RUNS.MACS[workflow], RUNS.GATES[workflow]):
                job = {'name': name, 'status': 'completed', 'conclusion': 'success', 'steps': [{}], 'runner_id': 7,
                       'started_at': time(hour + number), 'completed_at': time(hour + number + 0.5)}
                job.update(changed.get(name, {}))
                if job.pop('missing', False):
                    continue
                self.number += 1
                job.update(id=self.number, html_url=f'job {self.number}')
                if job.pop('no_mac', False):
                    job.update(conclusion='cancelled', steps=[], runner_id=0)
                    self.notes[job['id']] = [{'message': RUNS.NO_MAC + ' even after multiple attempts'}]
                if note := job.pop('note', None):
                    self.notes[job['id']] = [{'message': 'The operation was canceled.'}, {'message': note}]
                jobs.append(job)
            self.jobs[run['id'], number] = jobs
        failed = any(job['conclusion'] not in ('success', 'skipped') for job in self.jobs[run['id'], len(attempts)])
        run['conclusion'] = conclusion or ('failure' if failed else 'success')
        self.runs.append(run)
        return run

    def job(self, run, attempt, name):
        return next(job for job in self.jobs[run['id'], attempt] if job['name'] == name)

    def __call__(self, path):
        self.asked.append(path)
        for expected in [expected for expected in self.meanwhile if expected in path]:
            self.meanwhile.pop(expected)()
        if path == f'repos/{NAME}':
            return {'visibility': self.visibility}
        assert path.startswith(f'repos/{NAME}/'), path
        path = path.removeprefix(f'repos/{NAME}/')
        if path == 'git/ref/heads/main':
            return {'object': {'sha': self.main}}
        if path.startswith('check-runs/'):
            return self.notes.get(int(path.split('/')[1]), [])
        if '/attempts/' in path:
            _, _, run, _, number, _ = path.split('?')[0].split('/')
            jobs = self.jobs[int(run), int(number)]
            return {'total_count': len(jobs), 'jobs': [dict(job) for job in jobs]}
        workflow, query = path.removeprefix('actions/workflows/').split('/runs?')
        found = [run for run in self.runs if run['path'].endswith('/' + workflow)
                 and ('head_sha=' not in query or f'head_sha={run["head_sha"]}' in query)]
        return {'total_count': len(found), 'workflow_runs': [dict(run) for run in found]}


FAILED = {'conclusion': 'failure'}
NO_MAC = {'no_mac': True}
GATE = {gate: {'conclusion': 'failure'} for gate in RUNS.GATES.values()}


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.github = GitHub()

    def failures(self, record=()):
        document = {'since': '2027-01-01', 'failures': list(record)}
        return RUNS.open_failures(RUNS.Repository(NAME, self.github), document)

    def problems(self, accepted=(), record=(), now=NOW):
        document = {'since': '2027-01-01', 'failures': list(record)}
        return RUNS.release_problems(RUNS.Repository(NAME, self.github), SHA, document, set(accepted), now)

    def test_two_complete_runs_release_a_commit(self):
        self.github.run('ci.yml', {})
        self.github.run('security.yml', {})
        self.assertEqual(self.problems(), [])

    def test_a_job_that_no_mac_took_is_neither_a_failure_nor_a_pass(self):
        self.github.run('ci.yml', {MAC15: NO_MAC, **GATE})
        self.github.run('security.yml', {})
        self.assertEqual(self.failures(), [])
        self.assertTrue(any('no machine' in problem for problem in self.problems()))

    def test_a_second_attempt_can_fill_the_gap(self):
        self.github.run('ci.yml', {MAC15: NO_MAC, **GATE}, {})
        self.github.run('security.yml', {})
        self.assertEqual(self.problems(), [])

    def test_a_failure_stays_open_after_a_second_attempt_passes(self):
        # What happened on December 26, 2026: one Mac never came, and another job really failed.
        run = self.github.run('ci.yml', {MAC15: NO_MAC, MAC26: FAILED, **GATE}, {})
        self.github.run('security.yml', {}, hour=1)
        job = self.github.job(run, 1, MAC26)['id']
        self.assertEqual([failure['job'] for failure in self.failures()], [job])
        self.assertTrue(self.problems())
        self.assertEqual(self.failures([{'run': run['id'], 'job': job, 'name': MAC26}]), [])
        self.assertEqual(len(self.failures([{'run': run['id'], 'job': job, 'name': MAC15}])), 1, 'explains another job')
        self.assertEqual(self.problems(accepted=[job]), [])

    def test_the_record_cannot_explain_a_failure_of_its_own_commit(self):
        run = self.github.run('ci.yml', {MAC26: FAILED, **GATE}, {})
        self.github.run('security.yml', {})
        entry = {'run': run['id'], 'job': self.github.job(run, 1, MAC26)['id'], 'name': MAC26}
        self.assertTrue(self.problems(record=[entry]))

    def test_an_accepted_failure_still_needs_a_later_pass(self):
        run = self.github.run('ci.yml', {MAC26: FAILED, **GATE})
        self.github.run('security.yml', {})
        job = self.github.job(run, 1, MAC26)['id']
        self.assertTrue(self.problems(accepted=[job]))
        for time in ('00:59:00', '01:30:00'):
            self.github.run('ci.yml', {MAC15: {'completed_at': f'2027-01-10T{time}Z'}}, hour=2)
            self.assertTrue(any('since the last failure' in problem for problem in self.problems(accepted=[job])), time)
        self.github.run('ci.yml', {}, hour=2)
        self.github.run('security.yml', {}, hour=2)
        self.assertEqual(self.problems(accepted=[job]), [])

    def test_only_a_failure_of_the_same_commit_can_be_accepted(self):
        self.github.run('ci.yml', {}, hour=2)
        self.github.run('security.yml', {}, hour=2)
        self.assertTrue(self.problems(accepted=[12345]))
        other = self.github.run('ci.yml', {MAC26: FAILED, **GATE}, sha=OTHER)
        job = self.github.job(other, 1, MAC26)['id']
        self.assertEqual(len(self.problems()), 1)
        self.assertEqual(len(self.problems(accepted=[job])), 2, 'accepting it here explains nothing')
        self.assertEqual(self.problems(record=[{'run': other['id'], 'job': job, 'name': MAC26}]), [])

    def test_an_active_run_stops_a_release_whatever_passed_before(self):
        for first in ('ci.yml', 'security.yml'):
            for order in (1, -1):
                with self.subTest(first=first, order=order):
                    self.github = GitHub()
                    for workflow in RUNS.GATES:
                        self.github.run(workflow, {})
                    self.github.run(first, {}, status='in_progress')
                    self.github.runs = self.github.runs[::order]
                    self.assertTrue(any('still running' in problem for problem in self.problems()))

    def test_a_result_that_arrives_while_reading_stops_a_release(self):
        def second_attempt_failed(run):
            self.github.jobs[run['id'], 2] = [{**job, 'id': job['id'] + 50, 'conclusion': 'failure', 'completed_at': '2027-01-10T09:00:00Z'}
                                              for job in self.github.jobs[run['id'], 1]]
            run.update(run_attempt=2, conclusion='failure')

        def new_run(run):
            self.github.run('ci.yml', {}, status='queued')

        def moved(run):
            self.github.main = OTHER
        for change in (second_attempt_failed, new_run, moved):
            for moment in ('created=', '/attempts/'):
                with self.subTest(change=change.__name__, moment=moment):
                    self.github = GitHub()
                    run = self.github.run('ci.yml', {})
                    self.github.run('security.yml', {})
                    self.github.meanwhile = {moment: lambda: change(run)}
                    self.assertTrue(self.problems())

    def test_a_red_run_without_a_failed_job_is_open(self):
        for attempts in (({name: {'missing': True} for name in (*RUNS.LINUX['ci.yml'], *RUNS.MACS['ci.yml'], RUNS.GATES['ci.yml'])},), ({},)):
            for conclusion in ('failure', 'startup_failure', 'timed_out'):
                with self.subTest(conclusion=conclusion, jobs=not attempts[0]):
                    self.github = GitHub()
                    run = self.github.run('ci.yml', *attempts, conclusion=conclusion)
                    self.github.run('ci.yml', {})
                    self.github.run('security.yml', {})
                    self.assertEqual([failure['job'] for failure in self.failures()], [run['id']])
                    self.assertTrue(self.problems())
                    self.github.runs[0]['conclusion'] = 'cancelled'
                    self.assertEqual(self.failures(), [])

    def test_named_jobs_that_passed_do_not_make_a_red_run_count(self):
        self.github.run('ci.yml', {}, conclusion='cancelled')
        self.github.run('security.yml', {})
        self.assertEqual(self.problems(), ['ci.yml: the run ended with cancelled'])

    def test_a_repository_that_is_no_longer_public_stops_a_release(self):
        self.github.run('ci.yml', {})
        self.github.run('security.yml', {})
        self.github.visibility = 'private'
        self.assertEqual(self.problems(), ['the repository is not public'])

    def test_a_job_that_was_cut_off_is_neither_a_failure_nor_a_pass(self):
        lost = 'The hosted runner lost communication with the server. Anything in your workflow that terminates the runner process'
        cases = {'a lost Mac': {'conclusion': 'failure', 'note': lost},
                 'a Mac that shut down': {'conclusion': 'failure', 'note': 'The runner has received a shutdown signal.'},
                 'stopped by a person': {'conclusion': 'cancelled', 'note': 'The run was canceled by @someone.'},
                 'stopped by a person while waiting': {'conclusion': 'cancelled', 'steps': [], 'runner_id': 0, 'note': 'The run was canceled by @someone.'}}
        for name, change in cases.items():
            with self.subTest(name):
                self.github = GitHub()
                self.github.run('ci.yml', {RUNTIME: change, **GATE})
                self.github.run('security.yml', {})
                self.assertEqual(self.failures(), [])
                self.assertTrue(any('interrupted' in problem for problem in self.problems()))

    def test_a_cut_off_job_that_had_failed_or_ran_too_long_is_a_failure(self):
        lost, person = 'The hosted runner lost communication with the server.', 'The run was canceled by @someone.'
        cases = ({'conclusion': 'failure', 'note': lost, 'steps': [{'conclusion': 'failure'}]},
                 {'conclusion': 'cancelled', 'note': person, 'steps': [{'conclusion': 'failure'}, {'conclusion': 'cancelled'}]},
                 {'conclusion': 'cancelled', 'note': person + ' The job has exceeded the maximum execution time of 45m0s'})
        for change in cases:
            with self.subTest(change=change):
                self.github = GitHub()
                self.github.run('ci.yml', {RUNTIME: change, **GATE})
                self.assertEqual(len(self.failures()), 1)

    def test_other_ways_to_stop_are_failures(self):
        cases = {'timed_out': {'conclusion': 'timed_out'}, 'unfamiliar': {'conclusion': 'neutral'},
                 'stopped, with no word on why': {'conclusion': 'cancelled'},
                 'stopped while waiting, with no word on why': {'conclusion': 'cancelled', 'steps': [], 'runner_id': 0}}
        for name, change in cases.items():
            with self.subTest(name):
                self.github = GitHub()
                self.github.run('ci.yml', {RUNTIME: change, **GATE})
                self.assertEqual(len(self.failures()), 1)

    def test_a_linux_failure_and_an_unexplained_gate_failure_are_open(self):
        policy = RUNS.LINUX['ci.yml'][0]
        self.github.run('ci.yml', {policy: FAILED, **GATE})
        self.assertEqual([failure['name'] for failure in self.failures()], [policy])
        self.github = GitHub()
        self.github.run('ci.yml', GATE)
        self.assertEqual([failure['name'] for failure in self.failures()], [RUNS.GATES['ci.yml']])

    def test_a_copied_job_keeps_its_age_and_is_counted_once(self):
        # GitHub gives a job that a second attempt did not run again a new number.
        old = {'started_at': '2027-01-03T10:00:00Z', 'completed_at': '2027-01-03T11:59:59Z'}
        self.github.run('ci.yml', {})
        self.github.run('security.yml', {SWIFT: old, CPP: NO_MAC, **GATE}, {SWIFT: old})
        self.assertTrue(any('more than 7 days ago' in problem for problem in self.problems()))
        self.assertEqual(self.problems(now=NOW - datetime.timedelta(seconds=2)), [])
        self.github = GitHub()
        self.github.run('security.yml', {SWIFT: {**old, **FAILED}, **GATE}, {SWIFT: {**old, **FAILED}, **GATE})
        self.assertEqual(len(self.failures()), 1)

    def test_an_old_linux_job_is_as_old_as_an_old_mac(self):
        old = {'started_at': '2027-01-01T10:00:00Z', 'completed_at': '2027-01-01T10:10:00Z'}
        self.github.run('security.yml', {})
        for name in RUNS.LINUX['ci.yml']:
            with self.subTest(name):
                self.github.runs = self.github.runs[:1]
                self.github.run('ci.yml', {name: old, MAC26: NO_MAC, **GATE}, {name: old})
                self.assertTrue(any('more than 7 days ago' in problem for problem in self.problems()))

    def test_five_passing_macs_are_not_enough(self):
        for workflow in RUNS.GATES:
            for name in (*RUNS.LINUX[workflow], RUNS.GATES[workflow]):
                for change in (FAILED, {'conclusion': 'skipped', 'steps': []}, {'missing': True}):
                    with self.subTest(name=name, change=change):
                        self.github = GitHub()
                        for each in RUNS.GATES:
                            self.github.run(each, {name: change} if each == workflow else {})
                        self.assertTrue(self.problems())

    def test_passes_from_two_red_runs_are_never_combined(self):
        self.github.run('security.yml', {})
        self.github.run('ci.yml', {MAC15: NO_MAC, **GATE})
        self.github.run('ci.yml', {MAC26: NO_MAC, **GATE})
        self.assertTrue(self.problems())

    def test_a_fresh_pair_beats_an_older_run_without_macs(self):
        self.github.run('ci.yml', {})
        self.github.run('ci.yml', {name: NO_MAC for name in RUNS.MACS['ci.yml']} | GATE)
        self.github.run('security.yml', {})
        self.assertEqual(self.problems(), [])

    def test_runs_from_elsewhere_prove_nothing(self):
        for change in ({'event': 'pull_request'}, {'head_branch': 'topic'}, {'head_repository': {'full_name': 'someone/project'}},
                       {'path': '.github/workflows/other/ci.yml'}, {'sha': OTHER}):
            with self.subTest(change):
                self.github = GitHub()
                self.github.run('security.yml', {})
                self.github.run('ci.yml', {}, **change)
                self.assertIn('ci.yml never ran', self.problems())

    def test_a_newer_main_stops_a_release(self):
        self.github.run('ci.yml', {})
        self.github.run('security.yml', {})
        self.github.main = OTHER
        self.assertEqual(self.problems(), ['main has moved on from this commit'])

    def test_an_incomplete_answer_is_an_error(self):
        with self.assertRaises(RUNS.EvidenceError):
            RUNS.pages(lambda path: {'total_count': 3, 'jobs': []}, 'jobs', 'jobs')


class RecordTests(unittest.TestCase):
    ENTRY = {'run': 1, 'job': 2, 'name': 'Package and hosted tests', 'cause': 'The test read the status too early.', 'fix': 'It now waits for the status.'}

    def read(self, *entries, **changes):
        return RUNS.read_record(json.dumps({'since': '2027-01-01', 'failures': list(entries), **changes}))

    def test_a_full_entry_is_accepted(self):
        self.assertEqual(len(self.read(self.ENTRY)['failures']), 1)

    def test_an_incomplete_or_repeated_entry_is_refused(self):
        for entries in ([{**self.ENTRY, 'cause': 'flaky'}], [{**self.ENTRY, 'job': '2'}], [{**self.ENTRY, 'job': True}],
                        [{key: value for key, value in self.ENTRY.items() if key != 'fix'}], [self.ENTRY, self.ENTRY]):
            with self.subTest(entries), self.assertRaises(RUNS.EvidenceError):
                self.read(*entries)
        with self.assertRaises(RUNS.EvidenceError):
            self.read(since='yesterday')

    def test_the_start_can_move_on_but_hides_nothing(self):
        today = datetime.date(2027, 3, 10)
        old, new = self.read(self.ENTRY), {**self.ENTRY, 'job': 3}
        self.assertEqual(len(RUNS.carried_over(old, self.read(self.ENTRY, new), today)['failures']), 2)
        with self.assertRaises(RUNS.EvidenceError):
            RUNS.carried_over(old, self.read(new), today)
        for since in ('2027-02-10', '2027-03-10', '2027-04-01'):
            with self.subTest(since), self.assertRaises(RUNS.EvidenceError):
                RUNS.carried_over(old, self.read(since=since), today)
        moved = RUNS.carried_over(old, self.read(new, since='2027-02-06'), today)
        self.assertEqual((moved['since'], [entry['job'] for entry in moved['failures']]), ('2027-01-01', [3, 2]))
        self.assertEqual(RUNS.carried_over(old, self.read(self.ENTRY, since='2026-12-01'), today)['since'], '2026-12-01')

    def test_the_tracked_record_is_valid(self):
        RUNS.read_record((ROOT / RUNS.RECORD).read_text())


if __name__ == '__main__':
    unittest.main()
