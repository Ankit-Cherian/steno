"""The compiled scans must trace every compiler call and prove what they read."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

CI = Path(__file__).resolve().parents[1]


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


class Fixture(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-codeql-build-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve() / 'repo'
        (self.root / 'scripts/ci').mkdir(parents=True)

    def write(self, path, text=''):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
        return target


class TracedBuildTests(Fixture):
    """Runs the build script with stand-ins that log how each tool was started."""

    def setUp(self):
        super().setUp()
        shutil.copyfile(CI / 'codeql-build.sh', self.root / 'scripts/ci/codeql-build.sh')
        self.log = self.root.parent / 'log.txt'
        self.log.write_text('')
        tools = self.root.parent / 'tool chain/usr/bin'
        tools.mkdir(parents=True)
        (tools.parent / 'lib/swift/pm/ManifestAPI').mkdir(parents=True)
        record = 'echo "{0} traced=${{TRACED:-no}} library=${{DYLD_INSERT_LIBRARIES:-none}} tracer=${{CODEQL_TRACER_LOG:-none}} $*" >> "' + str(self.log) + '"\n'
        for name in ('swiftc', 'clang++', 'cc'):
            executable(tools / name, '#!/bin/bash\n' + record.format(name))
        self.tools = tools
        commands = self.root.parent / 'commands'
        commands.mkdir()
        executable(commands / 'xcrun', f'''#!/bin/bash
case "$*" in
  "--find swiftc") echo "{tools}/swiftc" ;;
  "--find clang++") echo "{tools}/clang++" ;;
  *--show-sdk-path) echo /sdk ;;
  *) echo "real xcrun $*" >> "{self.log}" ;;
esac
''')
        # Xcode starts compilers with a reduced environment, so this does too.
        executable(commands / 'xcodebuild', '#!/bin/bash\n' + record.format('xcodebuild') + '''
for argument in "$@"; do case "$argument" in SWIFT_EXEC=*) compiler="${argument#SWIFT_EXEC=}" ;; esac; done
env -i PATH=/usr/bin:/bin "$compiler" "a file.swift"
''')
        self.write('scripts/build-whisper-runtime-helper.sh', record.format('build') + f'''
"$CMAKE_C_COMPILER_LAUNCHER" "{tools}/cc" one.c
"$CMAKE_CXX_COMPILER_LAUNCHER" "{tools}/clang++" two.cpp
xcrun --version
xcrun clang++ helper.cpp
echo "database=$CMAKE_EXPORT_COMPILE_COMMANDS" >> "{self.log}"
''')
        runner = self.root.parent / 'code ql runner'
        executable(runner, '#!/bin/bash\nexport TRACED=yes\nexec "$@"\n')
        library = self.root.parent / 'libtrace.dylib'
        library.write_text('')
        self.environment = {'PATH': f"{commands}{os.pathsep}{os.environ['PATH']}", 'CODEQL_RUNNER': str(runner),
                            'SEMMLE_PRELOAD_libtrace': str(library), 'CODEQL_TRACER_LOG': "/logs/it's here", 'DYLD_INSERT_LIBRARIES': ''}

    def build(self, language, **environment):
        return subprocess.run(['/bin/bash', str(self.root / 'scripts/ci/codeql-build.sh'), language], capture_output=True, text=True,
                              env={**self.environment, **environment})

    def test_swift_build_traces_only_the_compiler(self):
        result = self.build('swift')
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = self.log.read_text().splitlines()
        self.assertTrue(lines[0].startswith('xcodebuild traced=no library=none'))
        for setting in ('ARCHS=arm64', 'SWIFT_USE_INTEGRATED_DRIVER=NO', 'COMPILATION_CACHE_ENABLE_CACHING=NO', '-configuration Debug'):
            self.assertIn(setting, lines[0])
        self.assertIn('swiftc traced=yes', lines[1])
        self.assertIn("tracer=/logs/it's here a file.swift", lines[1])
        self.assertIn('StenoKit/Package.swift', lines[2])
        self.assertTrue(lines[2].startswith('swiftc traced=yes'))
        self.assertEqual(len(lines), 3)

    def test_native_build_traces_every_compile(self):
        result = self.build('c-cpp')
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = self.log.read_text().splitlines()
        self.assertTrue(lines[0].startswith('build traced=no library=none'))
        self.assertTrue(lines[1].startswith('cc traced=yes') and lines[1].endswith('one.c'))
        self.assertTrue(lines[2].startswith('clang++ traced=yes') and lines[2].endswith('two.cpp'))
        self.assertEqual(lines[3], 'real xcrun --version')
        self.assertTrue(lines[4].startswith('clang++ traced=yes') and lines[4].endswith('helper.cpp'))
        self.assertEqual(lines[5], 'database=ON')

    def test_missing_tracer_or_traced_start_is_refused(self):
        for change, message in (({'CODEQL_RUNNER': ''}, 'CODEQL_RUNNER is missing'),
                                ({'SEMMLE_PRELOAD_libtrace': '/missing'}, 'tracer library is missing')):
            with self.subTest(change=change):
                result = self.build('swift', **change)
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr)
        self.assertEqual(self.build('java').returncode, 2)
        self.assertEqual(self.log.read_text(), '')

    def test_workflow_starts_both_builds_outside_the_tracer(self):
        text = (CI.parents[1] / '.github/workflows/security.yml').read_text()
        for language in ('swift', 'c-cpp'):
            self.assertIn(f"        env:\n          DYLD_INSERT_LIBRARIES: ''\n        run: bash scripts/ci/codeql-build.sh {language}\n", text)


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
