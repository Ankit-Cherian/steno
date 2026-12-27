"""A change can never look cheaper to check than it is."""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / 'scripts/ci/change-scope.py'
SPEC = importlib.util.spec_from_file_location('change_scope', SCRIPT)
SCOPE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SCOPE)
RANKER = 'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift'


def tracked(*paths):
    return [path for path in subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z', '--', *paths]).decode().split('\0') if path]


class RepositoryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        original = Path.cwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, original)
        self.git('init', '-q')
        for path in ('README.md', 'Steno/ContentView.swift', 'StenoTests/ViewTests.swift', RANKER, 'program.py'):
            self.write(path)
        self.base = self.commit()

    def git(self, *arguments, input=None):
        return subprocess.check_output(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false',
                                        '-c', 'core.hooksPath=/dev/null', *arguments], input=input).decode().strip()

    def write(self, path, text='content\n'):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(text)

    def commit(self, add=True):
        if add:
            self.git('add', '-A')
        self.git('commit', '-qm', 'Change')
        return self.git('rev-parse', 'HEAD')

    def index_entry(self, mode, path, content=b'content\n'):
        # Builds entries that the Mac's case-insensitive disk cannot hold.
        sha = '1' * 40 if mode == '160000' else self.git('hash-object', '-w', '--stdin', input=content)
        self.git('update-index', '-z', '--add', '--index-info', input=f'{mode} {sha}\t{path}\0'.encode())

    def scope(self, head='HEAD', base=None):
        return SCOPE.classify(base or self.base, head)[0]

    def test_the_most_demanding_path_decides(self):
        for paths, expected in ((['README.md'], 'documents'), (['README.md', 'Steno/ContentView.swift'], 'app'),
                                (['README.md', 'Steno/ContentView.swift', RANKER], 'engine'), (['new-kind-of-file.toml'], 'engine')):
            with self.subTest(paths=paths):
                self.git('checkout', '-q', '--detach', self.base)
                for path in paths:
                    self.write(path, 'edited\n')
                self.assertEqual(self.scope(None), expected, 'files on disk')
                self.commit()
                self.assertEqual(self.scope(), expected, 'commit')
                self.assertEqual(self.scope(None), expected, 'committed files on disk')

    def test_a_rename_counts_under_both_names(self):
        self.git('mv', 'program.py', 'CONTRIBUTING.md')
        head = self.commit()
        self.assertEqual(self.scope(), 'engine')
        self.git('mv', 'StenoTests/ViewTests.swift', 'StenoKit/Sources/StenoKit/Services/CommonEnglishWords.swift')
        self.commit()
        self.assertEqual(self.scope(base=head), 'engine')

    def test_a_deleted_engine_file_counts(self):
        (self.root / RANKER).unlink()
        self.assertEqual(self.scope(None), 'engine')
        self.commit()
        self.assertEqual(self.scope(), 'engine')

    def test_a_link_or_submodule_needs_everything(self):
        for mode, path in (('120000', 'Steno/Link.swift'), ('160000', 'StenoTests/Vendor')):
            with self.subTest(mode=mode):
                self.git('checkout', '-q', '--detach', self.base)
                self.index_entry(mode, path, b'../elsewhere')
                self.commit(add=False)
                self.assertEqual(self.scope(), 'engine')
        self.git('checkout', '-q', '-f', '--detach', self.base)
        (self.root / 'docs').mkdir()
        (self.root / 'docs/page.md').symlink_to('../program.py')
        self.assertEqual(self.scope(None), 'engine')

    def test_names_that_differ_only_in_case_need_everything(self):
        composed, decomposed = 'StenoTests/Caf\u00e9.swift', 'StenoTests/Cafe\u0301.swift'
        for paths, expected in (([composed], 'app'), (['StenoTests/viewtests.swift'], 'engine'), ([composed, decomposed], 'engine')):
            with self.subTest(paths=paths):
                self.git('checkout', '-q', '-f', '--detach', self.base)
                for path in paths:
                    self.index_entry('100644', path)
                self.commit(add=False)
                self.assertEqual(self.scope(), expected)

    def test_an_unreadable_comparison_needs_everything(self):
        for base in ('0' * 40, 'no-such-branch', ''):
            result = subprocess.run([sys.executable, str(SCRIPT), '--base', base], capture_output=True, text=True)
            self.assertEqual((result.returncode, result.stdout), (0, 'engine\n'))

    def test_a_path_cannot_add_output(self):
        self.write('new\nfile.txt')
        self.commit()
        result = subprocess.run([sys.executable, str(SCRIPT), '--base', self.base, '--head', 'HEAD'], capture_output=True, text=True)
        self.assertEqual(result.stdout, 'engine\n')
        self.assertIn('new\\nfile.txt', result.stderr)


class RuleTests(unittest.TestCase):
    def test_named_paths_have_their_scope(self):
        for scope, paths in {
            'engine': ('scripts/check.sh', '.github/workflows/validate.yml', 'scripts/ci/a-new-script.py', '.github/dependabot.yml', 'LICENSE', 'project.yml',
                       'runtime-helper/steno_whisper_runtime.cpp', 'scripts/ci/runtime-lock.json', 'scripts/ci/patches/whisper-security.patch',
                       'scripts/ci/reviewed-findings.json', 'research/benchmarks/manifest.json', 'Steno/BundledWhisperRuntime.swift',
                       # It chooses, replaces and drops final text. And a new file might.
                       'StenoKit/Sources/StenoKit/Services/SessionCoordinator.swift', 'StenoKit/Sources/StenoKit/Services/NewHelper.swift',
                       'StenoKit/Sources/StenoKit/NewFolder/Helper.swift', 'StenoKit/Sources/StenoKit/Services/PersonalLexiconService.swift', 'StenoKit/Sources/StenoKit/Services/historystore.swift'),
            'app': ('Steno/DictationController.swift', 'StenoKit/Sources/StenoKit/Services/HistoryStore.swift',
                    'StenoKit/Tests/StenoKitTests/SessionCoordinatorTests.swift', 'Design/Steno.icon/icon.json', 'scripts/ci/hosted-tests.py'),
            'documents': ('README.md', 'docs/release/1.0-checklist.md', 'docs/images/app.png', '.github/CODEOWNERS'),
            None: ('new-file.md', 'docs/conf.py', 'docs/../scripts/test.md', 'steno/ContentView.swift'),
        }.items():
            for path in paths:
                with self.subTest(path=path):
                    self.assertEqual(SCOPE.scope_of(path), scope)

    def test_a_variant_of_an_engine_path_is_an_engine_path(self):
        for path in (RANKER.lower(), 'SCRIPTS/CI/runtime-lock.json', 'scripts/ci/Check-Sarif.py', 'scripts/ci/Tests/test_sarif.py',
                     'Runtime-Helper/steno_prompt_scoring.h'):
            self.assertEqual(SCOPE.scope_of(path), 'engine', path)

    def test_every_tracked_path_has_a_rule(self):
        self.assertEqual([path for path in tracked() if SCOPE.scope_of(path) is None], [], 'add a rule to change-scope.py for each new path')

    def test_exact_rules_name_real_files(self):
        # A renamed file must not silently fall back to its directory's cheaper rule.
        exact = [pattern for patterns in SCOPE.RULES.values() for pattern in patterns if not pattern.endswith('/')]
        self.assertEqual([path for path in exact if not (ROOT / path).is_file()], [])

    def test_no_rule_is_listed_twice(self):
        folded = [SCOPE.fold(pattern) for patterns in SCOPE.RULES.values() for pattern in patterns]
        self.assertEqual(len(folded), len(set(folded)))

    def test_engine_types_are_not_extended_from_other_files(self):
        # StenoKit is one module: an extension anywhere in it can change what an
        # engine file calls, and only the engine scope runs those files for real.
        sources = [path for path in tracked('StenoKit') if path.endswith('.swift') and not path.startswith('StenoKit/Tests/')]
        listed = [path for path in sources if SCOPE.scope_of(path) == 'engine']
        attributes = r'^(?:@\w+(?:\([^)]*\))?\s+)*'
        declaration = re.compile(attributes + r'(?:(?:public|internal|package|private|fileprivate|open|final|indirect|nonisolated)\s+)*'
                                 r'(?:class|struct|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)', re.M)
        extension = re.compile(attributes + r'(?:(?:public|internal|package|private|fileprivate)\s+)*extension\s+([A-Za-z_]\w*)', re.M)
        types = {}
        for path in listed:
            for match in declaration.finditer((ROOT / path).read_text()):
                types.setdefault(match[1], path)
        self.assertIn('RuleBasedCleanupEngine', types)
        self.assertEqual([f'{path} extends {match[1]} from {types[match[1]]}' for path in sources if path not in listed
                          for match in extension.finditer((ROOT / path).read_text()) if match[1] in types],
                         [], 'move the extension into a listed file or list this file')


if __name__ == '__main__':
    unittest.main()
