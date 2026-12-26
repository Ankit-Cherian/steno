"""Regression tests for unsafe workflow structure and policy bypasses."""

import importlib.util
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
import unittest


SPEC = importlib.util.spec_from_file_location('workflow_policy', Path(__file__).parents[1] / 'check-policy.py')
POLICY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(POLICY)

VALID = '''name: Test
on:
  pull_request:
permissions:
  contents: read
jobs:
  test:
    runs-on: ubuntu-24.04
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@1111111111111111111111111111111111111111
        with:
          persist-credentials: false
      - name: Check
        run: |
          echo 'uses: not-a-real-action@v1'
          echo 'permissions: write-all'
'''


def jobs_that_run(jobs, failed):
    """The jobs GitHub starts when one fails: by default a failure or a skip stops
    every job that needs it, directly or not, unless its condition says otherwise."""
    started, stopped = set(), set()
    while len(started) + len(stopped) < len(jobs):
        for name, job in jobs.items():
            needs = job.get('needs', [])
            needs = {needs} if isinstance(needs, str) else set(needs)
            if name in started | stopped or not needs <= started | stopped:
                continue
            overrides = re.search(r'\b(always|cancelled|failure)\(', str(job.get('if', '')))
            blocked = needs & (stopped | {failed})
            (stopped if blocked and not overrides else started).add(name)
    return started


class WorkflowPolicyTests(unittest.TestCase):
    def assert_rejected(self, source, fragment):
        errors = POLICY.check_workflow(source)
        self.assertTrue(errors, 'unsafe workflow unexpectedly passed')
        self.assertIn(fragment, '\n'.join(errors))

    def test_explicit_safe_workflow_and_shell_body_pass(self):
        self.assertEqual(POLICY.check_workflow(VALID), [])

    def test_unpinned_action(self):
        self.assert_rejected(VALID.replace('1111111111111111111111111111111111111111', 'v4'), 'full commit SHA')

    def test_short_sha_and_docker_tag(self):
        for reference in ('actions/checkout@abcdef1', 'docker://alpine:latest'):
            with self.subTest(reference=reference):
                self.assert_rejected(VALID.replace('actions/checkout@' + '1' * 40, reference), 'full commit SHA')

    def test_quoted_uses_key_is_checked(self):
        self.assert_rejected(VALID.replace('uses:', '"uses":').replace('1' * 40, 'v4'), 'full commit SHA')

    def test_checkout_must_disable_credentials(self):
        for replacement in ('true', '${{ false }}'):
            with self.subTest(value=replacement):
                self.assert_rejected(VALID.replace('persist-credentials: false', f'persist-credentials: {replacement}'), 'persist-credentials: false')
        self.assert_rejected(VALID.replace('        with:\n          persist-credentials: false\n', ''), 'persist-credentials: false')

    def test_forbidden_event_all_supported_spellings(self):
        for declaration in ('on: [pull_request_target]', "'on': pull_request_target", 'on:\n  "pull_request_target":', 'on:\n  - pull_request_target'):
            with self.subTest(declaration=declaration):
                self.assert_rejected(VALID.replace('on:\n  pull_request:', declaration), 'forbidden workflow trigger')

    def test_a_reused_job_body_is_checked_in_full(self):
        steps = VALID.index('    steps:\n')
        shared = VALID[:steps] + '    steps: &checks\n' + VALID[steps + len('    steps:\n'):]
        reuse = '  again:\n    runs-on: ubuntu-24.04\n    timeout-minutes: 10\n    steps: *checks\n'
        self.assertEqual(POLICY.check_workflow(shared + reuse), [])
        jobs = POLICY.parse_workflow(shared + reuse)['jobs']
        self.assertEqual(jobs['again']['steps'], jobs['test']['steps'])
        self.assertIsNot(jobs['again']['steps'], jobs['test']['steps'])
        unpinned = POLICY.check_workflow((shared + reuse).replace('1' * 40, 'v4'))
        self.assertEqual(sum('full commit SHA' in error for error in unpinned), 2)
        for change in (reuse.replace('*checks', '*other'), reuse.replace('steps: *checks', 'env: *checks'),
                       reuse.replace('timeout-minutes: 10', 'timeout-minutes: *checks'), reuse + '      - run: echo extra\n',
                       reuse.replace('*checks', '&checks\n      - run: echo again')):
            with self.subTest(change=change):
                self.assertNotEqual(POLICY.check_workflow(shared + change), [])
        # An alias cannot come before its anchor.
        self.assertNotEqual(POLICY.check_workflow(shared.replace('jobs:\n', 'jobs:\n' + reuse)), [])

    def test_workflow_run_is_not_privileged_pr_escape_hatch(self):
        self.assert_rejected(VALID.replace('pull_request:', 'workflow_run:'), 'forbidden workflow trigger')

    def test_flow_mapping_and_aliases_fail_closed(self):
        replacements = [
            ('on:\n  pull_request:', 'on: {pull_request_target: null}'),
            ('permissions:\n  contents: read', 'permissions: &grants\n  contents: write'),
            ('permissions:\n  contents: read', 'permissions: *grants'),
            ('    timeout-minutes: 10', '    <<: *defaults'),
        ]
        for before, after in replacements:
            with self.subTest(after=after):
                self.assertTrue(POLICY.check_workflow(VALID.replace(before, after)))

    def test_duplicate_keys_fail_closed(self):
        self.assert_rejected(VALID.replace('          persist-credentials: false', '          persist-credentials: false\n          persist-credentials: true'), 'duplicate key')

    def test_write_all_and_workflow_write_scope_rejected(self):
        self.assert_rejected(VALID.replace('permissions:\n  contents: read', 'permissions: write-all'), 'least-privilege')
        self.assert_rejected(VALID.replace('contents: read', 'contents: write'), 'read-only')
        self.assert_rejected(VALID.replace('    runs-on:', '    permissions: write-all\n    runs-on:'), 'explicit scope map')

    def test_only_approved_jobs_may_write_or_use_an_environment_or_secrets(self):
        self.assertEqual(POLICY.check_privileges('validate.yml', VALID), [])
        job = '  test:\n'
        for added, fragment in (
                ('    permissions:\n      contents: write\n', "write permissions ['contents']"),
                ('    permissions:\n      id-token: write\n', "write permissions ['id-token']"),
                ('    environment: release\n', 'environment release differs'),
                ('    env:\n      KEY: ${{ secrets.KEY }}\n', 'may use secrets'),
                ('    env:\n      KEY: ${{ toJSON(secrets) }}\n', 'may use secrets')):
            # The same job is refused under a known name, a release name and a new one.
            for name in ('validate.yml', 'release.yml', 'new.yml'):
                with self.subTest(added=added, name=name):
                    source = VALID.replace(job, job + added)
                    self.assertEqual(POLICY.check_workflow(source), [])
                    self.assertIn(fragment, '\n'.join(POLICY.check_privileges(name, source)))
        inherited = VALID.split('jobs:\n')[0] + 'jobs:\n  call:\n    uses: ./.github/workflows/validate.yml\n    secrets: inherit\n'
        self.assertIn('may use secrets', '\n'.join(POLICY.check_privileges('ci.yml', inherited)))

    def test_every_approved_privilege_is_in_use_and_no_other(self):
        root = Path(__file__).parents[3] / '.github/workflows'
        for path in sorted(root.glob('*.yml')):
            with self.subTest(workflow=path.name):
                source = path.read_text()
                self.assertEqual(POLICY.check_privileges(path.name, source), [])
                # A renamed or removed job must not leave its approval behind.
                self.assertLessEqual(set(POLICY.PRIVILEGED.get(path.name, {})), set(POLICY.parse_workflow(source)['jobs']))
        self.assertLessEqual(set(POLICY.PRIVILEGED), {path.name for path in root.glob('*.yml')})

    def test_an_approved_job_cannot_gain_another_permission(self):
        source = (Path(__file__).parents[3] / '.github/workflows/release.yml').read_text()
        widened = source.replace('      id-token: write\n', '      id-token: write\n      packages: write\n')
        self.assertNotEqual(source, widened)
        self.assertIn('sign: write permissions', '\n'.join(POLICY.check_privileges('release.yml', widened)))

    def test_missing_or_excessive_timeout(self):
        self.assert_rejected(VALID.replace('    timeout-minutes: 10\n', ''), 'timeout-minutes')
        for value in ('0', '121', '${{ inputs.timeout }}'):
            self.assert_rejected(VALID.replace('timeout-minutes: 10', 'timeout-minutes: ' + value), 'timeout-minutes')

    def test_step_timeout_does_not_substitute_for_job_timeout(self):
        source = VALID.replace('    timeout-minutes: 10\n', '').replace('      - name: Check', '      - name: Check\n        timeout-minutes: 10')
        self.assert_rejected(source, 'timeout-minutes')

    def test_pinned_reusable_job_needs_no_runner_timeout(self):
        source = VALID.split('jobs:')[0] + 'jobs:\n  call:\n    uses: ./.github/workflows/validate.yml\n'
        self.assertEqual(POLICY.check_workflow(source), [])

    def test_reusable_external_workflow_must_be_pinned(self):
        source = VALID.split('jobs:')[0] + 'jobs:\n  call:\n    uses: owner/repo/.github/workflows/build.yml@main\n'
        self.assert_rejected(source, 'full commit SHA')

    def test_matrix_runner_values_are_checked(self):
        source = VALID.replace('runs-on: ubuntu-24.04', 'runs-on: ${{ matrix.os }}\n    strategy:\n      matrix:\n        os: [macos-15, macos-26]')
        self.assertEqual(POLICY.check_workflow(source), [])
        self.assert_rejected(source.replace('macos-26]', 'self-hosted]'), 'approved GitHub-hosted runner')

    def test_event_interpolation_is_rejected_but_env_is_supported(self):
        self.assert_rejected(VALID.replace("echo 'uses: not-a-real-action@v1'", 'echo "${{ github.event.pull_request.title }}"'), 'pass event data through env')
        source = VALID.replace('        run: |', '        env:\n          TITLE: ${{ github.event.pull_request.title }}\n        run: |')
        self.assertEqual(POLICY.check_workflow(source), [])

    def codeql_workflow(self, action, workflow_env=None, job_env=None, step_env=None):
        source = VALID.replace('actions/checkout@', f'github/codeql-action/{action}@')
        for marker, indent, values in (
            ('jobs:', '', workflow_env),
            ('    steps:', '    ', job_env),
            ('        with:', '        ', step_env),
        ):
            if values is not None:
                env = indent + 'env:\n'
                env += ''.join(f'{indent}  {key}: {value}\n' for key, value in values.items())
                source = source.replace(marker, env + marker)
        return source

    def test_codeql_requires_full_source_queries_for_init_and_analyze(self):
        for action in ('init', 'analyze'):
            with self.subTest(action=action):
                self.assert_rejected(self.codeql_workflow(action), 'CODEQL_ACTION_DIFF_INFORMED_QUERIES')

    def test_codeql_inherits_explicit_false_at_each_environment_scope(self):
        for action in ('init', 'analyze'):
            for scope in ('workflow_env', 'job_env', 'step_env'):
                for literal in ('false', '"false"', "'false'"):
                    with self.subTest(action=action, scope=scope, literal=literal):
                        source = self.codeql_workflow(action, **{scope: {
                            'CODEQL_ACTION_DIFF_INFORMED_QUERIES': literal,
                        }})
                        self.assertEqual(POLICY.check_workflow(source), [])

    def test_codeql_rejects_nonliteral_or_enabled_queries_at_each_scope(self):
        for action in ('init', 'analyze'):
            for scope in ('workflow_env', 'job_env', 'step_env'):
                for value in ('true', '${{ false }}', '${{ vars.DIFF_QUERIES }}', '""', 'False', ''):
                    with self.subTest(action=action, scope=scope, value=value):
                        source = self.codeql_workflow(action, **{scope: {
                            'CODEQL_ACTION_DIFF_INFORMED_QUERIES': value,
                        }})
                        self.assert_rejected(source, 'CODEQL_ACTION_DIFF_INFORMED_QUERIES')

    def test_codeql_narrower_unsafe_override_cannot_hide_behind_workflow_false(self):
        for action in ('init', 'analyze'):
            for scope in ('job_env', 'step_env'):
                for value in ('true', '${{ false }}', ''):
                    with self.subTest(action=action, scope=scope, value=value):
                        source = self.codeql_workflow(action,
                            workflow_env={'CODEQL_ACTION_DIFF_INFORMED_QUERIES': 'false'},
                            **{scope: {'CODEQL_ACTION_DIFF_INFORMED_QUERIES': value}})
                        self.assert_rejected(source, 'CODEQL_ACTION_DIFF_INFORMED_QUERIES')

    def test_codeql_uses_most_specific_environment_value(self):
        for action in ('init', 'analyze'):
            with self.subTest(action=action):
                source = self.codeql_workflow(action,
                    workflow_env={'CODEQL_ACTION_DIFF_INFORMED_QUERIES': 'true'},
                    job_env={'CODEQL_ACTION_DIFF_INFORMED_QUERIES': 'true'},
                    step_env={'CODEQL_ACTION_DIFF_INFORMED_QUERIES': 'false'})
                self.assertEqual(POLICY.check_workflow(source), [])
                inherited = self.codeql_workflow(action,
                    workflow_env={'CODEQL_ACTION_DIFF_INFORMED_QUERIES': 'false'},
                    job_env={'OTHER': 'true'}, step_env={'ANOTHER': 'true'})
                self.assertEqual(POLICY.check_workflow(inherited), [])

    def test_codeql_environment_indirection_fails_closed(self):
        for action in ('init', 'analyze'):
            for scope, marker in (('workflow_env', 'jobs:'), ('job_env', '    steps:'), ('step_env', '        with:')):
                for value in ('${{ fromJSON(vars.ENV) }}', '[false]', ''):
                    with self.subTest(action=action, scope=scope, value=value):
                        source = self.codeql_workflow(action)
                        indent = marker[:len(marker) - len(marker.lstrip())]
                        source = source.replace(marker, f'{indent}env: {value}\n' + marker)
                        self.assert_rejected(source, 'CodeQL env must be an explicit mapping')

    def test_codeql_similarly_named_or_unrelated_actions_do_not_require_flag(self):
        for action in ('upload-sarif', 'init-extra', 'analyze-extra'):
            with self.subTest(action=action):
                self.assertEqual(POLICY.check_workflow(self.codeql_workflow(action)), [])

    def test_ci_avoids_duplicate_feature_pushes_and_keeps_validation_entrypoints(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/ci.yml').read_text())
        self.assertEqual(workflow['on']['push'], {'branches': ['main']})
        self.assertTrue({'pull_request', 'merge_group', 'workflow_dispatch'} <= set(workflow['on']))
        self.assertEqual(workflow['jobs']['validate']['uses'], './.github/workflows/validate.yml')
        self.assertNotIn('if', workflow['jobs']['validate'])
        # Weekly full validation of main, an hour after the weekly Security scan.
        self.assertEqual(workflow['on']['schedule'], [{'cron': '31 9 * * 1'}])
        security = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        self.assertEqual(security['on']['schedule'], [{'cron': '31 8 * * 1'}])

    def run_with_fake_python(self, command, status):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fake = root / 'python3'
            fake.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$ARGUMENT_LOG"\nexit "$GATE_EXIT_STATUS"\n')
            fake.chmod(0o755)
            arguments = root / 'arguments.txt'
            environment = {**os.environ, 'PATH': str(root) + os.pathsep + os.environ['PATH'],
                           'ARGUMENT_LOG': str(arguments), 'GATE_EXIT_STATUS': str(status)}
            result = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', command],
                                    env=environment, cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, status, result.stdout + result.stderr)
            return arguments.read_text().splitlines()

    def test_security_workflow_dispatches_cpp_review_and_preserves_gate_failure(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        for job, category in (('native-cpp', '/language:c-cpp'), ('native-swift', '/language:swift')):
            steps = [step for step in workflow['jobs'][job]['steps']
                     if step.get('name') == 'Block high and critical findings']
            self.assertEqual(len(steps), 1)
            for status in (0, 31):
                with self.subTest(job=job, status=status):
                    expected = ['scripts/ci/check-sarif.py', '--directory', 'build/codeql-results',
                                '--category', category]
                    if category == '/language:c-cpp':
                        expected += ['--reviewed-dispositions', 'scripts/ci/reviewed-findings.json',
                                     '--source-root', '.']
                    self.assertEqual(self.run_with_fake_python(steps[0]['run'], status), expected)

    def test_each_compiled_scan_analyzes_exactly_its_language(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        for job, language in (('native-swift', 'swift'), ('native-cpp', 'c-cpp')):
            with self.subTest(job=job):
                steps = workflow['jobs'][job]['steps']
                init = [step['with'] for step in steps if str(step.get('uses', '')).startswith('github/codeql-action/init@')]
                analyze = [step['with'] for step in steps if str(step.get('uses', '')).startswith('github/codeql-action/analyze@')]
                self.assertEqual([entry['languages'] for entry in init], [language])
                self.assertEqual(init[0]['build-mode'], 'manual')
                self.assertEqual(init[0]['queries'], 'security-extended')
                self.assertEqual([entry['category'] for entry in analyze], [f'/language:{language}'])
                self.assertEqual(workflow['jobs'][job]['name'], f'CodeQL ({language})')
                self.assertEqual(workflow['jobs'][job]['permissions'], {'contents': 'read', 'security-events': 'write'})
                self.assertNotIn('strategy', workflow['jobs'][job])
        self.assertNotIn('native', workflow['jobs'])
        builds = {job: [step.get('run', '') for step in workflow['jobs'][job]['steps']] for job in ('native-swift', 'native-cpp')}
        self.assertTrue(any('xcodebuild build' in run for run in builds['native-swift']))
        # CMake may configure before tracing starts. The complete build comes after it.
        cpp = workflow['jobs']['native-cpp']
        helper = 'bash scripts/build-whisper-runtime-helper.sh'
        position = next(index for index, step in enumerate(cpp['steps'])
                        if str(step.get('uses', '')).startswith('github/codeql-action/init@'))
        native = [(index > position, run) for index, run in enumerate(builds['native-cpp']) if 'native-build' in run or helper in run]
        self.assertEqual(native, [(False, 'bash scripts/ci/configure-native-build.sh'), (True, helper)])
        self.assertEqual(cpp['env']['CMAKE_EXPORT_COMPILE_COMMANDS'], 'ON')
        # The tracer must see the whole build. Tracing only the compilers kept every
        # file in the scan but dropped a finding, so nothing may turn it off.
        for job in ('native-swift', 'native-cpp'):
            for step in workflow['jobs'][job]['steps']:
                self.assertNotIn('DYLD_INSERT_LIBRARIES', str(step))
                self.assertNotIn('SWIFT_EXEC', str(step))
                self.assertNotIn('COMPILER_LAUNCHER', str(step))

    def test_each_compiled_scan_proves_which_sources_it_read(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        for job, language, build in (('native-swift', 'swift', []), ('native-cpp', 'cpp', ['--build', 'vendor/whisper.cpp/build-steno'])):
            with self.subTest(job=job):
                steps = workflow['jobs'][job]['steps']
                analyze = [index for index, step in enumerate(steps) if step.get('id') == 'analyze']
                self.assertEqual(len(analyze), 1)
                self.assertTrue(steps[analyze[0]]['uses'].startswith('github/codeql-action/analyze@'))
                check = steps[analyze[0] + 1]
                self.assertEqual(check['env'], {'DATABASES': '${{ steps.analyze.outputs.db-locations }}'})
                command = check['run'].replace('"$DATABASES"', "'locations'")
                for status in (0, 1):
                    self.assertEqual(self.run_with_fake_python(command, status),
                                     ['scripts/ci/check-codeql-sources.py', '--language', language, '--databases', 'locations', *build])

    def test_reviewed_sources_are_checked_on_every_event(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        job = workflow['jobs']['review-sources']
        self.assertNotIn('if', job)
        self.assertNotIn('needs', job)
        self.assertNotIn('permissions', job)
        self.assertEqual(job['runs-on'], 'ubuntu-24.04')
        runs = [step['run'] for step in job['steps'] if 'run' in step]
        self.assertEqual(len(runs), 1)
        self.assertEqual(self.run_with_fake_python(runs[0], 0), [
            'scripts/ci/check-sarif.py', '--check-reviewed-sources', 'scripts/ci/reviewed-findings.json',
            '--source-root', '.', '--runtime-lock', 'scripts/ci/runtime-lock.json'])
        self.assertEqual(self.run_with_fake_python(runs[0], 1)[1], '--check-reviewed-sources')

    def test_only_pull_request_runs_can_be_cancelled_by_a_newer_run(self):
        for path, prefix in (('ci.yml', 'ci-'), ('security.yml', 'security-')):
            with self.subTest(workflow=path):
                workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows' / path).read_text())
                concurrency = workflow['concurrency']
                self.assertEqual(concurrency['cancel-in-progress'], "${{ github.event_name == 'pull_request' }}")
                # Every non-PR run (main pushes, schedules, dispatches, release calls) gets a group of its own,
                # so it can be neither cancelled nor replaced while pending.
                self.assertEqual(concurrency['group'], prefix + "${{ github.event_name == 'pull_request' && "
                                 "format('pr-{0}', github.event.pull_request.number) || format('run-{0}', github.run_id) }}")

    def test_no_job_can_use_a_billed_runner(self):
        # Larger runners cost money even in a public repository.
        source = (Path(__file__).parents[3] / '.github/workflows/validate.yml').read_text()
        for runner in ('macos-15-xlarge', 'macos-15-large', 'macos-latest-xlarge', 'ubuntu-24.04-16core', 'self-hosted'):
            with self.subTest(runner=runner):
                changed = source.replace('    runs-on: macos-15\n', f'    runs-on: {runner}\n', 1)
                self.assertNotEqual(changed, source)
                self.assertTrue(any('approved GitHub-hosted runner' in error for error in POLICY.check_workflow(changed)))

    def test_a_private_repository_stops_before_any_macos_job(self):
        # Standard runners are billed there. Every macOS job needs this one.
        for path in ('validate.yml', 'security.yml'):
            jobs = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows' / path).read_text())['jobs']
            step = jobs['changes']['steps'][0]
            self.assertEqual(step['env'], {'PRIVATE': '${{ github.event.repository.private }}'})
            for private, status in (('true', 1), ('false', 0)):
                with self.subTest(workflow=path, private=private):
                    result = subprocess.run(['bash', '-e', '-c', step['run']], env={**os.environ, 'PRIVATE': private})
                    self.assertEqual(result.returncode, status)
            for name, job in jobs.items():
                if job['runs-on'] != 'ubuntu-24.04':
                    first = name.removesuffix('-second')
                    self.assertEqual(job['needs'], 'changes' if first == name else first, name)
                    self.assertEqual(jobs[first]['needs'], 'changes', name)

    def test_runtime_job_uploads_preview_before_slow_suites_and_runs_both_stages(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/validate.yml').read_text())
        steps = workflow['jobs']['runtime']['steps']
        runs = [step.get('run', '') for step in steps]
        def position(fragment):
            matches = [index for index, run in enumerate(runs) if fragment in run]
            self.assertEqual(len(matches), 1, fragment)
            return matches[0]
        fast = position('runtime-checks.sh --stage fast ')
        benchmark = position('scripts/ci/benchmark.sh')
        preview = position('release-dmg.sh --unsigned-preview')
        upload = next(index for index, step in enumerate(steps)
                      if step.get('name') == 'Upload preview for manual testing')
        slow = position('runtime-checks.sh --stage slow ')
        self.assertEqual(sorted([fast, benchmark, preview, upload, slow]), [fast, benchmark, preview, upload, slow])
        # Both stages share one output directory and neither can be skipped by its own condition.
        output = '--output "$GITHUB_WORKSPACE/build/ci/runtime"'
        for index in (fast, slow):
            self.assertIn(output, runs[index])
            self.assertNotIn('if', steps[index])
            self.assertNotIn('continue-on-error', steps[index])
        self.assertEqual(sum('runtime-checks.sh' in run for run in runs), 2)
        # One Swift build: the package default, which the preview's bundled-runtime test also uses.
        self.assertEqual(workflow['jobs']['runtime']['env']['STENO_SWIFT_SCRATCH_PATH'],
                         '${{ github.workspace }}/StenoKit/.build')

    def test_hosted_tests_build_once_and_run_through_the_shard_guard(self):
        job = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/validate.yml').read_text())['jobs']['macos-15']
        steps = [step.get('run', '') for step in job['steps']]
        runs = '\n'.join(steps)
        # Every test starts after both builds, and nothing else compiles the app.
        build = steps.index('bash scripts/ci/build-tests.sh')
        first_test = min(index for index, run in enumerate(steps) if 'swift test ' in run or 'hosted-tests.py' in run)
        self.assertLess(build, first_test)
        self.assertNotIn('xcodebuild build', runs)
        script = (Path(__file__).parents[1] / 'build-tests.sh').read_text()
        self.assertEqual(script.count('xcodebuild build-for-testing '), 1)
        self.assertIn('-enableCodeCoverage YES', script)
        # The same options as the build, and the whole package suite.
        self.assertIn('swift build --package-path StenoKit --build-tests --enable-code-coverage --disable-index-store', script)
        self.assertIn('swift test --package-path StenoKit --enable-code-coverage --disable-index-store 2>&1', runs)
        self.assertNotIn('--filter', runs)
        self.assertNotIn('--skip', runs)
        self.assertEqual(runs.count('scripts/ci/hosted-tests.py '), 1)
        self.assertNotIn('--no-coverage', runs)
        # Every hosted run goes through the script that compares it with the sources.
        for direct in ('xcodebuild test ', 'test-without-building', '-only-testing', '-skip-testing'):
            self.assertNotIn(direct, runs)
        self.assertIn('test -s build/ci/renders/app/render-matrix.csv', runs)

    def test_swift_analysis_resolves_packages_before_tracing_the_same_build(self):
        workflow = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/security.yml').read_text())
        steps = workflow['jobs']['native-swift']['steps']
        def index(predicate):
            matches = [position for position, step in enumerate(steps) if predicate(step)]
            self.assertEqual(len(matches), 1)
            return matches[0]
        resolve = index(lambda step: '-resolvePackageDependencies' in step.get('run', ''))
        init = index(lambda step: str(step.get('uses', '')).startswith('github/codeql-action/init@'))
        build = index(lambda step: step.get('name') == 'Build Swift app for analysis')
        self.assertLess(resolve, init)
        self.assertLess(init, build)
        self.assertIn('-derivedDataPath build/codeql-swift', steps[resolve]['run'])
        self.assertIn('-derivedDataPath build/codeql-swift', steps[build]['run'])
        # Resolution must not compile the app; the traced build still does that.
        self.assertNotIn('xcodebuild build', steps[resolve]['run'])

    def test_native_analysis_checks_out_the_locked_whisper_revision(self):
        root = Path(__file__).parents[3]
        lock = json.loads((root / 'scripts/ci/runtime-lock.json').read_text())['whisper']
        workflow = POLICY.parse_workflow((root / '.github/workflows/security.yml').read_text())
        checkouts = [step['with'] for step in workflow['jobs']['native-cpp']['steps']
                     if str(step.get('uses', '')).startswith('actions/checkout@')
                     and 'repository' in step.get('with', {})]
        self.assertEqual(len(checkouts), 1)
        self.assertEqual(f"https://github.com/{checkouts[0]['repository']}.git", lock['repository'])
        self.assertEqual(checkouts[0]['ref'], lock['revision'])

    def test_release_signs_only_after_full_validation_of_the_same_run(self):
        root = Path(__file__).parents[3] / '.github/workflows'
        release = POLICY.parse_workflow((root / 'release.yml').read_text())['jobs']
        publish = POLICY.parse_workflow((root / 'publish-release.yml').read_text())['jobs']
        for jobs in (release, publish):
            for name in ('validate', 'security'):
                self.assertEqual(jobs[name]['uses'], f'./.github/workflows/{name}.yml')
                self.assertEqual(jobs[name]['needs'], 'preflight')
                self.assertNotIn('if', jobs[name])
        self.assertTrue({'preflight', 'validate', 'security'} <= set(release['sign']['needs']))
        self.assertNotIn('if', release['sign'])
        self.assertEqual(release['draft']['needs'], 'sign')
        self.assertNotIn('if', release['draft'])
        self.assertEqual(release['publish']['needs'], 'draft')
        self.assertEqual(release['publish']['if'], 'inputs.publish_release')
        self.assertTrue({'preflight', 'validate', 'security'} <= set(publish['publish']['needs']))
        self.assertNotIn('if', publish['publish'])

    def test_no_release_job_runs_after_a_failed_validation_or_scan(self):
        # A dropped first try fails the called workflow even when its second try
        # satisfies the gate, so a release then waits for a rerun.
        root = Path(__file__).parents[3] / '.github/workflows'
        checks = {'preflight', 'validate', 'security'}
        for path in ('release.yml', 'publish-release.yml'):
            jobs = POLICY.parse_workflow((root / path).read_text())['jobs']
            for failed in (None, 'validate', 'security'):
                with self.subTest(workflow=path, failed=failed):
                    self.assertEqual(jobs_that_run(jobs, failed), set(jobs) if failed is None else checks)

    def test_release_transfers_have_bounded_downloads_within_a_longer_job(self):
        jobs = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/workflows/release.yml').read_text())['jobs']
        for name in ('draft', 'publish'):
            with self.subTest(job=name):
                self.assertEqual(jobs[name]['timeout-minutes'], '30')
                downloads = [step for step in jobs[name]['steps']
                             if str(step.get('uses', '')).startswith('actions/download-artifact@')]
                self.assertEqual(len(downloads), 1)
                self.assertEqual(downloads[0].get('timeout-minutes'), '10')
                # The download precedes every step that writes a release.
                writes = [index for index, step in enumerate(jobs[name]['steps']) if 'release-publish.py' in step.get('run', '')]
                self.assertTrue(writes)
                self.assertLess(jobs[name]['steps'].index(downloads[0]), min(writes))

    def test_dependabot_checks_monthly_and_keeps_major_updates_separate(self):
        config = POLICY.parse_workflow((Path(__file__).parents[3] / '.github/dependabot.yml').read_text())
        ecosystems = {update['package-ecosystem']: update for update in config['updates']}
        self.assertEqual(set(ecosystems), {'github-actions', 'swift'})
        for name, update in ecosystems.items():
            with self.subTest(ecosystem=name):
                self.assertEqual(update['schedule']['interval'], 'monthly')
                groups = update['groups']
                self.assertEqual(len(groups), 1)
                self.assertEqual(next(iter(groups.values()))['update-types'], ['minor', 'patch'])

    def test_tab_indentation_and_document_indirection_rejected(self):
        self.assertTrue(POLICY.check_workflow(VALID.replace('  test:', '\ttest:')))
        self.assertTrue(POLICY.check_workflow('---\n' + VALID))


if __name__ == '__main__':
    unittest.main()
