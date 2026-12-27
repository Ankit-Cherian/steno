"""The local check must compile with the compiler that GitHub uses, or say that it could not."""
import importlib.util
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('older_xcode', ROOT / 'scripts/ci/older-xcode.py')
OLDER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(OLDER)


class OlderXcodeTests(unittest.TestCase):
    def test_the_check_uses_the_xcode_that_github_uses(self):
        found = [(path.name, version) for path in sorted((ROOT / '.github/workflows').glob('*.yml'))
                 for version in re.findall(r'/Applications/Xcode_?([^/\s]*)\.app', path.read_text())]
        self.assertGreater(len(found), 4)
        self.assertEqual({version for _, version in found}, {OLDER.XCODE}, found)

    def tools(self, folder, version, sdk=OLDER.SDK):
        tools = Path(folder)
        (tools / 'usr/bin').mkdir(parents=True)
        (tools / f'SDKs/MacOSX{sdk}.sdk').mkdir(parents=True)
        compiler = tools / 'usr/bin/swiftc'
        compiler.write_text(f'#!/bin/sh\necho "Apple Swift version {version} (swiftlang-1)"\n')
        compiler.chmod(0o755)
        return tools

    def test_only_the_same_compiler_and_sdk_count(self):
        for version, sdk, problem in (('6.2.4', OLDER.SDK, None), ('6.2.3', OLDER.SDK, None), ('6.4.2', OLDER.SDK, 'have Swift 6.4.2'),
                                      ('6.2.4.1', OLDER.SDK, 'have Swift'), ('6.2.4', '27.2', 'no macOS')):
            with self.subTest(version=version, sdk=sdk), tempfile.TemporaryDirectory() as folder:
                found = OLDER.tools_problem(self.tools(folder, version, sdk))
                if problem:
                    self.assertIn(problem, found)
                else:
                    self.assertIsNone(found)
        self.assertIn('no Command Line Tools', OLDER.tools_problem(Path('/nowhere')))

    def test_an_entry_is_written_out(self):
        source = 'extension EnvironmentValues {\n    @Entry var a: Int?\n    @Entry var b = false\n    @Entry var c: Theme = .resolve(x: 1)\n}\n'
        result = OLDER.written_out(source)
        self.assertNotIn('@Entry', result)
        for part in ('defaultValue: Int? { nil }', 'defaultValue: Bool { false }', 'defaultValue: Theme { .resolve(x: 1) }', 'var c: Theme { get {'):
            self.assertIn(part, result)
        for comment in ('// About @Entry var\n', '    // @Entry var count = 0\n', '/// Like @Entry var theme: Theme\n'):
            self.assertEqual(OLDER.written_out(comment), comment)

    def test_an_entry_that_cannot_be_read_stops_the_check(self):
        for source in ('@Entry var a = Theme()\n', '@Entry var a: Theme\n', '@Entry public var a: Int?\n'):
            with self.subTest(source=source), self.assertRaises(ValueError):
                OLDER.written_out(source)

    def test_the_app_and_its_tests_are_grouped_as_in_the_project(self):
        with tempfile.TemporaryDirectory() as folder:
            app, tests = OLDER.copy_sources(ROOT, Path(folder))
        self.assertIn('Steno/StenoApp.swift', app)
        self.assertFalse([name for name in app if Path(name).name.startswith('Acceptance')])
        self.assertTrue([name for name in tests if name.startswith('Steno/Acceptance/')])
        listed = {name for name in tests if name.startswith('StenoKit/')}
        self.assertEqual(listed, set(re.findall(r'- path: (StenoKit/\S+\.swift)', (ROOT / 'project.yml').read_text())))
        self.assertTrue(listed)

    def test_a_shared_file_that_cannot_be_read_stops_the_check(self):
        for line, readable in (('- path: "StenoKit/Tests/A.swift"', True), ('- path: StenoKit/Tests/A.swift', True),
                               ('- {path: StenoKit/Tests/A.swift}', False), ('- path: StenoKit/Tests/Folder', False)):
            with self.subTest(line=line), tempfile.TemporaryDirectory() as folder:
                root = Path(folder) / 'root'
                for name in ('Steno/App.swift', 'StenoTests/AppTests.swift', 'StenoKit/Tests/A.swift'):
                    (root / name).parent.mkdir(parents=True, exist_ok=True)
                    (root / name).touch()
                (root / 'project.yml').write_text(f'sources:\n  {line}\n')
                if readable:
                    self.assertIn('StenoKit/Tests/A.swift', OLDER.copy_sources(root, Path(folder) / 'copy')[1])
                else:
                    with self.assertRaises(ValueError):
                        OLDER.copy_sources(root, Path(folder) / 'copy')

    def test_missing_tools_are_reported_and_never_pass(self):
        script = (ROOT / 'scripts/ci/older-xcode.py').read_text().replace("TOOLS = Path('/Library/Developer/CommandLineTools')", "TOOLS = Path('/nowhere')")
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'a/b/older.py'
            path.parent.mkdir(parents=True)
            path.write_text(script)
            for arguments in (['--available'], ['--output', folder]):
                result = subprocess.run([sys.executable, str(path), *arguments], capture_output=True, text=True)
                self.assertEqual(result.returncode, 3)
                self.assertIn(f'Command Line Tools for Xcode {OLDER.XCODE}', result.stderr)


if __name__ == '__main__':
    unittest.main()
