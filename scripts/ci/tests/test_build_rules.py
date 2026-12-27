"""Rules for the build itself, read from every tracked script, workflow and project file.

Nothing here lists the files to check, so a new script or workflow is covered.
"""
import importlib.util
from pathlib import Path
import plistlib
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('change_scope', ROOT / 'scripts/ci/change-scope.py')
SCOPE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SCOPE)
ACTION = r'(?:build|build-for-testing|test|test-without-building|archive|analyze|clean)'


def tracked():
    """Mode and path of each file that is tracked, or new and not ignored."""
    listed = subprocess.run(['git', 'ls-files', '-s', '-z'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    return [(entry.split(' ', 1)[0], entry.split('\t', 1)[1]) for entry in listed.split('\0') if entry]


def readable(paths):
    for path in paths:
        try:
            yield path, (ROOT / path).read_text()
        except (UnicodeDecodeError, FileNotFoundError, IsADirectoryError):
            continue


def build_commands(text):
    """Every xcodebuild call that builds or tests, with its continued lines joined."""
    joined = re.sub(r'\\\n\s*', ' ', text)
    return [line for line in joined.splitlines()
            if re.search(rf'(?<![\w./-])xcodebuild {ACTION}\b', line) and not re.match(r'\s*(?:#|echo\b)', line)]


def faults(command):
    found = []
    # A finished test build already holds its configuration.
    if '-xctestrun' not in command and '-configuration ' not in command:
        found.append('names no -configuration')
    if '-destination ' not in command and 'ARCHS=arm64' not in command:
        found.append('names no -destination or ARCHS')
    if "'generic/platform=macOS'" in command and 'ARCHS=arm64' not in command:
        found.append('builds for any Mac without ARCHS=arm64')
    return found


class BuildRules(unittest.TestCase):
    def setUp(self):
        self.files = tracked()
        self.scripts = [path for _, path in self.files
                        if path.startswith(('scripts/', '.github/')) and '/tests/' not in path and not path.endswith('.md')]

    def test_a_script_with_a_first_line_can_be_started(self):
        wrong = [path for mode, path in self.files if path.startswith('scripts/') and mode != '100755'
                 and (ROOT / path).is_file() and (ROOT / path).read_bytes()[:2] == b'#!']
        self.assertEqual(wrong, [], 'run: git add --chmod=+x')

    def test_each_build_names_its_configuration_and_kind_of_mac(self):
        commands = [(path, command) for path, text in readable(self.scripts) for command in build_commands(text)]
        self.assertGreater(len(commands), 5)
        self.assertEqual([(path, fault) for path, command in commands for fault in faults(command)], [])

    def test_the_rule_for_builds_sees_the_old_faults(self):
        self.assertTrue(faults("xcodebuild build -scheme Steno -destination 'platform=macOS'"))
        self.assertTrue(faults("xcodebuild build -scheme Steno -configuration Debug"))
        self.assertTrue(faults("xcodebuild build -configuration Debug -destination 'generic/platform=macOS'"))

    def test_generated_and_downloaded_files_stay_out(self):
        self.assertEqual([path for _, path in self.files if '.xcodeproj/' in path or path.startswith(('vendor/', 'build/', 'DerivedData/'))], [])
        kept_out = ['Steno.xcodeproj/project.pbxproj', 'vendor/whisper.cpp/README.md', 'build/Steno.app/Contents/Info.plist', 'DerivedData/log.txt']
        ignored = subprocess.run(['git', '-C', str(ROOT), 'check-ignore', '--no-index', *kept_out], capture_output=True, text=True).stdout.split()
        self.assertEqual(ignored, kept_out)

    def test_a_script_that_github_runs_needs_only_what_is_in_the_repository(self):
        """Files that only one Mac has make a check pass there and fail, or skip, everywhere else."""
        tracked_paths = {path for _, path in self.files}
        folders = {str(parent) for path in tracked_paths for parent in Path(path).parents}
        workflows = '\n'.join(text for _, text in readable([path for _, path in self.files if path.startswith('.github/workflows/')]))
        started = set(re.findall(r'(?:bash|python3) (scripts/[\w./-]+)', workflows))
        self.assertGreater(len(started), 5)
        for path, text in readable(sorted(started)):
            text = re.sub(r'(?m)^\s*#.*', '', text)
            for name in re.findall(r'(?<![\w-])((?:research|docs|assets|Design|StenoKit|StenoTests|runtime-helper)/[\w./-]*\w)', text):
                with self.subTest(script=path, needs=name):
                    self.assertTrue(name in tracked_paths or name in folders, f'{name} is not in the repository')

    def test_the_speech_helper_carries_its_own_name(self):
        # macOS keeps compiled graphics code by bundle identifier, and programs without one wait for each other.
        name = plistlib.loads((ROOT / 'runtime-helper/Info.plist').read_bytes())['CFBundleIdentifier']
        self.assertRegex(name, r'^io\.stenoapp\.steno\.\w')
        build = re.sub(r'\\\n\s*', ' ', (ROOT / 'scripts/build-whisper-runtime-helper.sh').read_text())
        self.assertRegex(build, r'-Wl,-sectcreate,__TEXT,__info_plist,"\$ROOT_DIR/runtime-helper/Info\.plist"')

    def test_no_words_are_added_that_the_audio_was_not_asked_about(self):
        # The decoder is sure of itself when it writes "Thanks for watching!" into silence.
        source = re.sub(r'//.*', '', (ROOT / 'runtime-helper/steno_whisper_runtime.cpp').read_text())
        restores = re.findall(r'(?<!bool )\brestore_opening\(\s*context,[^;]*;', source)
        self.assertEqual(len(restores), 2)
        asks = r'return[^;]*\bmay_add\(context, state\.get\(\), parameters, abort_requested, added\);'
        self.assertRegex(restores[1], asks)
        self.assertRegex(source[:source.index(restores[0])].rpartition('const auto supported = ')[2], asks)
        self.assertRegex(source, r'\|\| !may_add\([^{}]*\btext\)\) \{\s*continue;\s*\}\s*window\.text \+= text;')
        self.assertEqual(len(re.findall(r'\|\| !supported\(joined\(recovered\)\)\)', source)), 2)

    def test_a_change_to_a_shipped_file_builds_the_app(self):
        project, release = ((ROOT / name).read_text() for name in ('project.yml', 'scripts/release-dmg.sh'))
        shipped = {path for path in re.findall(r'^ +- path: (\S+)$', project, re.M) if (ROOT / path).is_file()}
        shipped |= set(re.findall(r'"\$REPO_ROOT/([^"$]+\.\w+|LICENSE)"', release))
        self.assertLessEqual({'LICENSE', 'THIRD_PARTY_NOTICES.md'}, shipped)
        for path in shipped:
            with self.subTest(path=path):
                self.assertNotEqual(SCOPE.scope_of(path), 'documents')


class NamedTests(unittest.TestCase):
    def test_a_test_that_a_script_asks_for_exists(self):
        """A filter that matches nothing runs nothing, and swift test calls that a pass."""
        sources = '\n'.join(path.read_text() for folder in ('StenoTests', 'StenoKit/Tests') for path in (ROOT / folder).rglob('*.swift'))
        found = 0
        paths = [path for _, path in tracked() if path.startswith(('scripts/', '.github/', 'docs/ci', 'CONTRIBUTING'))
                 and '/tests/' not in path]
        for path, text in readable(paths):
            for name in re.findall(r'(?:--filter |-only-testing:StenoTests/|-skip-testing:StenoTests/)([A-Za-z]\w+(?:/\w+)?)', text):
                for part in name.split('/'):
                    found += 1
                    with self.subTest(path=path, name=part):
                        self.assertRegex(sources, rf'\b(?:struct|class|enum|actor|func) {part}\b')
        self.assertGreater(found, 1)


if __name__ == '__main__':
    unittest.main()
