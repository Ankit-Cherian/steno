"""The two required checks must not pass by accident.

GitHub counts a skipped job as passed, so how a gate is wired matters as much as
what its script does.
"""
import importlib.util
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts/ci' / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


POLICY = load('gate_policy', 'check-policy.py')
RUNS = load('gate_main_runs', 'main_runs.py')

NOT_ON_PULL_REQUESTS = "github.event_name != 'pull_request'"
MACS = {'validate.yml': {'macos-15', 'macos-26', 'runtime'}, 'security.yml': {'native-swift', 'native-cpp'}}
# 'abandoned' is what GitHub reports for a job that no machine picked up, or whose machine was lost.
RESULTS = ('success', 'failure', 'skipped', 'cancelled', 'abandoned')
EVENTS = ('pull_request', 'push', 'workflow_dispatch', 'schedule')
# The conditions that a step may have. All but the source scan's still run, or fail the job.
AFTER_BUILD = "${{ !cancelled() && steps.build.outcome == 'success' }}"
SCAN = "steps.scope.outputs.needed != 'false'"


def workflow(path, replacements=()):
    source = (ROOT / '.github/workflows' / path).read_text()
    for old, new in replacements:
        assert source.count(old) == 1, old
        source = source.replace(old, new)
    return POLICY.parse_workflow(source)


def variable(job):
    return job.upper().replace('-', '_') + '_RESULT'


def wiring_errors(path, document):
    errors = []
    jobs = document['jobs']
    gate, others = jobs['gate'], [name for name in jobs if name != 'gate']
    if gate.get('if') != 'always()':
        errors.append('the gate must run with exactly if: always()')
    if sorted(gate['needs']) != sorted(others):
        errors.append(f'the gate needs {sorted(gate["needs"])} instead of every other job {sorted(others)}')
    if len(gate['steps']) != 1 or set(gate['steps'][0]) != {'name', 'env', 'run'} or 'continue-on-error' in gate:
        errors.append('the gate must be one unconditional step')
    expected = {'EVENT_NAME': '${{ github.event_name }}', **{variable(name): '${{ needs.%s.result }}' % name for name in others}}
    if gate['steps'][0].get('env') != expected:
        errors.append('the gate must read the event and each result under its own name')
    for name in others:
        job = jobs[name]
        condition = {'dependency-review': "github.event_name == 'pull_request'"}.get(name, NOT_ON_PULL_REQUESTS if name in MACS[path] else None)
        if job.get('if') != condition:
            errors.append(f'{name} must have the condition {condition}, not {job.get("if")}')
        if job.get('needs') != ('public' if name in MACS[path] else None):
            errors.append(f'{name} must wait for {"the public check" if name in MACS[path] else "nothing"}')
        if 'continue-on-error' in job or any('continue-on-error' in step for step in job['steps']):
            errors.append(f'{name} must not be allowed to fail')
        # A job that skips its own work still reports success.
        for step in job['steps']:
            allowed = {None, 'always()'} | ({SCAN} if name == 'cpp-source' else set()) | ({AFTER_BUILD} if 'hosted-tests.py' in step.get('run', '') else set())
            if step.get('if') not in allowed:
                errors.append(f'{name}: a step has the condition {step["if"]}')
        if 'needs.' in json.dumps({key: value for key, value in job.items() if key != 'needs'}):
            errors.append(f"{name} reads another job's result")
    return errors


def gate_passes(path, case):
    script = workflow(path)['jobs']['gate']['steps'][0]['run']
    return subprocess.run(['bash', '-e', '-c', script], env={'PATH': os.environ['PATH'], **case}, capture_output=True, text=True)


def good(path, event):
    pull = event == 'pull_request'
    case = {variable(name): 'success' for name in workflow(path)['jobs'] if name != 'gate'}
    case.update({variable(name): 'skipped' if pull else 'success' for name in MACS[path]})
    if path == 'security.yml':
        case['DEPENDENCY_REVIEW_RESULT'] = 'success' if pull else 'skipped'
    return {'EVENT_NAME': event, **case}


class GateTests(unittest.TestCase):
    def test_exactly_one_set_of_results_passes_for_each_event(self):
        for path, event in itertools.product(MACS, EVENTS):
            base = good(path, event)
            with self.subTest(workflow=path, event=event):
                passed = gate_passes(path, base)
                self.assertEqual((passed.returncode, passed.stdout), (0, ''))
            for name, result in itertools.product([key for key in base if key != 'EVENT_NAME'], (*RESULTS, '')):
                if result != base[name]:
                    with self.subTest(workflow=path, event=event, job=name, result=result):
                        self.assertNotEqual(gate_passes(path, {**base, name: result}).returncode, 0)

    def test_an_unknown_event_needs_the_macs(self):
        for path in MACS:
            self.assertNotEqual(gate_passes(path, {**good(path, 'pull_request'), 'EVENT_NAME': ''}).returncode, 0)

    def test_a_missing_mac_is_not_called_a_failed_test(self):
        for path, macs in MACS.items():
            for name in macs:
                for result, phrase in (('abandoned', 'gave no Mac'), ('cancelled', 'time limit')):
                    blocked = gate_passes(path, {**good(path, 'push'), variable(name): result})
                    self.assertNotEqual(blocked.returncode, 0)
                    self.assertEqual(blocked.stdout.count('::error '), 1)
                    self.assertIn(phrase, blocked.stdout)


class WiringTests(unittest.TestCase):
    def test_both_gates_see_every_job(self):
        for path in MACS:
            with self.subTest(workflow=path):
                self.assertEqual(wiring_errors(path, workflow(path)), [])

    def test_a_weakened_gate_or_job_is_noticed(self):
        for path, old, new in (
                ('validate.yml', '    if: always()\n    needs', '    if: success()\n    needs'),
                ('validate.yml', 'needs: [public, policy, macos-15,', 'needs: [public, macos-15,'),
                ('validate.yml', 'MACOS_15_RESULT: ${{ needs.macos-15.result }}', 'MACOS_15_RESULT: ${{ needs.macos-26.result }}'),
                ('validate.yml', '    name: Runtime and distribution preview\n', "    name: Runtime and distribution preview\n    continue-on-error: true\n"),
                ('validate.yml', '      - name: Native window recovery policy\n', "      - name: Native window recovery policy\n        if: github.event_name == 'push'\n"),
                ('validate.yml', '      - name: Require every job, and', '      - if: false\n        name: Require every job, and'),
                ('security.yml', "    if: github.event_name == 'pull_request'\n", "    if: github.actor != 'someone'\n"),
                ('security.yml', '      - name: Build Swift app for analysis\n', "      - name: Build Swift app for analysis\n        if: steps.scope.outputs.needed != 'false'\n"),
                ('security.yml', 'actions, cpp-source, native-swift', 'actions, native-swift')):
            with self.subTest(change=new):
                self.assertTrue(wiring_errors(path, workflow(path, [(old, new)])))

    def test_the_release_check_knows_every_job(self):
        names = {'ci.yml': 'validate.yml', 'security.yml': 'security.yml'}
        for run, path in names.items():
            prefix = 'validate / ' if run == 'ci.yml' else ''
            jobs = workflow(path)['jobs']
            self.assertEqual({prefix + jobs[name]['name'] for name in MACS[path]}, set(RUNS.MACS[run]))
            self.assertEqual(prefix + jobs['gate']['name'], RUNS.GATES[run])
            self.assertEqual({prefix + job['name'] for name, job in jobs.items() if name not in {*MACS[path], 'gate', 'dependency-review'}},
                             set(RUNS.LINUX[run]))

    def test_every_mac_is_counted_and_there_are_never_more_than_five(self):
        found = {path: {name for name, job in workflow(path)['jobs'].items() if job['runs-on'].startswith('macos')} for path in MACS}
        self.assertEqual(found, MACS)
        self.assertEqual(sum(map(len, found.values())), 5)

    def test_both_systems_run_the_same_tests(self):
        jobs = workflow('validate.yml')['jobs']
        self.assertEqual(json.loads(json.dumps(jobs['macos-15']).replace('macos-15', 'macos-26')), jobs['macos-26'])

    def test_an_upload_never_collides_with_an_earlier_attempt(self):
        for name in MACS['validate.yml']:
            uploads = [step['with'] for step in workflow('validate.yml')['jobs'][name]['steps'] if step.get('uses', '').startswith('actions/upload-artifact@')]
            self.assertTrue(uploads)
            for upload in uploads:
                self.assertTrue('github.run_attempt' in upload['name'] or upload.get('overwrite') == 'true', upload['name'])


class PublicTests(unittest.TestCase):
    def test_no_mac_starts_unless_the_repository_is_public_right_now(self):
        for path in ('validate.yml', 'security.yml', 'release.yml', 'release-rehearsal.yml'):
            jobs = workflow(path)['jobs']
            for name, job in jobs.items():
                if not job['runs-on'].startswith('macos'):
                    continue
                with self.subTest(workflow=path, job=name):
                    step = jobs[job['needs']]['steps'][0]
                    self.assertTrue(jobs[job['needs']]['runs-on'].startswith('ubuntu'))
                    self.assertNotIn('always()', job.get('if', ''))
                    self.assertNotIn('if', step)
                    self.assertEqual(step['env'], {'GH_TOKEN': '${{ github.token }}'})
                    for answer, status in (('echo public', 0), ('echo private', 1), ('echo internal', 1), ('echo null', 1), ('exit 1', 1), ('true', 1)):
                        with tempfile.TemporaryDirectory() as directory:
                            fake = Path(directory) / 'gh'
                            fake.write_text(f'#!/bin/sh\n[ "$*" = "api repos/owner/repo --jq .visibility" ] || exit 9\n{answer}\n')
                            fake.chmod(0o755)
                            result = subprocess.run(['bash', '-e', '-c', step['run']],
                                                    env={'PATH': f'{directory}:{os.environ["PATH"]}', 'GITHUB_REPOSITORY': 'owner/repo'})
                        self.assertEqual(result.returncode, status, answer)


class SourceScanTests(unittest.TestCase):
    """The C++ scan of a pull request skips its own work when the engine can't be affected."""

    def setUp(self):
        self.steps = workflow('security.yml')['jobs']['cpp-source']['steps']
        self.choose = next(step for step in self.steps if step.get('id') == 'scope')

    def test_every_step_after_the_choice_follows_it(self):
        after = self.steps[self.steps.index(self.choose) + 1:]
        self.assertEqual([step.get('if') for step in after], [SCAN] * 6)
        self.assertNotIn('if', self.choose)

    def test_only_a_clear_answer_skips_the_scan(self):
        for event, answer, needed in (('pull_request', 'echo documents', 'false'), ('pull_request', 'echo app', 'false'),
                                      ('pull_request', 'echo engine', 'true'), ('pull_request', 'true', 'true'), ('pull_request', 'exit 1', None),
                                      ('push', 'echo documents', 'true'), ('schedule', 'exit 1', 'true')):
            with self.subTest(event=event, answer=answer), tempfile.TemporaryDirectory() as directory:
                fake, output = Path(directory) / 'python3', Path(directory) / 'output'
                fake.write_text(f'#!/bin/sh\n{answer}\n')
                fake.chmod(0o755)
                output.touch()
                result = subprocess.run(['bash', '-e', '-c', self.choose['run']], capture_output=True,
                                        env={'PATH': f'{directory}:{os.environ["PATH"]}', 'EVENT_NAME': event, 'GITHUB_OUTPUT': str(output)})
                self.assertEqual(result.returncode == 0, needed is not None)
                self.assertEqual(output.read_text(), f'needed={needed}\n' if needed else '')

    def test_the_change_is_compared_with_the_main_it_would_join(self):
        self.assertIn('change-scope.py --base HEAD^1 --head HEAD', self.choose['run'])
        self.assertEqual(self.steps[0]['with']['fetch-depth'], '2')


class ReleaseTests(unittest.TestCase):
    GUARD = 'python3 scripts/ci/release-guard.py source --remote'
    EVIDENCE = 'python3 scripts/ci/main_runs.py release --sha "$RELEASE_SHA" --accept "$ACCEPTED_FAILURES"'

    def setUp(self):
        self.jobs = workflow('release.yml')['jobs']

    def test_every_protected_job_asks_for_the_evidence_again_before_it_acts(self):
        # An approval can wait for weeks. What was true before it may not be true after it.
        self.assertEqual(set(self.jobs), {'preflight', 'sign', 'draft', 'publish'})
        for name, job in self.jobs.items():
            with self.subTest(job=name):
                runs = [re.sub(r'(?m)^ +', '', step.get('run', '')).strip() for step in job['steps']]
                last = self.EVIDENCE if name == 'preflight' else f'{self.GUARD}\n{self.EVIDENCE}'
                self.assertEqual(runs.count(last), 1)
                step = job['steps'][runs.index(last)]
                self.assertEqual(set(step), {'name', 'run', 'env'})
                self.assertEqual((job['permissions']['actions'], job['permissions']['checks']), ('read', 'read'))
                self.assertEqual(job['env']['ACCEPTED_FAILURES'], '${{ inputs.accept_failures }}')
                guard = next(index for index, run in enumerate(runs) if self.GUARD in run)
                self.assertLess(guard, runs.index(last), 'a cheap look comes first')
                acts = [index for index, step in enumerate(job['steps'])
                        if 'secrets.' in json.dumps(step) or 'attest@' in step.get('uses', '')
                        or ('release-publish.py' in step.get('run', '') and '--download' not in step['run'])]
                self.assertTrue(name == 'preflight' or acts[0] == runs.index(last) + 1, 'something comes between the check and the act')
                self.assertFalse(any('continue-on-error' in step for step in job['steps']))

    def test_a_full_rehearsal_needs_the_same_evidence_right_before_it_signs(self):
        job = workflow('release-rehearsal.yml')['jobs']['rehearse']
        runs = [step.get('run', '').strip() for step in job['steps']]
        signing = runs.index('bash scripts/ci/release-sign.sh')
        self.assertEqual(runs[signing - 1], self.EVIDENCE)
        self.assertEqual({job['steps'][index]['if'] for index in (signing - 1, signing)}, {"inputs.mode == 'full'"})
        self.assertEqual(job['permissions'], {'contents': 'read', 'actions': 'read', 'checks': 'read'})

    def test_the_facts_typed_by_hand_are_checked_in_both(self):
        for path, name in (('release.yml', 'preflight'), ('release-rehearsal.yml', 'plan')):
            runs = [step.get('run', '').strip() for step in workflow(path)['jobs'][name]['steps']]
            self.assertIn('python3 scripts/ci/release-guard.py plan "$RELEASE_VERSION" '
                          "${{ inputs.accept_entitlements_change && '--accept-entitlements-change' || '' }}", runs)

    def test_a_release_makes_a_draft_or_finishes_one_and_never_falls_from_one_to_the_other(self):
        self.assertEqual((self.jobs['sign']['needs'], self.jobs['sign']['if']), ('preflight', "needs.preflight.outputs.mode == 'create'"))
        self.assertEqual((self.jobs['draft']['needs'], self.jobs['draft'].get('if')), ('sign', None))
        self.assertEqual(self.jobs['publish']['needs'], ['preflight', 'sign', 'draft'])
        condition = ' '.join(self.jobs['publish']['if'].split()).removeprefix('${{ ').removesuffix(' }}')
        # Without a status function of its own, GitHub skips a job after a skipped one.
        self.assertTrue(condition.startswith('!cancelled() && '))
        condition = re.sub(r'needs\.(\w+)\.(?:outputs\.)?(\w+)', r"case['\1']['\2']", condition).replace('!cancelled()', 'True').replace('&&', 'and').replace('||', 'or')
        for preflight, mode, sign, draft in itertools.product(RESULTS, ('create', 'resume', ''), RESULTS, RESULTS):
            case = {'preflight': {'result': preflight, 'mode': mode}, 'sign': {'result': sign}, 'draft': {'result': draft}}
            self.assertEqual(eval(condition, {'case': case}), preflight == 'success' and (mode, sign, draft) in {
                ('create', 'success', 'success'), ('resume', 'skipped', 'skipped')}, case)

    def test_the_draft_to_finish_must_be_an_exact_id_and_checksum(self):
        step = next(step for step in self.jobs['preflight']['steps'] if step.get('id') == 'mode')
        digest = 'a' * 64
        for draft, expected in (('', 'mode=create\n'), (f'123:{digest}', f'mode=resume\nrelease_id=123\ndigest={digest}\n'),
                                ('123', None), (f'0:{digest}', None), (f'123:{digest}\nmode=create', None), (f' 123:{digest}', None),
                                (f'123:{digest[:-1]}', None), (f'123:{digest.upper()}', None), (' ', None)):
            with self.subTest(draft=draft), tempfile.NamedTemporaryFile('r') as output:
                result = subprocess.run(['bash', '-e', '-c', step['run']], capture_output=True,
                                        env={'PATH': os.environ['PATH'], 'DRAFT': draft, 'GITHUB_OUTPUT': output.name})
                self.assertEqual((result.returncode == 0, output.read()), (expected is not None, expected or ''))

    def test_publishing_checks_the_same_draft_that_was_tried(self):
        job = self.jobs['publish']
        for name, output in (('RELEASE_ID', 'release_id'), ('RELEASE_DIGEST', 'digest')):
            self.assertEqual(job['env'][name], "${{ needs.preflight.outputs.mode == 'resume' && needs.preflight.outputs.%s || needs.draft.outputs.%s }}" % (output, output))
        runs = '\n'.join(step.get('run', '') for step in job['steps'])
        order = [runs.index(text) for text in ('release-publish.py --download', 'gh attestation verify', 'release-publish.py --publish')]
        self.assertEqual(order, sorted(order))
        self.assertEqual(runs.count('release-publish.py'), 2)


if __name__ == '__main__':
    unittest.main()
