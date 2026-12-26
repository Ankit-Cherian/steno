"""Ensure change classification cannot accidentally waive required checks."""
import importlib.util
import io
import itertools
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]

def load(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts/ci' / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

SELECT = load('select_checks', 'select-checks.py')
POLICY = load('selection_policy', 'check-policy.py')
GUARD = load('selection_release_guard', 'release-guard.py')

FULL = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'true', 'cpp_scan_required': 'true'}
DOCS = {'scope': 'docs', 'runtime_required': 'false', 'swift_scan_required': 'false', 'cpp_scan_required': 'false'}
TESTS = {'scope': 'full', 'runtime_required': 'false', 'swift_scan_required': 'false', 'cpp_scan_required': 'false'}
CI_FILES = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'false', 'cpp_scan_required': 'true'}
MANIFEST = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'true', 'cpp_scan_required': 'false'}
SCANS = {'scope': 'full', 'runtime_required': 'false', 'swift_scan_required': 'true', 'cpp_scan_required': 'true'}
RUNTIME = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'false', 'cpp_scan_required': 'false'}
NATIVE = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'false', 'cpp_scan_required': 'true'}
REVIEWED = {'scope': 'full', 'runtime_required': 'false', 'swift_scan_required': 'false', 'cpp_scan_required': 'true'}


def review_record(*paths):
    return json.dumps({'findings': [{'source_sha256': dict.fromkeys(paths, '0' * 64)}]})


def pull_request(before, after, ref='main'):
    return {'pull_request': {'base': {'sha': before, 'ref': ref}, 'head': {'sha': after}}}


class Repository:
    """A scratch Git repository; the classifier runs with it as the working directory."""

    def __init__(self, directory):
        self.root = Path(directory)
        self.git('init', '-q')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.invalid')

    def git(self, *args, input=None):
        return subprocess.check_output(['git', '-C', str(self.root), *args], input=input).decode().strip()

    def write(self, path, text='content\n'):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self, message='change'):
        self.git('add', '-A')
        self.git('commit', '-qm', message, '--allow-empty')
        return self.git('rev-parse', 'HEAD')

    def add_index_entry(self, mode, path, content=b'content\n'):
        # Builds entries the case-insensitive scratch volume cannot hold.
        if mode == '160000':
            sha = '1' * 40
        else:
            sha = self.git('hash-object', '-w', '--stdin', input=content)
        self.git('update-index', '-z', '--add', '--index-info', input=f'{mode} {sha}\t{path}\0'.encode())

    def commit_index(self, message='index change'):
        self.git('commit', '-qm', message)
        return self.git('rev-parse', 'HEAD')


class ScratchRepositoryTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Repository(temporary.name)
        original = Path.cwd()
        os.chdir(self.repo.root)
        self.addCleanup(os.chdir, original)
        for path in ('README.md', 'Steno/ContentView.swift', 'StenoTests/ViewTests.swift',
                     'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift',
                     'StenoKit/Sources/StenoKit/Services/SessionCoordinator.swift',
                     'runtime-helper/steno_prompt_scoring.h', 'scripts/ci/select-checks.py',
                     'Steno/DictationController.swift', 'program.py'):
            self.repo.write(path)
        self.repo.write(SELECT.REVIEW_RECORD, review_record('Steno/DictationController.swift'))
        self.base = self.repo.commit('baseline')

    def select(self, head, workflow='CI', base=None, ref='main'):
        return SELECT.select('pull_request', pull_request(base or self.base, head, ref), workflow)


class SelectionTests(ScratchRepositoryTest):
    def test_only_documentation_paths_are_allowed(self):
        for path in ('README.md', 'docs/release/1.0-checklist.md', 'docs/images/app.png'):
            self.assertTrue(SELECT.documentation_path(path))
        for path in ('Steno/View.swift', '.github/workflows/ci.yml', 'scripts/ci/tool.py', 'docs/test.sh', 'docs/../scripts/test.md', 'new-file.md', 'docs/conf.py'):
            self.assertFalse(SELECT.documentation_path(path))

    def test_real_git_diff_and_rename(self):
        self.repo.write('README.md', 'after\n')
        head = self.repo.commit('docs')
        for workflow in ('CI', 'Security'):
            self.assertEqual(self.select(head, workflow), DOCS)
        self.assertEqual(self.select(head, base=head), FULL)
        self.repo.git('mv', 'program.py', 'CONTRIBUTING.md')
        renamed = self.repo.commit('rename executable')
        # The unrecognized source side of the rename is still classified.
        self.assertEqual(self.select(renamed, base=head), FULL)
        (self.repo.root / 'README.md').unlink()
        (self.repo.root / 'README.md').symlink_to('CONTRIBUTING.md')
        linked = self.repo.commit('symlink')
        self.assertEqual(self.select(linked, base=renamed), FULL)
        (self.repo.root / 'CONTRIBUTING.md').unlink()
        self.assertEqual(self.select(self.repo.commit('delete documentation'), base=linked), DOCS)

    def test_each_kind_of_change_selects_its_jobs(self):
        cases = {
            'Steno/ContentView.swift': TESTS,
            'StenoTests/ViewTests.swift': TESTS,
            'StenoKit/Sources/StenoKit/Services/SessionCoordinator.swift': TESTS,
            'Steno/DictationController.swift': REVIEWED,
            'LICENSE': RUNTIME,
            'THIRD_PARTY_NOTICES.md': RUNTIME,
            'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift': RUNTIME,
            'runtime-helper/steno_prompt_scoring.h': NATIVE,
            '.github/workflows/security.yml': FULL,
            '.github/workflows/Security.yml': FULL,
            'project.yml': FULL,
            'StenoKit/Package.swift': MANIFEST,
            '.github/workflows/validate.yml': CI_FILES,
            'scripts/ci/select-checks.py': CI_FILES,
            'scripts/ci/a-new-script.py': CI_FILES,
            'scripts/ci/tools.sh': FULL,
            'scripts/ci/check-sarif.py': SCANS,
            'scripts/ci/runtime-lock.json': NATIVE,
            'scripts/ci/runtime-checks.sh': RUNTIME,
            'scripts/ci/hosted-tests.py': TESTS,
            'scripts/ci/release-sign.sh': DOCS,
            'scripts/ci/tests/test_release_signing.py': DOCS,
            'unrecognized/file.txt': FULL,
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.repo.git('checkout', '-q', '--detach', self.base)
                self.repo.write(path, 'edited\n')
                self.assertEqual(self.select(self.repo.commit(path)), expected)

    def test_mixed_changes_select_the_union(self):
        def change(*paths):
            self.repo.git('checkout', '-q', '--detach', self.base)
            for path in paths:
                self.repo.write(path, 'edited\n')
            return self.select(self.repo.commit())
        self.assertEqual(change('README.md', 'Steno/ContentView.swift'), TESTS)
        self.assertEqual(change('Steno/ContentView.swift', 'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift'), RUNTIME)
        self.assertEqual(change('StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift', 'runtime-helper/steno_prompt_scoring.h'), NATIVE)
        self.assertEqual(change('Steno/ContentView.swift', 'scripts/ci/select-checks.py'), CI_FILES)
        self.assertEqual(change('.github/workflows/validate.yml', 'StenoKit/Package.swift'), FULL)
        self.assertEqual(change('README.md', 'scripts/ci/release-sign.sh'), DOCS)
        self.assertEqual(change('Steno/ContentView.swift', 'scripts/ci/release-sign.sh'), TESTS)
        self.assertEqual(change('scripts/ci/tests/test_sarif.py', 'scripts/ci/check-sarif.py'), SCANS)

    def test_the_review_record_and_every_file_it_binds_run_the_c_scan(self):
        bound, other = 'Steno/DictationController.swift', 'Steno/ContentView.swift'
        cases = {
            'only the record': ({SELECT.REVIEW_RECORD: review_record(bound) + '\n'}, REVIEWED),
            'a bound file with its refreshed record': ({SELECT.REVIEW_RECORD: review_record(bound) + '\n', bound: 'edited\n'}, REVIEWED),
            'a bound file among other changes': ({bound: 'edited\n', 'README.md': 'edited\n'}, REVIEWED),
            'a bound file dropped from the record': ({SELECT.REVIEW_RECORD: review_record(other), bound: 'edited\n'}, REVIEWED),
            'a file newly added to the record': ({SELECT.REVIEW_RECORD: review_record(bound, other), other: 'edited\n'}, REVIEWED),
            'a bound file beside runtime code': ({bound: 'edited\n', 'LICENSE': 'edited\n'}, NATIVE),
            'a file the record does not bind': ({other: 'edited\n'}, TESTS),
        }
        for name, (changes, expected) in cases.items():
            with self.subTest(name):
                self.repo.git('checkout', '-q', '--detach', self.base)
                for path, text in changes.items():
                    self.repo.write(path, text)
                self.assertEqual(self.select(self.repo.commit(name)), expected)
        self.repo.git('checkout', '-q', '--detach', self.base)
        (self.repo.root / bound).unlink()
        (self.repo.root / SELECT.REVIEW_RECORD).unlink()
        self.assertEqual(self.select(self.repo.commit('delete both')), REVIEWED)

    def test_an_unreadable_review_record_selects_full(self):
        event, output = self.repo.root / '.git/event.json', self.repo.root / '.git/output'
        for text in ('not JSON', '{}', '{"findings": [{}]}'):
            with self.subTest(text=text):
                self.repo.git('checkout', '-q', '--detach', self.base)
                self.repo.write(SELECT.REVIEW_RECORD, text)
                event.write_text(json.dumps(pull_request(self.base, self.repo.commit())))
                output.write_text('')
                with patch.dict(os.environ, {'GITHUB_EVENT_PATH': str(event), 'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_WORKFLOW': 'CI',
                                             'GITHUB_OUTPUT': str(output)}), redirect_stdout(io.StringIO()):
                    SELECT.main()
                self.assertEqual(output.read_text(), ''.join(f'{key}={FULL[key]}\n' for key in SELECT.KEYS))

    def test_the_repository_record_binds_known_files(self):
        # Read the way the classifier reads it, so a change of format is noticed here.
        os.chdir(ROOT)
        bound = SELECT.bound_paths('HEAD')
        self.assertIn('Steno/DictationController.swift', bound)
        self.assertIn('runtime-helper/steno_whisper_runtime.cpp', bound)

    def test_deleting_or_renaming_into_a_runtime_path_selects_runtime(self):
        (self.repo.root / 'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift').unlink()
        self.assertEqual(self.select(self.repo.commit('delete')), RUNTIME)
        self.repo.git('checkout', '-q', '--detach', self.base)
        self.repo.git('mv', 'StenoTests/ViewTests.swift', 'StenoKit/Sources/StenoKit/Services/CommonEnglishWords.swift')
        self.assertEqual(self.select(self.repo.commit('rename')), RUNTIME)

    def test_symlink_or_submodule_anywhere_selects_full(self):
        for mode, path in (('120000', 'Steno/Link.swift'), ('160000', 'StenoTests/Vendor')):
            with self.subTest(mode=mode):
                self.repo.git('checkout', '-q', '--detach', self.base)
                self.repo.write('Steno/ContentView.swift', 'edited\n')
                self.repo.git('add', '-A')
                self.repo.add_index_entry(mode, path, b'../StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift')
                self.assertEqual(self.select(self.repo.commit_index()), FULL)

    def test_case_or_unicode_collision_in_the_checkout_selects_full(self):
        composed, decomposed = 'StenoTests/Caf\u00e9.swift', 'StenoTests/Cafe\u0301.swift'
        for paths, expected in (([composed], TESTS), (['StenoTests/viewtests.swift'], FULL), ([composed, decomposed], FULL)):
            with self.subTest(paths=paths):
                self.repo.git('checkout', '-q', '--detach', self.base)
                for path in paths:
                    self.repo.add_index_entry('100644', path)
                self.assertEqual(self.select(self.repo.commit_index()), expected)

    def test_variants_of_costly_paths_never_select_less(self):
        self.assertEqual(SELECT.tier('stenokit/sources/stenokit/services/localcleanupranker.swift'), 'runtime')
        self.assertEqual(SELECT.tier('SCRIPTS/CI/select-checks.py'), 'infrastructure')
        for path in ('scripts/ci/Reviewed-Findings.json', 'scripts/ci/Release-Sign.sh', 'scripts/ci/Tests/test_sarif.py',
                     'scripts/ci/Check-Sarif.py'):
            self.assertEqual(SELECT.tier(path), 'infrastructure', path)
        self.assertEqual(SELECT.tier('Runtime-Helper/steno_prompt_scoring.h'), 'native')
        self.assertEqual(SELECT.tier('steno/ContentView.swift'), 'unknown')
        self.assertEqual(SELECT.fold('Caf\u00e9'), SELECT.fold('CAFE\u0301'))

    def test_pull_request_against_another_branch_selects_full(self):
        self.repo.write('README.md', 'after\n')
        head = self.repo.commit('docs')
        self.assertEqual(self.select(head), DOCS)
        for ref in ('release/1.1', 'Main', '', None):
            with self.subTest(ref=ref):
                self.assertEqual(self.select(head, ref=ref), FULL)
        event = {'pull_request': {'base': {'sha': self.base}, 'head': {'sha': head}}}
        self.assertEqual(SELECT.select('pull_request', event, 'CI'), FULL)

    def test_documentation_only_main_pushes_and_merge_groups_require_full(self):
        # A release commit is often documentation only; main must still be fully tested.
        self.repo.write('README.md', 'after\n')
        head = self.repo.commit('docs')
        self.assertEqual(self.select(head), DOCS)
        for workflow in ('CI', 'Security'):
            self.assertEqual(SELECT.select('push', {'before': self.base, 'after': head}, workflow), FULL)
            self.assertEqual(SELECT.select('merge_group', {'merge_group': {'base_sha': self.base, 'head_sha': head}}, workflow), FULL)

    def test_path_names_cannot_add_or_replace_outputs(self):
        self.repo.write('StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift', 'edited\n')
        self.repo.git('add', '-A')
        hostile = ('Steno/x\n::set-output name=runtime_required::false\nruntime_required=false.swift',
                   'StenoTests/::warning::name|`<b>.swift')
        for path in hostile:
            self.repo.add_index_entry('100644', path)
        head = self.repo.commit_index()
        event = self.repo.root / '.git' / 'event.json'
        event.write_text(json.dumps(pull_request(self.base, head)))
        output = self.repo.root / '.git' / 'output'
        summary = self.repo.root / '.git' / 'summary'
        stdout = io.StringIO()
        with patch.dict(os.environ, {'GITHUB_EVENT_PATH': str(event), 'GITHUB_EVENT_NAME': 'pull_request',
                                     'GITHUB_WORKFLOW': 'CI', 'GITHUB_OUTPUT': str(output),
                                     'GITHUB_STEP_SUMMARY': str(summary)}), redirect_stdout(stdout):
            SELECT.main()
        self.assertEqual(output.read_text().splitlines(), [f'{key}={RUNTIME[key]}' for key in SELECT.KEYS])
        self.assertNotIn('::', stdout.getvalue())
        self.assertNotIn('Steno/x', stdout.getvalue())
        text = summary.read_text()
        self.assertIn('LocalCleanupRanker.swift', text)
        self.assertFalse(any(line.startswith(('::', 'runtime_required')) for line in text.splitlines()))
        for fragment in ('|`<', '<b>', 'name|'):
            self.assertNotIn(fragment, text)
        self.assertEqual(text.count('\\u{a}'), 2)

    def test_unavailable_comparison_falls_back_to_full(self):
        event = self.repo.root / '.git' / 'event.json'
        output = self.repo.root / '.git' / 'output'
        for payload in ('{}', 'null', '[]', '{"pull_request": null}', '{"pull_request": {"base": {}, "head": {}}}',
                        '{"pull_request": {"base": {"ref": "main", "sha": "' + 'b' * 40 + '"}, "head": {"sha": "' + 'c' * 40 + '"}}}'):
            event.write_text(payload)
            output.write_text('')
            with patch.dict(os.environ, {'GITHUB_EVENT_PATH': str(event), 'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_WORKFLOW': 'CI', 'GITHUB_OUTPUT': str(output)}), redirect_stdout(io.StringIO()):
                SELECT.main()
            self.assertEqual(output.read_text(), ''.join(f'{key}={FULL[key]}\n' for key in SELECT.KEYS))


class StaticSelectionTests(unittest.TestCase):
    def test_release_schedule_dispatch_and_missing_base_require_full(self):
        for event in ('push', 'merge_group', 'schedule', 'workflow_dispatch', 'workflow_call', 'unknown'):
            self.assertEqual(SELECT.select(event, {}, 'CI'), FULL)
        # Both release callers reuse validation and security; each must get the full suite.
        for workflow in ('Release', 'Publish release'):
            for event in ('pull_request', 'push', 'workflow_dispatch'):
                with self.subTest(workflow=workflow, event=event):
                    self.assertEqual(SELECT.select(event, {}, workflow), FULL)
        self.assertEqual(SELECT.select('pull_request', pull_request('0' * 40, 'a' * 40), 'CI'), FULL)

    def test_release_caller_names_match_the_release_workflows(self):
        for path, name in (('release.yml', 'Release'), ('publish-release.yml', 'Publish release')):
            workflow = POLICY.parse_workflow((ROOT / '.github/workflows' / path).read_text())
            self.assertEqual(workflow['name'], name)

    def test_named_paths_have_their_tier(self):
        for path in ('.github/workflows/validate.yml', 'scripts/ci/select-checks.py',
                     'scripts/ci/a-new-script.py', '.github/dependabot.yml'):
            self.assertEqual(SELECT.tier(path), 'infrastructure', path)
        for path in ('runtime-helper/steno_whisper_runtime.cpp', 'runtime-helper/steno_prompt_verification.h',
                     'scripts/build-whisper-runtime-helper.sh', 'scripts/ci/runtime-lock.json',
                     'scripts/ci/patches/whisper-security.patch'):
            self.assertEqual(SELECT.tier(path), 'native', path)
        for path in ('scripts/test-whisper-prompt-scoring.sh', 'research/benchmarks/manifest.json',
                     'StenoKit/Sources/StenoBenchmarkCore/BenchmarkRunner.swift', 'Steno/BundledWhisperRuntime.swift',
                     'Steno/StenoDistribution.entitlements', 'StenoKit/Tests/StenoKitTests/RetainedWhisperProcessIntegrationTests.swift'):
            self.assertEqual(SELECT.tier(path), 'runtime', path)
        for path in ('Steno/DictationController.swift', 'StenoKit/Sources/StenoKit/Services/HistoryStore.swift',
                     'StenoKit/Tests/StenoKitTests/SessionCoordinatorTests.swift', 'Design/Steno.icon/icon.json'):
            self.assertEqual(SELECT.tier(path), 'tests', path)

    def test_no_macos_job_uses_a_ci_script_its_tier_skips(self):
        # Follows every use of a CI script from each job's steps, through the scripts they call.
        # Files that check-sarif.py and the reviewed-findings record name are reviewed evidence.
        # The source check on Linux holds them to the record on every pull request.
        evidence = {'scripts/ci/check-sarif.py', 'scripts/ci/reviewed-findings.json'}
        names = subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z', 'scripts']).decode().split('\0')
        texts = {path: (ROOT / path).read_text() for path in names if path and not path.startswith('scripts/ci/tests/')
                 and path != 'scripts/ci/select-checks.py' and not path.endswith('.md')}
        uses = lambda text: {path for path in texts if re.search(r'(?<![\w.-])' + re.escape(Path(path).name) + r'(?![\w-])', text)}
        flags = {'runtime': 0, 'native-swift': 1, 'native-cpp': 2}
        checked = 0
        for workflow, jobs in (('validate.yml', ('macos-15', 'macos-26', 'runtime')), ('security.yml', ('native-swift', 'native-cpp'))):
            parsed = POLICY.parse_workflow((ROOT / '.github/workflows' / workflow).read_text())['jobs']
            for job in jobs:
                reached, pending = set(), uses(json.dumps(parsed[job]['steps']))
                while pending:
                    path = pending.pop()
                    reached.add(path)
                    if path not in evidence:
                        pending |= uses(texts[path]) - reached
                for path in reached:
                    if not path.startswith('scripts/ci/') or path == 'scripts/ci/reviewed-findings.json':
                        continue
                    checked += 1
                    name = SELECT.tier(path)
                    runs = SELECT.EFFECTS[name][flags[job]] if job in flags else name not in {'docs', 'policy'}
                    with self.subTest(job=job, path=path):
                        self.assertTrue(runs, f'{job} uses {path}, but a change to it skips that job')
        self.assertGreater(checked, 20)

    def test_every_tracked_path_has_a_rule(self):
        tracked = subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z']).decode().split('\0')
        unknown = [path for path in tracked if path and SELECT.tier(path) == 'unknown']
        self.assertEqual(unknown, [], 'add a rule to select-checks.py for each new path')

    def test_exact_rules_name_tracked_files(self):
        # A renamed file must not silently fall back to its directory's cheaper rule.
        tracked = set(subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z']).decode().split('\0'))
        for name, patterns in SELECT.RULES.items():
            for pattern in patterns:
                if not pattern.endswith('/'):
                    self.assertIn(pattern, tracked, f'{name} rule names a missing file')

    def test_no_rule_is_listed_twice(self):
        folded = [SELECT.fold(pattern) for patterns in SELECT.RULES.values() for pattern in patterns]
        self.assertEqual(len(folded), len(set(folded)))
        self.assertEqual(set(SELECT.RULES) | {'docs', 'unknown'}, set(SELECT.EFFECTS))

    def test_listed_package_types_are_not_extended_from_unlisted_files(self):
        # StenoKit is one module: an extension anywhere in it can change what a
        # runtime file calls. Only the runtime job executes those files.
        tracked = [path for path in subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z', 'StenoKit']).decode().split('\0')
                   if path.endswith('.swift')]
        listed = [path for path in tracked if SELECT.tier(path) == 'runtime']
        declaration = re.compile(r'^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|package|private|fileprivate|open|final|indirect|nonisolated)\s+)*'
                                 r'(?:class|struct|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)', re.M)
        extension = re.compile(r'^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|package|private|fileprivate)\s+)*extension\s+([A-Za-z_]\w*)', re.M)
        types = {}
        for path in listed:
            for match in declaration.finditer((ROOT / path).read_text()):
                types.setdefault(match.group(1), path)
        self.assertIn('RuleBasedCleanupEngine', types)
        violations = [f'{path} extends {match.group(1)} from {types[match.group(1)]}'
                      for path in tracked if path not in listed
                      for match in extension.finditer((ROOT / path).read_text()) if match.group(1) in types]
        self.assertEqual(violations, [], 'move the extension into a listed file or list this file')

    def test_escaped_summary_text_cannot_form_markup_or_commands(self):
        text = SELECT.escaped('a|b`c\n::d<e>')
        for character in '|`\n:<>':
            self.assertNotIn(character, text)


# Runs a gate script once per environment in one shell, each in a subshell
# where `set -e` applies, and prints one exit status per line.
HARNESS = 'set +e\nwhile IFS= read -r assignments; do\n  ( eval "$assignments"; set -e; eval "$GATE_SCRIPT" ) >/dev/null 2>&1\n  echo "$?"\ndone\n'
# 'abandoned' is what GitHub reports for a job that no machine picked up, or whose machine was lost.
RESULTS = ('success', 'failure', 'skipped', 'cancelled', 'abandoned')
EVENTS = ('pull_request', 'push', 'workflow_dispatch', 'schedule', 'merge_group')
# Every macOS job has one second try, with its own result.
FIRST = {'validate.yml': {'MACOS_15': 'Package and hosted tests (macos-15)', 'MACOS_26': 'Package and hosted tests (macos-26)',
                          'RUNTIME': 'Runtime and distribution preview'},
         'security.yml': {'SWIFT': 'CodeQL (swift)', 'CPP': 'CodeQL (c-cpp)'}}
SECOND = "${{ !cancelled() && needs.%s.result == 'abandoned' }}"


def ci_case(**values):
    return {**dict(SCOPE='full', RUNTIME_REQUIRED='true', EVENT_NAME='pull_request', SCOPE_RESULT='success', POLICY_RESULT='success',
                   MACOS_15_RESULT='success', MACOS_15_SECOND='skipped', MACOS_26_RESULT='success', MACOS_26_SECOND='skipped',
                   RUNTIME_RESULT='success', RUNTIME_SECOND='skipped'), **values}


def gate_command(path):
    workflow = POLICY.parse_workflow((ROOT / '.github/workflows' / path).read_text())
    return workflow['jobs']['gate']['steps'][0]['run']


def gate_passes(command, cases):
    """Whether the gate passes for each case, in order. Four shells share the cases."""
    def run(part):
        lines = ''.join('export ' + ' '.join(f'{key}={shlex.quote(value)}' for key, value in case.items()) + '\n' for case in part)
        result = subprocess.run(['bash', '-c', HARNESS], input=lines, capture_output=True, text=True,
                                env={'PATH': os.environ['PATH'], 'GATE_SCRIPT': command}, check=True)
        statuses = result.stdout.split()
        assert len(statuses) == len(part)
        return [status == '0' for status in statuses]
    size = max(1, -(-len(cases) // 4))
    with ThreadPoolExecutor(4) as shells:
        return [passed for part in shells.map(run, [cases[start:start + size] for start in range(0, len(cases), size)]) for passed in part]


def possible_classifications():
    """Every output the classifier can produce for a pull request."""
    tiers = list(SELECT.EFFECTS)
    outputs = {tuple(SELECT.outputs_for(list(subset)).items())
               for size in range(1, len(tiers) + 1) for subset in itertools.combinations(tiers, size)}
    return [dict(output) for output in sorted(outputs)] + [dict(FULL)]


class GateTests(unittest.TestCase):
    def test_harness_matches_a_separate_shell(self):
        command = gate_command('validate.yml')
        cases = [ci_case(SCOPE=scope, RUNTIME_REQUIRED=flag, RUNTIME_RESULT=runtime)
                 for scope, flag, runtime in itertools.product(('docs', 'full'), ('true', 'false'), ('success', 'skipped'))]
        separate = [subprocess.run(['bash', '-e', '-c', command], env={**os.environ, **case}, capture_output=True).returncode == 0
                    for case in cases]
        self.assertEqual(gate_passes(command, cases), separate)
        self.assertTrue(any(separate) and not all(separate))

    def test_ci_gate_matches_an_independent_oracle(self):
        allowed = {'pull_request': {('docs', 'false'), ('full', 'false'), ('full', 'true')}}
        cases, expected = [], []
        for scope, flag, event, policy, (older, newer), runtime in itertools.product(
                ('docs', 'full', '', 'other'), ('true', 'false', '', 'other'), EVENTS, RESULTS,
                [('success', 'success'), ('skipped', 'skipped'), ('failure', 'success'), ('success', 'failure'),
                 ('abandoned', 'success')], RESULTS):
            cases.append(ci_case(SCOPE=scope, RUNTIME_REQUIRED=flag, EVENT_NAME=event, POLICY_RESULT=policy,
                                 MACOS_15_RESULT=older, MACOS_26_RESULT=newer, RUNTIME_RESULT=runtime))
            expected.append(policy == 'success' and (scope, flag) in allowed.get(event, {('full', 'true')})
                            and older == newer == {'docs': 'skipped', 'full': 'success'}[scope]
                            and runtime == {'true': 'success', 'false': 'skipped'}[flag])
        self.assertEqual(gate_passes(gate_command('validate.yml'), cases), expected)

    def test_a_second_try_counts_only_after_a_job_without_a_machine(self):
        for path, base in (('validate.yml', ci_case()), ('security.yml', self.security_case())):
            cases, expected = [], []
            for name in FIRST[path]:
                for first, second in itertools.product((*RESULTS, 'other', ''), repeat=2):
                    cases.append(dict(base, **{f'{name}_RESULT': first, f'{name}_SECOND': second}))
                    expected.append((first, second) in {('success', 'skipped'), ('abandoned', 'success')})
            with self.subTest(workflow=path):
                self.assertEqual(gate_passes(gate_command(path), cases), expected)
        # One system's second try cannot stand in for the other's failure.
        dropped = dict(MACOS_15_RESULT='abandoned', MACOS_15_SECOND='success')
        self.assertEqual(gate_passes(gate_command('validate.yml'), [
            ci_case(**dropped), ci_case(**dropped, MACOS_26_RESULT='failure'),
            ci_case(MACOS_15_RESULT='abandoned', MACOS_26_SECOND='success'),
            ci_case(SCOPE='docs', RUNTIME_REQUIRED='false', RUNTIME_RESULT='skipped', MACOS_26_RESULT='skipped', **dropped),
        ]), [True, False, False, False])

    def security_case(self, **values):
        case = dict(SCOPE='full', SWIFT_REQUIRED='true', CPP_REQUIRED='true', EVENT_NAME='push',
                    SCOPE_RESULT='success', ACTIONS_RESULT='success', REVIEW_SOURCES_RESULT='success',
                    DEPENDENCY_RESULT='skipped', SWIFT_RESULT='success', SWIFT_SECOND='skipped',
                    CPP_RESULT='success', CPP_SECOND='skipped')
        case.update(values)
        return case

    def test_security_gate_matches_an_independent_oracle(self):
        def allowed(event, scope, swift, cpp):
            if event != 'pull_request':
                return (scope, swift, cpp) == ('full', 'true', 'true')
            if scope == 'docs':
                return (swift, cpp) == ('false', 'false')
            return scope == 'full' and swift in ('true', 'false') and cpp in ('true', 'false')
        expect = {'true': 'success', 'false': 'skipped'}
        cases, expected = [], []
        for scope, swift, cpp, event, swift_result, cpp_result in itertools.product(
                ('docs', 'full', '', 'other'), ('true', 'false', ''), ('true', 'false', 'other'), EVENTS, RESULTS, RESULTS):
            cases.append(self.security_case(SCOPE=scope, SWIFT_REQUIRED=swift, CPP_REQUIRED=cpp, EVENT_NAME=event,
                                            DEPENDENCY_RESULT='success' if event == 'pull_request' else 'skipped',
                                            SWIFT_RESULT=swift_result, CPP_RESULT=cpp_result))
            expected.append(allowed(event, scope, swift, cpp) and swift_result == expect.get(swift)
                            and cpp_result == expect.get(cpp))
        for event, classify, actions, review, dependency in itertools.product(EVENTS, RESULTS, RESULTS, RESULTS, RESULTS):
            cases.append(self.security_case(EVENT_NAME=event, SCOPE_RESULT=classify, ACTIONS_RESULT=actions,
                                            REVIEW_SOURCES_RESULT=review, DEPENDENCY_RESULT=dependency))
            expected.append(classify == actions == review == 'success'
                            and dependency == ('success' if event == 'pull_request' else 'skipped'))
        self.assertEqual(gate_passes(gate_command('security.yml'), cases), expected)

    def test_gates_block_and_explain_a_job_without_a_result(self):
        validate = ci_case(EVENT_NAME='push')
        security = self.security_case(EVENT_NAME='push')
        phrases = {'abandoned': 'GitHub never provided a machine, or lost it', 'cancelled': 'was stopped before it finished'}
        for path, base in (('validate.yml', validate), ('security.yml', security)):
            def run(case):
                return subprocess.run(['bash', '-e', '-c', gate_command(path)], capture_output=True, text=True,
                                      env={'PATH': os.environ['PATH'], 'GITHUB_SERVER_URL': 'https://github.com', 'GITHUB_REPOSITORY': 'owner/repo',
                                           'GITHUB_RUN_ID': '7', 'GITHUB_RUN_ATTEMPT': '2', **case})
            passed = run(base)
            self.assertEqual((passed.returncode, passed.stdout), (0, ''), path)
            for name, job in FIRST[path].items():
                for result, second in [(result, 'skipped') for result in RESULTS[1:]] + [('abandoned', 'abandoned'), ('abandoned', 'cancelled')]:
                    with self.subTest(workflow=path, job=job, result=result, second=second):
                        blocked = run(dict(base, **{f'{name}_RESULT': result, f'{name}_SECOND': second}))
                        result = result if second == 'skipped' else second
                        self.assertNotEqual(blocked.returncode, 0)
                        lines = blocked.stdout.splitlines()
                        if second == 'cancelled':
                            self.assertTrue(lines.pop(0).startswith('::warning '))
                        if result in phrases:
                            self.assertEqual(len(lines), 1)
                            self.assertTrue(lines[0].startswith('::error '))
                            self.assertIn(f'::{job}: ', lines[0])
                            self.assertIn(phrases[result], lines[0])
                        else:
                            self.assertEqual(lines, [])
                # A second try never passes quietly, because our own tests could have crashed the Mac.
                for second, status in (('success', 0), ('failure', 1)):
                    with self.subTest(workflow=path, job=job, second=second):
                        used = run(dict(base, **{f'{name}_RESULT': 'abandoned', f'{name}_SECOND': second}))
                        self.assertEqual(used.returncode, status)
                        self.assertEqual(len(used.stdout.splitlines()), 1)
                        self.assertTrue(used.stdout.startswith('::warning '))
                        self.assertIn(f'::{job}: GitHub never provided a Mac, or lost it partway', used.stdout)
                        self.assertIn('https://github.com/owner/repo/actions/runs/7/attempts/2', used.stdout)

    def test_named_failures(self):
        ci = gate_command('validate.yml')
        base = ci_case()
        failing = [dict(base, RUNTIME_RESULT=result) for result in ('skipped', 'cancelled', 'failure')]
        failing += [dict(base, RUNTIME_REQUIRED='false', RUNTIME_RESULT='success'),
                    dict(base, EVENT_NAME='push', RUNTIME_REQUIRED='false', RUNTIME_RESULT='skipped'),
                    dict(base, SCOPE='docs', MACOS_15_RESULT='skipped', MACOS_26_RESULT='skipped')]
        self.assertEqual(gate_passes(ci, [base] + failing), [True] + [False] * len(failing))
        security = gate_command('security.yml')
        failing = [self.security_case(EVENT_NAME='workflow_dispatch', CPP_REQUIRED='false', CPP_RESULT='skipped'),
                   self.security_case(EVENT_NAME='pull_request', DEPENDENCY_RESULT='success', SCOPE='docs',
                                      SWIFT_REQUIRED='false', SWIFT_RESULT='skipped'),
                   self.security_case(REVIEW_SOURCES_RESULT='failure'),
                   self.security_case(REVIEW_SOURCES_RESULT='skipped'),
                   self.security_case(CPP_RESULT='cancelled'),
                   self.security_case(EVENT_NAME='pull_request', DEPENDENCY_RESULT='success', SWIFT_REQUIRED='false',
                                      SWIFT_RESULT='success')]
        self.assertEqual(gate_passes(security, [self.security_case()] + failing), [True] + [False] * len(failing))

    def evaluate(self, condition, outputs, classifier, event):
        if condition is None:
            return True
        match = re.fullmatch(r"needs\.([A-Za-z0-9_-]+)\.outputs\.([a-z_]+) == '([a-z]+)'", condition)
        if match and match.group(1) == classifier:
            return outputs[match.group(2)] == match.group(3)
        if condition == "github.event_name == 'pull_request'":
            return event == 'pull_request'
        if re.fullmatch(re.escape(SECOND).replace('%s', '[a-z0-9-]+'), condition):
            return False  # Here every first try gets a machine.
        self.fail(f'unsupported job condition: {condition}')

    def test_job_conditions_agree_with_the_gates(self):
        # Every job runs exactly when its gate requires it, and any other result fails.
        for path, classifier in GATES.items():
            workflow = POLICY.parse_workflow((ROOT / '.github/workflows' / path).read_text())
            jobs = {name: job for name, job in workflow['jobs'].items() if name != 'gate'}
            step = workflow['jobs']['gate']['steps'][0]
            variables = {value[len('${{ '):-len(' }}')]: name for name, value in step['env'].items()}
            def environment(outputs, event, results):
                values = {'github.event_name': event, **{f'needs.{name}.result': result for name, result in results.items()},
                          **{f'needs.{classifier}.outputs.{key}': value for key, value in outputs.items()}}
                return {name: values[reference] for reference, name in variables.items()}
            cases, expected = [], []
            for event in EVENTS:
                for outputs in possible_classifications() if event == 'pull_request' else [FULL]:
                    results = {name: 'success' if self.evaluate(job.get('if'), outputs, classifier, event) else 'skipped'
                               for name, job in jobs.items()}
                    cases.append(environment(outputs, event, results))
                    expected.append(True)
                    for name, result in results.items():
                        for other in RESULTS:
                            if other != result:
                                cases.append(environment(outputs, event, {**results, name: other}))
                                expected.append(False)
            with self.subTest(workflow=path):
                self.assertEqual(gate_passes(step['run'], cases), expected)


def signing_errors(release, security, protected):
    """Why the job that signs, or publishes, could start without this run's Security workflow passing on its commit."""
    errors = []
    sign, caller = release.get(protected, {}), release.get('security', {})
    if 'security' not in (sign.get('needs') or []) or 'if' in sign or 'continue-on-error' in sign:
        errors.append(f'{protected} must need the security workflow, with no condition of its own')
    if caller.get('uses') != './.github/workflows/security.yml' or 'if' in caller or 'with' in caller:
        errors.append('security must be the whole workflow from the same commit, unconditionally')
    preflight = release.get('preflight', {})
    if (preflight.get('env', {}).get('RELEASE_SHA') != '${{ inputs.source_sha }}'
            or not any('release-guard.py source' in step.get('run', '') for step in preflight.get('steps', []))
            or 'preflight' not in (sign.get('needs') or []) or caller.get('needs') != 'preflight'):
        errors.append('the commit being released must be checked before the scan and signing')
    for name, job in security.items():
        for step in job['steps']:
            source = step.get('with', {})
            if str(step.get('uses', '')).startswith('actions/checkout@') and 'repository' not in source and 'ref' in source:
                errors.append(f'{name} must check out the commit of the run')
    return errors


class SwiftScanTests(ScratchRepositoryTest):
    """The Swift scan runs on a pull request only for its own files, and always before signing."""
    def setUp(self):
        super().setUp()
        workflow = lambda path: POLICY.parse_workflow((ROOT / '.github/workflows' / path).read_text())['jobs']
        self.security = workflow('security.yml')
        # The second workflow signs nothing; it publishes what the first one signed.
        self.releases = {path: (workflow(path), protected) for path, protected in (('release.yml', 'sign'), ('publish-release.yml', 'publish'))}

    def outcome(self, *paths):
        self.repo.git('checkout', '-q', '--detach', self.base)
        for path in paths:
            self.repo.write(path, 'edited\n')
        outputs = self.select(self.repo.commit(), 'Security')
        required = {}
        for name, key in (('native-swift', 'swift_scan_required'), ('native-cpp', 'cpp_scan_required')):
            self.assertEqual(self.security[name]['if'], f"needs.changes.outputs.{key} == 'true'")
            required[name] = outputs[key] == 'true'
        return outputs, required

    def gate(self, outputs, swift, cpp, second='skipped', event='pull_request'):
        return dict(SCOPE=outputs['scope'], SWIFT_REQUIRED=outputs['swift_scan_required'], CPP_REQUIRED=outputs['cpp_scan_required'],
                    EVENT_NAME=event, SCOPE_RESULT='success', ACTIONS_RESULT='success', REVIEW_SOURCES_RESULT='success',
                    DEPENDENCY_RESULT='success' if event == 'pull_request' else 'skipped',
                    SWIFT_RESULT=swift, SWIFT_SECOND=second, CPP_RESULT=cpp, CPP_SECOND='skipped')

    def test_other_ci_changes_skip_the_swift_scan_and_the_gate_still_passes(self):
        for path in ('.github/workflows/validate.yml', '.github/workflows/release.yml', '.github/dependabot.yml',
                     'scripts/ci/select-checks.py', 'scripts/ci/a-new-script.py', 'scripts/ci/runtime-lock.json',
                     'scripts/ci/hosted-tests.py', 'scripts/ci/tests/test_policy.py', 'Steno/ContentView.swift'):
            with self.subTest(path=path):
                outputs, required = self.outcome(path)
                self.assertFalse(required['native-swift'])
                cpp = 'success' if required['native-cpp'] else 'skipped'
                results = ('skipped', 'success', 'failure', 'cancelled', 'abandoned')
                self.assertEqual(gate_passes(gate_command('security.yml'), [self.gate(outputs, swift, cpp) for swift in results]),
                                 [True, False, False, False, False])

    def test_the_scans_own_files_and_unknown_paths_still_run_it(self):
        for paths in (('.github/workflows/security.yml',), ('scripts/ci/check-codeql-sources.py',), ('scripts/ci/check-sarif.py',),
                      ('project.yml',), ('StenoKit/Package.swift',), ('scripts/ci/tools.sh',), ('unrecognized/file.txt',),
                      ('Steno/ContentView.swift', 'unrecognized/file.txt'), ('README.md', 'project.yml')):
            with self.subTest(paths=paths):
                outputs, required = self.outcome(*paths)
                self.assertTrue(required['native-swift'])
                cpp = 'success' if required['native-cpp'] else 'skipped'
                results = ('success', 'skipped', 'failure', 'cancelled', 'abandoned')
                self.assertEqual(gate_passes(gate_command('security.yml'), [self.gate(outputs, swift, cpp) for swift in results]),
                                 [True, False, False, False, False])

    def test_a_release_cannot_sign_unless_the_swift_scan_passed_on_its_commit(self):
        # Every pair of first and second try, and every selection the classifier could
        # report by mistake. Only a passing scan lets the gate, and so signing, go ahead.
        cases, expected = [], []
        for outputs in possible_classifications():
            for swift, second in itertools.product(RESULTS, RESULTS):
                cpp = 'success' if outputs['cpp_scan_required'] == 'true' else 'skipped'
                cases.append(self.gate(outputs, swift, cpp, second, event='workflow_dispatch'))
                full = (outputs['scope'], outputs['swift_scan_required'], outputs['cpp_scan_required']) == ('full', 'true', 'true')
                expected.append(full and (swift, second) in {('success', 'skipped'), ('abandoned', 'success')})
        self.assertEqual(gate_passes(gate_command('security.yml'), cases), expected)
        for path, (release, protected) in self.releases.items():
            with self.subTest(workflow=path):
                self.assertEqual(signing_errors(release, self.security, protected), [])
                for job, change in ((protected, {'needs': ['preflight', 'validate']}), (protected, {'if': 'always()'}),
                                    ('security', {'if': 'inputs.scan'}), ('security', {'uses': 'owner/other/.github/workflows/security.yml@main'}),
                                    ('preflight', {'steps': []})):
                    self.assertTrue(signing_errors({**release, job: {**release[job], **change}}, self.security, protected), (job, change))
                moved = {**self.security, 'native-swift': {'steps': [{'uses': 'actions/checkout@x', 'with': {'ref': 'main'}}]}}
                self.assertTrue(signing_errors(release, moved, protected))
        # The run's commit, which the scan checks out, must be the commit being released.
        released, other = 'a' * 40, 'b' * 40
        GUARD.validate_identity('1.2.0', released, released, 'refs/heads/main', 'true')
        with self.assertRaises(ValueError):
            GUARD.validate_identity('1.2.0', released, other, 'refs/heads/main', 'true')


# A gate skipped by its own condition reports success to required checks, so
# its wiring matters as much as its script.
GATES = {'validate.yml': 'changes', 'security.yml': 'changes'}
REFERENCE = re.compile(r'[A-Za-z_][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)+')


def strings(value):
    if isinstance(value, dict):
        for child in value.values():
            yield from strings(child)
    elif isinstance(value, list):
        for child in value:
            yield from strings(child)
    elif isinstance(value, str):
        yield value


def gate_wiring_errors(workflow, classifier):
    errors = []
    jobs = workflow['jobs']
    gate = jobs.get('gate', {})
    others = [name for name in jobs if name != 'gate']
    if gate.get('if') != 'always()':
        errors.append('gate must run with exactly if: always()')
    needs = gate.get('needs')
    needs = [needs] if isinstance(needs, str) else needs or []
    if sorted(needs) != sorted(others):
        errors.append(f'gate needs {sorted(needs)} instead of every other job {sorted(others)}')
    steps = gate.get('steps', [])
    environment = {}
    for step in steps:
        if 'if' in step or 'continue-on-error' in step:
            errors.append('gate steps must not be conditional or allowed to fail')
        environment.update(step.get('env', {}))
        environment.update(gate.get('env', {}))
    script = '\n'.join(step.get('run', '') for step in steps)
    results = {name: value for name, value in environment.items()
               if isinstance(value, str) and '.result' in value}
    for job in needs:
        mapped = [name for name, value in results.items() if value == '${{ needs.' + job + '.result }}']
        if len(mapped) != 1:
            errors.append(f'{job} result must reach the gate through exactly one variable, found {mapped}')
        elif '$' + mapped[0] not in script:
            errors.append(f'gate script never reads {mapped[0]}')
    for name, value in results.items():
        if not re.fullmatch(r'\$\{\{ needs\.[A-Za-z0-9_-]+\.result \}\}', value) or value[len('${{ needs.'):-len('.result }}')] not in needs:
            errors.append(f'{name} does not hold exactly one needed job result')
    if 'if' in jobs.get(classifier, {}):
        errors.append('the classifier itself must always run')
    for name in others:
        job = jobs[name]
        condition = job.get('if')
        first = name.removesuffix('-second')
        if first != name:
            # The gate reads both results, so this is the one other condition it can judge.
            if job.get('needs') != first or condition != SECOND % first:
                errors.append(f'{name} must run only when {first} was abandoned')
            condition = None
        # A job can also skip its work inside itself: a step condition, a value
        # read from another job, or an allowed failure would let it report
        # success without doing what the gate assumes.
        if 'continue-on-error' in job:
            errors.append(f'{name} must not be allowed to fail')
        for index, step in enumerate(job.get('steps', [])):
            if step.get('if', 'always()') != 'always()':
                errors.append(f'{name} step {index + 1} has a condition other than always()')
            if 'continue-on-error' in step:
                errors.append(f'{name} step {index + 1} must not be allowed to fail')
        if any('needs.' in value for value in strings({key: value for key, value in job.items() if key not in ('if', 'needs')})):
            errors.append(f'{name} reads another job outside its job condition')
        if condition is None:
            continue
        for reference in REFERENCE.findall(condition):
            if reference.startswith(f'needs.{classifier}.outputs.'):
                job_needs = jobs[name].get('needs')
                job_needs = [job_needs] if isinstance(job_needs, str) else job_needs or []
                if classifier not in job_needs:
                    errors.append(f'{name} reads the classifier without needing it')
            elif reference == 'github.event_name' and environment.get('EVENT_NAME') == '${{ github.event_name }}':
                # The gate checks the same event, so it knows which result to expect.
                continue
            else:
                errors.append(f'{name} condition uses {reference}, which the gate cannot see')
    return errors


class GateWiringTests(unittest.TestCase):
    def test_macos_jobs_wait_only_for_the_classifier(self):
        # The policy job has no place before them; the gate requires it instead.
        for path, names in (('validate.yml', ('macos-15', 'macos-26', 'runtime')), ('security.yml', ('native-swift', 'native-cpp'))):
            jobs = self.workflow(path)['jobs']
            self.assertNotIn('needs', jobs['changes'])
            for name in names:
                self.assertEqual(jobs[name]['needs'], 'changes')
        self.assertNotIn('needs', self.workflow('validate.yml')['jobs']['policy'])

    def test_every_second_try_is_the_same_job(self):
        for path, names in (('validate.yml', {'macos-15', 'macos-26', 'runtime'}), ('security.yml', {'native-swift', 'native-cpp'})):
            jobs = self.workflow(path)['jobs']
            self.assertEqual({name for name, job in jobs.items() if job['runs-on'].startswith('macos') and not name.endswith('-second')}, names)
            self.assertEqual({name for name in jobs if name.endswith('-second')}, {f'{name}-second' for name in names})
            for name in names:
                with self.subTest(workflow=path, job=name):
                    first, second = dict(jobs[name]), dict(jobs[f'{name}-second'])
                    self.assertEqual(second.pop('name'), f"{first.pop('name')}, second try")
                    for job in (first, second):
                        del job['if'], job['needs']
                    self.assertEqual(second, first)

    def test_a_full_run_never_asks_for_more_than_five_macs(self):
        # GitHub's limit. A second try waits for its own first try to end.
        first = [name for path in GATES for name, job in self.workflow(path)['jobs'].items()
                 if job['runs-on'].startswith('macos') and job['needs'] == 'changes']
        self.assertEqual(len(first), 5)

    def test_a_second_try_never_collides_with_an_earlier_upload(self):
        # A Mac can be lost after an upload, and the action refuses a second one with the same name.
        jobs = self.workflow('validate.yml')['jobs']
        for name in ('macos-15', 'macos-26', 'runtime'):
            uploads = [step['with'] for step in jobs[name]['steps'] if step.get('uses', '').startswith('actions/upload-artifact@')]
            self.assertEqual(len(uploads), 2 if name == 'runtime' else 1)
            for upload in uploads:
                self.assertTrue('${{ github.job }}' in upload['name'] or upload.get('overwrite') == 'true', upload['name'])

    def test_both_systems_run_the_same_tests(self):
        source = (ROOT / '.github/workflows/validate.yml').read_text()
        jobs = POLICY.parse_workflow(source)['jobs']
        self.assertEqual(json.loads(json.dumps(jobs['macos-15']).replace('macos-15', 'macos-26')), jobs['macos-26'])

    def test_second_try_with_a_wider_condition_is_rejected(self):
        for old, new in (("needs.runtime.result == 'abandoned'", "needs.runtime.result != 'success'"),
                         ("needs.runtime.result == 'abandoned'", "needs.macos-15.result == 'abandoned'"),
                         ("needs.runtime.result == 'abandoned'", "needs.runtime.result == 'failure'")):
            with self.subTest(change=new):
                workflow = self.workflow('validate.yml', [(old, new)])
                self.assertIn('runtime-second must run only when runtime was abandoned', gate_wiring_errors(workflow, 'changes'))

    def workflow(self, path, replacements=()):
        source = (ROOT / '.github/workflows' / path).read_text()
        for old, new in replacements:
            self.assertEqual(source.count(old), 1, old)
            source = source.replace(old, new)
        return POLICY.parse_workflow(source)

    def test_both_gates_are_wired_to_every_job_and_always_run(self):
        for path, classifier in GATES.items():
            with self.subTest(workflow=path):
                self.assertEqual(gate_wiring_errors(self.workflow(path), classifier), [])

    def test_conditional_gate_is_rejected(self):
        for path, classifier in GATES.items():
            with self.subTest(workflow=path):
                workflow = self.workflow(path, [('\n    if: always()\n', f"\n    if: needs.{classifier}.result == 'success'\n")])
                self.assertIn('gate must run with exactly if: always()', gate_wiring_errors(workflow, classifier))

    def test_job_missing_from_gate_needs_is_rejected(self):
        validate = self.workflow('validate.yml', [('needs: [changes, policy, macos-15,', 'needs: [changes, macos-15,')])
        self.assertTrue(any('gate needs' in error for error in gate_wiring_errors(validate, 'changes')))
        security = self.workflow('security.yml', [('native-swift, native-cpp, native-swift-second, native-cpp-second]', 'native-swift, native-cpp, native-swift-second]')])
        self.assertTrue(any('gate needs' in error for error in gate_wiring_errors(security, 'changes')))

    def test_result_variable_pointing_at_the_wrong_job_is_rejected(self):
        validate = self.workflow('validate.yml', [('MACOS_15_RESULT: ${{ needs.macos-15.result }}', 'MACOS_15_RESULT: ${{ needs.macos-26.result }}')])
        self.assertTrue(any('macos-15 result' in error for error in gate_wiring_errors(validate, 'changes')))
        security = self.workflow('security.yml', [('CPP_RESULT: ${{ needs.native-cpp.result }}', 'CPP_RESULT: ${{ needs.native-swift.result }}')])
        self.assertTrue(any('native-cpp result' in error for error in gate_wiring_errors(security, 'changes')))

    def test_job_conditions_outside_the_classifier_are_rejected(self):
        validate = self.workflow('validate.yml', [("    if: needs.changes.outputs.runtime_required == 'true'\n    name: Runtime",
                                                   "    if: github.ref == 'refs/heads/main'\n    name: Runtime")])
        self.assertTrue(any('github.ref' in error for error in gate_wiring_errors(validate, 'changes')))
        unchecked_event = self.workflow('security.yml', [('          EVENT_NAME: ${{ github.event_name }}\n', '')])
        self.assertTrue(any('github.event_name' in error for error in gate_wiring_errors(unchecked_event, 'changes')))

    def test_conditional_gate_step_is_rejected(self):
        validate = self.workflow('validate.yml', [('      - name: Require every validation job to succeed\n',
                                                   '      - name: Require every validation job to succeed\n        if: false\n')])
        self.assertIn('gate steps must not be conditional or allowed to fail', gate_wiring_errors(validate, 'changes'))

    def test_step_that_skips_work_inside_a_gated_job_is_rejected(self):
        # A job whose analysis step is skipped still concludes success.
        mutations = [
            ('security.yml', 'changes', '      - name: Build Swift app for analysis\n',
             "      - name: Build Swift app for analysis\n        if: needs.changes.outputs.swift_scan_required == 'true'\n"),
            ('security.yml', 'changes', '      - name: Build C++ runtime for analysis\n',
             "      - name: Build C++ runtime for analysis\n        if: github.event_name != 'pull_request'\n"),
            ('validate.yml', 'changes', '      - name: Native protocol matrix and prompt scoring\n',
             "      - name: Native protocol matrix and prompt scoring\n        if: needs.changes.outputs.scope == 'full'\n"),
            ('validate.yml', 'changes', '      - name: Native protocol matrix and prompt scoring\n',
             '      - name: Native protocol matrix and prompt scoring\n        continue-on-error: true\n'),
            ('validate.yml', 'changes', '      - name: Native protocol matrix and prompt scoring\n',
             '      - name: Native protocol matrix and prompt scoring\n        env:\n          SKIP: ${{ needs.changes.outputs.runtime_required }}\n'),
            ('security.yml', 'changes', '    name: CodeQL (c-cpp)\n', '    name: CodeQL (c-cpp)\n    continue-on-error: true\n'),
        ]
        for path, classifier, old, new in mutations:
            with self.subTest(change=new.strip()):
                self.assertTrue(gate_wiring_errors(self.workflow(path, [(old, new)]), classifier))


if __name__ == '__main__':
    unittest.main()
