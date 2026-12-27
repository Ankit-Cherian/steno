"""Each scan must prove which sources it read, and both C++ scans must read the same ones."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

CI = Path(__file__).resolve().parents[1]
LIST = CI / 'cpp-scan-files.txt'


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

    BUILT = ('runtime-helper/steno_whisper_runtime.cpp', 'vendor/source/main.cpp', 'vendor/source/quants.c', 'vendor/source/other.cc', 'vendor/source/more.cxx')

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
        for name, built in (('main.cpp', True), ('quants.c', True), ('other.cc', True), ('more.cxx', True), ('metal.m', True), ('unused.cpp', False)):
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

    def check(self, language, sources, databases=None, database=None, beside=()):
        with zipfile.ZipFile(self.database / 'src.zip', 'w') as archive:
            for path in sources:
                archive.writestr(f'{self.root}/{path}'.lstrip('/'), '')
            for path in beside:
                archive.writestr(f'{self.root.parent}/{path}'.lstrip('/'), '')
            archive.writestr('Applications/Xcode.app/Header.h', '')
        return subprocess.run([sys.executable, str(CI / 'check-codeql-sources.py'), '--language', language, '--root', str(self.root),
                               '--databases', databases or json.dumps({database or language: str(self.database)}), '--build', str(self.build)],
                              cwd=self.root.parent, capture_output=True, text=True)

    def test_complete_scans_pass(self):
        result = self.check('swift', self.SWIFT)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('read all 3 expected sources', result.stdout)
        result = self.check('cpp', self.BUILT)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('read all 5 expected sources', result.stdout)

    def test_any_missing_source_fails_and_is_named(self):
        for language, sources in (('swift', self.SWIFT),
                                  ('cpp', self.BUILT)):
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

    def test_a_shipped_file_that_pull_requests_would_not_scan_fails(self):
        built = self.BUILT
        engine = f'vendor/whisper.cpp/build-steno/patched-source/{"a" * 40}-{"b" * 64}/source/'
        for name, listed in (('src/whisper.cpp', True), ('include/whisper.h', True), ('src/new.cpp', False), ('src/new.h', False), ('src/new.hpp', False),
                             ('src/new.c', False), ('src/new.cc', False), ('src/new.cxx', False), ('src/new.inl', False), ('src/new', False), ('src/metal.m', True)):
            with self.subTest(name=name):
                result = self.check('cpp', (*built, engine + name))
                self.assertEqual(result.returncode == 0, listed, result.stderr)
                self.assertEqual(f'engine/{name}' in result.stderr, not listed)
        for name in ('new.hpp', 'new.cc', 'new.inc'):
            self.assertEqual(self.check('cpp', (*built, f'runtime-helper/{name}')).returncode, 1, name)

    def test_the_scan_without_a_build_reads_every_listed_source(self):
        sources = LIST.read_text().split()
        self.assertGreater(len(sources), 60)
        self.assertEqual(self.check('cpp-source', sources, database='cpp').returncode, 0)
        for suffix in ('.cpp', '.c', '.h'):
            gone = next(name for name in sources if name.endswith(suffix))
            missing = self.check('cpp-source', [name for name in sources if name != gone], database='cpp')
            self.assertEqual(missing.returncode, 1)
            self.assertIn(gone, missing.stderr)

    def test_the_scan_without_a_build_reads_nothing_else_in_the_checkout(self):
        # CodeQL's own action once read the whole engine, 663 files, and failed on some of them.
        result = self.check('cpp-source', LIST.read_text().split(), database='cpp', beside=('vendor/whisper.cpp/ggml/src/ggml-cuda/gla.cu', 'vendor/x.cpp'))
        self.assertEqual(result.returncode, 1)
        self.assertIn('read 2 files that Steno does not ship, such as vendor/whisper.cpp', result.stderr)
        result = self.check('cpp-source', [*LIST.read_text().split(), 'engine/src/extra.cpp'], database='cpp')
        self.assertEqual(result.returncode, 1)
        self.assertIn('read 1 files that Steno does not ship, such as repo/engine/src/extra.cpp', result.stderr)


class StagedSourcesTests(Fixture):
    def setUp(self):
        super().setUp()
        shutil.copy2(CI / 'stage-cpp-scan.py', self.root / 'scripts/ci')
        self.write('scripts/ci/runtime-lock.json', json.dumps({'whisper': {'revision': 'a' * 40}}))
        self.write('scripts/ci/cpp-scan-files.txt', 'engine/src/a.cpp\nruntime-helper/helper.cpp\n')
        self.write('runtime-helper/helper.cpp', 'helper')
        self.write('prepared/src/a.cpp', 'patched')
        self.write('scripts/ci/prepare-patched-runtime.py', f'print({str(self.root / "prepared")!r})\n')

    def stage(self, output='out'):
        return subprocess.run([sys.executable, str(self.root / 'scripts/ci/stage-cpp-scan.py'), '--engine', str(self.root), '--output', str(self.root / output)],
                              capture_output=True, text=True)

    def test_the_patched_engine_and_the_helper_are_collected(self):
        result = self.stage()
        self.assertEqual(result.returncode, 0, result.stderr)
        found = {path.relative_to(self.root / 'out').as_posix(): path.read_text() for path in (self.root / 'out').rglob('*') if path.is_file()}
        self.assertEqual(found, {'engine/src/a.cpp': 'patched', 'runtime-helper/helper.cpp': 'helper'})
        self.assertEqual(self.stage().returncode, 1, 'an older folder was reused')

    def test_a_missing_file_a_bad_name_or_an_engine_without_the_patch_fails(self):
        for number, (path, text) in enumerate((('scripts/ci/cpp-scan-files.txt', 'engine/src/gone.cpp\n'), ('scripts/ci/cpp-scan-files.txt', 'engine/../x.cpp\n'),
                                              ('scripts/ci/cpp-scan-files.txt', 'Steno/x.cpp\n'), ('scripts/ci/cpp-scan-files.txt', 'engine/src/a.cpp\n' * 2),
                                              ('scripts/ci/prepare-patched-runtime.py', 'raise SystemExit(1)\n'))):
            original = (self.root / path).read_text()
            self.write(path, text)
            with self.subTest(path=path, text=text):
                result = self.stage(f'out-{number}')
                self.assertEqual(result.returncode, 1)
                self.assertIn('could not be collected', result.stderr)
            self.write(path, original)

    def test_every_tracked_helper_source_is_listed(self):
        root = CI.parents[1]
        tracked = subprocess.check_output(['git', '-C', str(root), 'ls-files', 'runtime-helper'], text=True).split()
        shipped = {name for name in tracked if Path(name).suffix in ('.c', '.cc', '.cpp', '.cxx', '.h', '.hpp') and '/tests/' not in name}
        self.assertTrue(shipped)
        listed = {name for name in LIST.read_text().split() if name.startswith('runtime-helper/')}
        # An include file with another ending belongs in the list too, as long as it exists.
        self.assertEqual(shipped - listed, set())
        self.assertEqual(listed - set(tracked), set())


if __name__ == '__main__':
    unittest.main()
