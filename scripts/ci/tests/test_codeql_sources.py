"""The compiled scans must prove which sources they read."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

CI = Path(__file__).resolve().parents[1]


class Fixture(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-codeql-sources-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve() / 'repo'
        (self.root / 'scripts/ci').mkdir(parents=True)

    def write(self, path, text=''):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
        return target


class ScannedSourcesTests(Fixture):
    SWIFT = ('Steno/App.swift', 'StenoKit/Sources/StenoKit/Engine.swift', 'StenoKit/Package.swift')

    def setUp(self):
        super().setUp()
        for path in (*self.SWIFT, 'Steno/Acceptance/AcceptanceTrigger.swift', 'StenoTests/AppTests.swift'):
            self.write(path)
        subprocess.run(['git', '-C', str(self.root), 'init', '-q'], check=True)
        subprocess.run(['git', '-C', str(self.root), 'add', 'Steno', 'StenoKit', 'StenoTests'], check=True)
        self.database = self.root.parent / 'database'
        self.database.mkdir()
        self.build = self.root / 'vendor/build'
        self.build.mkdir(parents=True)
        entries = []
        for name, built in (('main.cpp', True), ('quants.c', True), ('metal.m', True), ('unused.cpp', False)):
            # As CMake writes it for a target in a subdirectory: the command runs
            # there, and 'output' starts at the top of the build.
            source = self.write(f'vendor/source/{name}')
            (self.build / 'src/library.dir').mkdir(parents=True, exist_ok=True)
            if built:
                (self.build / f'src/library.dir/{name}.o').write_text('')
            entries.append({'directory': str(self.build / 'src'), 'file': str(source),
                            'command': f'/usr/bin/cc -O3 -o library.dir/{name}.o -c {source}',
                            'output': f'src/library.dir/{name}.o'})
        (self.build / 'compile_commands.json').write_text(json.dumps(entries))

    def check(self, language, sources, databases=None):
        with zipfile.ZipFile(self.database / 'src.zip', 'w') as archive:
            for path in sources:
                archive.writestr(f'{self.root}/{path}'.lstrip('/'), '')
            archive.writestr('Applications/Xcode.app/Header.h', '')
        return subprocess.run([sys.executable, str(CI / 'check-codeql-sources.py'), '--language', language, '--root', str(self.root),
                               '--databases', databases or json.dumps({language: str(self.database)}), '--build', str(self.build)],
                              capture_output=True, text=True)

    def test_complete_scans_pass(self):
        result = self.check('swift', self.SWIFT)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('read all 3 expected sources', result.stdout)
        result = self.check('cpp', ('runtime-helper/steno_whisper_runtime.cpp', 'vendor/source/main.cpp', 'vendor/source/quants.c'))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('read all 3 expected sources', result.stdout)

    def test_any_missing_source_fails_and_is_named(self):
        for language, sources in (('swift', self.SWIFT),
                                  ('cpp', ('runtime-helper/steno_whisper_runtime.cpp', 'vendor/source/main.cpp', 'vendor/source/quants.c'))):
            for missing in sources:
                with self.subTest(missing=missing):
                    result = self.check(language, [path for path in sources if path != missing])
                    self.assertEqual(result.returncode, 1)
                    self.assertIn(missing, result.stderr)

    def test_missing_database_or_empty_build_fails(self):
        self.assertEqual(self.check('swift', self.SWIFT, databases='{}').returncode, 1)
        self.assertEqual(self.check('swift', self.SWIFT, databases='not json').returncode, 1)
        (self.build / 'compile_commands.json').write_text('[]')
        self.assertEqual(self.check('cpp', ('runtime-helper/steno_whisper_runtime.cpp',)).returncode, 1)


if __name__ == '__main__':
    unittest.main()
