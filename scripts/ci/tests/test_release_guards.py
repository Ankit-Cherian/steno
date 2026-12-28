"""Negative release guards run without Apple credentials or GitHub writes."""
import datetime
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ROOT / 'scripts' / 'ci' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


guard = load('release-guard')
publish = load('release-publish')
SHA = 'a' * 40


class ReleaseIdentityTests(unittest.TestCase):
    def test_exact_main_source_requires_manual_acceptance(self):
        guard.validate_identity('1.0.0', SHA, SHA, 'refs/heads/main', 'true')
        for args in [
            ('1.0.0', SHA, SHA, 'refs/heads/feature', 'true'),
            ('1.0.0', SHA, 'b' * 40, 'refs/heads/main', 'true'),
            ('1.0.0', SHA, SHA, 'refs/heads/main', 'false'),
            ('1.0.0', SHA, SHA, 'refs/heads/main', ''),
        ]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                guard.validate_identity(*args)

    def test_versions_and_references_cannot_be_shell_or_git_expressions(self):
        for version in ['v1.0.0', '1.0', '01.0.0', '1.0.0-beta', '1.0.0; touch bad', '../1.0.0']:
            with self.subTest(version=version), self.assertRaises(ValueError):
                guard.validate_identity(version, SHA, SHA, 'refs/heads/main', 'true')
        for sha in ['main', 'a' * 7, 'A' * 40, SHA + '^', '--help', SHA + '\n']:
            with self.subTest(sha=sha), self.assertRaises(ValueError):
                guard.validate_identity('1.0.0', sha, sha, 'refs/heads/main', 'true')

    def test_source_rejects_moved_tag_wrong_checkout_and_wrong_metadata(self):
        with tempfile.TemporaryDirectory() as temp:
            repo = Path(temp)
            (repo / 'project.yml').write_text('  MARKETING_VERSION: 1.0.0\n')
            with mock.patch.object(guard, 'run', side_effect=[SHA, SHA]), mock.patch.object(guard.subprocess, 'run'):
                guard.validate_source(repo, '1.0.0', SHA)
            for results in [[SHA, 'b' * 40], ['b' * 40]]:
                with mock.patch.object(guard, 'run', side_effect=results), self.assertRaises(ValueError):
                    guard.validate_source(repo, '1.0.0', SHA)
            with mock.patch.object(guard, 'run', side_effect=[SHA, SHA]), mock.patch.object(guard.subprocess, 'run'), self.assertRaises(ValueError):
                guard.validate_source(repo, '2.0.0', SHA)
            with mock.patch.object(guard, 'run', side_effect=[SHA, SHA]), mock.patch.object(guard.subprocess, 'run', side_effect=subprocess.CalledProcessError(1, 'git')), self.assertRaises(subprocess.CalledProcessError):
                guard.validate_source(repo, '1.0.0', SHA)

    def test_the_remote_tag_and_main_must_both_be_at_the_release_commit(self):
        with mock.patch.object(guard, 'run', side_effect=[json.dumps({'sha': SHA}), json.dumps({'status': 'identical'})]):
            guard.validate_remote('owner/repo', '1.0.0', SHA)
        for responses in [[{'sha': 'b' * 40}], [{'sha': SHA}, {'status': 'behind'}], [{'sha': SHA}, {'status': 'ahead'}], [{'sha': SHA}, {'status': 'diverged'}]]:
            with mock.patch.object(guard, 'run', side_effect=[json.dumps(r) for r in responses]), self.assertRaises(ValueError):
                guard.validate_remote('owner/repo', '1.0.0', SHA)


class ReleaseOutputTests(unittest.TestCase):
    def test_existing_outputs_and_protected_roots_are_never_overwritten(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            repo = root / 'repo'
            repo.mkdir()
            candidate = repo / 'build' / 'Steno.app'
            candidate.mkdir(parents=True)
            sentinel = candidate / 'preserve'
            sentinel.write_text('original app')
            for output in ['/', str(root), str(repo), str(candidate), str(candidate / 'new'), 'relative/output']:
                with self.subTest(output=output), self.assertRaises(ValueError):
                    guard.validate_output(output, repo, root / 'home')
            self.assertEqual(sentinel.read_text(), 'original app')
            self.assertEqual(guard.validate_output(str(root / 'fresh-output'), repo, root / 'home'), str((root / 'fresh-output').resolve()))

    def test_symlink_cannot_bypass_candidate_protection(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            candidate = root / 'repo/build/Steno.app'
            candidate.mkdir(parents=True)
            alias = root / 'alias'
            alias.symlink_to(candidate, target_is_directory=True)
            with self.assertRaises(ValueError):
                guard.validate_output(str(alias / 'new'), root / 'repo', root / 'home')

    def test_preview_omits_hardened_library_validation_but_production_preserves_it(self):
        source = (ROOT / 'scripts/release-dmg.sh').read_text()
        function = source[source.index('sign_code() {'):source.index('\nsign_nested_code() {')]
        stub = "codesign() { printf '%s\\n' \"$@\"; }\n"
        for preview in [0, 1]:
            args = subprocess.check_output(['bash', '-c', stub + function +
                f'\nUNSIGNED_PREVIEW={preview}\nSIGNING_ARGS=(--timestamp=none)\nsign_code test.app test-identity\n'], text=True).splitlines()
            with self.subTest(preview=preview):
                self.assertEqual('--options' in args, preview == 0)
                self.assertEqual('runtime' in args, preview == 0)
                self.assertIn('test.app', args)
                self.assertIn('--timestamp=none', args)

    def test_packaging_preflight_preserves_existing_output_and_rejects_wrong_identity(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            sentinel = root / 'preserve'
            sentinel.write_text('unchanged')
            env = dict(guard.os.environ, STENO_DIST_DIR=temp)
            result = subprocess.run(['bash', str(ROOT / 'scripts/release-dmg.sh'), '--unsigned-preview'],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('must not already exist', result.stderr)
            self.assertEqual(sentinel.read_text(), 'unchanged')
            output = root / 'fresh-output'
            env.update(STENO_DIST_DIR=str(output), STENO_DIST_SIGN_IDENTITY='Apple Development: test')
            result = subprocess.run(['bash', str(ROOT / 'scripts/release-dmg.sh'), '--skip-notarize'],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Developer ID Application', result.stderr)
            self.assertFalse(output.exists())


class BundledHelperProofTests(unittest.TestCase):
    """The packaged speech helper must be shown to have done the work itself."""
    NAMES = ('retainedProcessRuntimeMatchesCLIContract', 'retainedProcessRuntimeStreamsSpeechToOneFinal')

    def prove(self, swift, expected='requests=1 fallbacks=0 text=speech', names=NAMES):
        function = (ROOT / 'scripts/ci/retained-helper-serves.sh').read_text() + '\nSWIFT_TEST=(xcrun swift test)\n'
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            # Stands in for the package tests.
            (root / 'xcrun').write_text('#!/bin/bash\n[ "$STENO_TEST_REQUIRE_RETAINED_HELPER" = 1 ] || exit 9\n'
                                        '[ "$SETTING" = kept ] || exit 9\n' + swift)
            (root / 'xcrun').chmod(0o755)
            call = 'retained_helper_serves "$1/log" "$1/receipts" "$2" SETTING=kept -- "${@:3}"'
            return subprocess.run(['bash', '-c', 'set -euo pipefail\n' + function + '\n' + call, 'proof', temp, expected, *names],
                                  env={**guard.os.environ, 'PATH': f"{temp}:{guard.os.environ['PATH']}", 'REPO_ROOT': temp},
                                  capture_output=True, text=True)

    def receipts(self, text, names=NAMES):
        return ''.join(f"echo '{text}' > \"$STENO_TEST_RETAINED_RECEIPTS/{name}\"\n" for name in names)

    def test_every_named_test_with_the_expected_receipt_passes(self):
        result = self.prove(self.receipts('requests=1 fallbacks=0 text=speech'))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_the_filter_names_exactly_the_requested_tests(self):
        check = f'[ "${{@: -1}}" = "{self.NAMES[0]}|{self.NAMES[1]}" ] || exit 9\n'
        self.assertEqual(self.prove(check + self.receipts('requests=1 fallbacks=0 text=speech')).returncode, 0)

    def test_success_without_proof_from_the_helper_fails(self):
        cases = {
            'no test matched, or every test returned early': '',
            'one test returned early': self.receipts('requests=1 fallbacks=0 text=speech', self.NAMES[:1]),
            'the other engine answered': self.receipts('requests=1 fallbacks=1 text=speech'),
            'nothing was heard in speech': self.receipts('requests=1 fallbacks=0 text=empty'),
            'a test failed after its receipt': self.receipts('requests=1 fallbacks=0 text=speech') + 'exit 1\n',
        }
        for name, swift in cases.items():
            with self.subTest(name):
                self.assertNotEqual(self.prove(swift).returncode, 0)

    def test_the_packaged_app_must_transcribe_silence_and_speech(self):
        source = (ROOT / 'scripts/release-dmg.sh').read_text()
        smoke = source[source.index('smoke_test_bundled_runtime() {'):source.index('\nscan_distribution_hygiene() {')]
        for expected in ('fallbacks=0 text=empty', 'fallbacks=0 text=speech', '"STENO_TEST_RETAINED_HELPER=$retained_helper"',
                         'retained_helper="$app_path/$HELPERS_SUBDIR/steno-whisper-runtime"', 'samples/jfk.wav', *self.NAMES):
            self.assertIn(expected, smoke)
        # Only the function that requires receipts may start the package tests.
        self.assertNotIn('swift test', smoke)
        self.assertIn('source "$SCRIPT_DIR/ci/retained-helper-serves.sh"', source)
        tests = (ROOT / 'StenoKit/Tests/StenoKitTests/RetainedWhisperProcessIntegrationTests.swift').read_text()
        for name in self.NAMES:
            self.assertIn(f'func {name}()', tests)
            self.assertIn(f'"{name}"', tests)


class DiskImageTests(unittest.TestCase):
    BUSY = 'hdiutil: verify failed - Resource temporarily unavailable'

    def verify(self, answers):
        source = (ROOT / 'scripts/release-dmg.sh').read_text()
        function = source[source.index('verify_dmg() {'):source.index('\nsign_dmg() {')]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            # Gives one answer after another, then the last one again. An empty one is a good image.
            for index, answer in enumerate(answers):
                (root / str(index)).write_text(answer)
            (root / 'hdiutil').write_text(f'''#!/bin/bash
[ "$1 $2" = "verify Steno.dmg" ] || exit 9
echo asked >> "{temp}/asked"
at=$(($(wc -l < "{temp}/asked") - 1)); [ -e "{temp}/$at" ] || at={len(answers) - 1}
[ -s "{temp}/$at" ] || {{ echo "checksum is VALID"; exit 0; }}
cat "{temp}/$at" >&2; exit 1
''')
            (root / 'hdiutil').chmod(0o755)
            result = subprocess.run(['bash', '-c', 'set -euo pipefail\n' + function + '\nverify_dmg Steno.dmg\necho signed'],
                                    env={**guard.os.environ, 'PATH': f"{temp}:{guard.os.environ['PATH']}", 'STENO_DMG_WAIT': '0'},
                                    capture_output=True, text=True)
            return result, len((root / 'asked').read_text().splitlines())

    def test_only_a_file_that_is_busy_is_asked_about_again(self):
        damaged = 'hdiutil: verify failed - corrupt image'
        for answers, passes, asked in (([''], True, 1), ([self.BUSY, self.BUSY, ''], True, 3), ([damaged], False, 1),
                                       ([self.BUSY, damaged], False, 2), ([self.BUSY], False, 6),
                                       ([self.BUSY + '\n' + damaged], False, 1)):
            with self.subTest(answers):
                result, times = self.verify(answers)
                self.assertEqual((result.returncode == 0, 'signed' in result.stdout, times), (passes, passes, asked), result.stderr)


class PackagingOrderTests(unittest.TestCase):
    # Each prepares or proves what the next one sends on. The practice run on GitHub does these
    # steps too, but only before a release.
    STEPS = ('copy_runtime ', 'validate_runtime_bundle ', 'sign_nested_code ', 'sign_code ', 'codesign --verify ',
             'smoke_test_bundled_runtime ', 'scan_distribution_hygiene ', 'create_dmg ', 'sign_dmg ',
             'xcrun notarytool submit ', 'xcrun stapler staple ', 'xcrun stapler validate ', 'spctl -a ')

    def test_nothing_is_sent_to_apple_before_it_is_signed_and_checked(self):
        # Only lines without an indent count: one inside a function or a condition may never run.
        lines = (ROOT / 'scripts/release-dmg.sh').read_text().splitlines()
        steps = [step for line in lines for step in self.STEPS if line.startswith(step)]
        self.assertEqual(steps, list(self.STEPS))


class DistributionHygieneTests(unittest.TestCase):
    def scan(self, files, repo_root="/Users/runner/work/steno/steno", extra_env=None):
        source = (ROOT / "scripts/release-dmg.sh").read_text()
        function = source[source.index("scan_distribution_hygiene() {"):source.index("\ncreate_dmg() {")]
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "Steno.app"
            for relative, content in files.items():
                output = app / "Contents" / relative
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(content.encode())
            env = dict(guard.os.environ, REPO_ROOT=repo_root, APP_NAME="Steno")
            for key in ("STENO_BUNDLED_WHISPER_ROOT", "STENO_BUNDLED_MODEL_PATH",
                        "STENO_BUNDLED_VAD_MODEL_PATH", "STENO_BUNDLED_WHISPER_BUILD_DIR"):
                env.pop(key, None)
            env.update(extra_env or {})
            script = "set -euo pipefail\ndie() { echo \"$*\" >&2; exit 1; }\n" + function
            return subprocess.run(["bash", "-c", script + '\nscan_distribution_hygiene "$1"',
                                   "hygiene-test", str(app)], env=env, capture_output=True, text=True)

    def test_product_metadata_is_safe_in_lowercase_hosted_checkout(self):
        result = self.scan({
            "_CodeSignature/CodeResources": "<key>Helpers/steno-whisper-runtime</key>",
            "MacOS/Steno": "Steno\0io.stenoapp.steno\0steno-whisper-runtime\0",
            "Resources/StenoKit_StenoKit.bundle/Contents/Info.plist": "<string>io.stenoapp.StenoKit</string>",
            "Info.plist": "<string>io.stenoapp.steno</string>",
        })
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_product_checkout_names_have_consistent_case_handling(self):
        for name in ("Steno", "steno", "STENO"):
            with self.subTest(name=name):
                result = self.scan({"Info.plist": "Steno steno STENO io.stenoapp.steno"},
                                   repo_root="/Users/runner/work/project/" + name)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_absolute_checkout_and_home_paths_still_fail(self):
        for private_path in ("/Users/runner/work/steno/steno/Steno/App.swift",
                             str(Path.home()) + "/private-checkout/App.swift"):
            with self.subTest(private_path=private_path):
                result = self.scan({"MacOS/Steno": private_path})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("local build path leaked", result.stderr)

    def test_runtime_and_model_paths_still_fail(self):
        for key in ("STENO_BUNDLED_WHISPER_ROOT", "STENO_BUNDLED_MODEL_PATH",
                    "STENO_BUNDLED_VAD_MODEL_PATH", "STENO_BUNDLED_WHISPER_BUILD_DIR"):
            with self.subTest(key=key):
                private_path = "/private/build-inputs/" + key.lower()
                result = self.scan({"MacOS/Steno": private_path}, extra_env={key: private_path})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("local build path leaked", result.stderr)

    def test_distinctive_checkout_names_and_local_project_paths_still_fail(self):
        for text in ("private-steno-experiment", "Desktop/LocalProjects/Steno"):
            with self.subTest(text=text):
                result = self.scan({"Info.plist": text}, repo_root="/private/work/private-steno-experiment")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("local build path leaked", result.stderr)


class ReleaseAssetTests(unittest.TestCase):
    def write_assets(self, root):
        filename = 'Steno-1.0.0.dmg'
        (root / filename).write_bytes(b'final stapled test artifact')
        digest = hashlib.sha256((root / filename).read_bytes()).hexdigest()
        (root / 'SHA256SUMS').write_text(f'{digest}  {filename}\n')
        manifest = {'version': '1.0.0', 'source_sha': SHA, 'tag': 'v1.0.0', 'asset': filename,
                    'sha256': digest, 'notarized': True, 'architecture': 'arm64', 'minimum_macos': '13.0',
                    'workflow_run': 'https://github.com/owner/repo/actions/runs/7'}
        (root / 'release-manifest.json').write_text(json.dumps(manifest))
        return manifest

    def test_the_manifest_holds_exactly_what_the_signing_script_writes(self):
        script = (ROOT / 'scripts/ci/release-sign.sh').read_text()
        written = re.findall(r"'(\w+)': ", script[script.index('manifest = {'):])
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            manifest = self.write_assets(root)
            self.assertEqual(set(written), set(manifest))
            wrong = [{**manifest, key: value} for key, values in {
                'notarized': (False, 1, 'true', None), 'version': ('1.0.1',), 'source_sha': ('b' * 40,), 'tag': ('v1.0.1',),
                'asset': ('Steno.dmg',), 'sha256': ('0' * 64,), 'architecture': ('x86_64',), 'minimum_macos': (13.0, '14.0'),
                'workflow_run': ('https://github.com/other/repo/actions/runs/7', 'https://github.com/owner/repo/actions/runs/7?x', 7, None),
                'extra': ('field',)}.items() for value in values]
            wrong += [{key: value for key, value in manifest.items() if key != missing} for missing in manifest]
            for document in wrong:
                with self.subTest(document), self.assertRaises(ValueError):
                    (root / 'release-manifest.json').write_text(json.dumps(document))
                    publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')

    def test_only_matching_final_assets_can_be_published(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.write_assets(root)
            self.assertEqual(len(publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')), 3)
            with self.assertRaises(ValueError):
                publish.validate_assets(root, '1.0.0', 'b' * 40, 'owner/repo')
            (root / 'Steno-1.0.0.dmg').write_bytes(b'modified after attestation')
            with self.assertRaises(ValueError):
                publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')

    def test_private_receipts_and_links_cannot_enter_public_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.write_assets(root)
            extra = root / 'notary-log.json'
            extra.write_text('{}')
            with self.assertRaises(ValueError):
                publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')
            extra.unlink()
            sums = root / 'SHA256SUMS'
            sums.unlink()
            sums.symlink_to(root / 'release-manifest.json')
            with self.assertRaises(ValueError):
                publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')

    def test_final_publication_requires_exact_draft_and_uploaded_remote_digests(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.write_assets(root)
            assets = publish.validate_assets(root, '1.0.0', SHA, 'owner/repo')
            receipt = {'id': 42, 'draft': True, 'prerelease': False, 'target_commitish': SHA, 'assets': [
                {'name': Path(p).name, 'state': 'uploaded',
                 'digest': 'sha256:' + hashlib.sha256(Path(p).read_bytes()).hexdigest()} for p in assets]}
            publish.verify_remote_assets(receipt, assets, SHA, '42')
            for change in [{'id': 43}, {'draft': False}, {'prerelease': True}, {'prerelease': None},
                           {'target_commitish': 'b' * 40}, {'assets': []}]:
                with self.subTest(change=change), self.assertRaises(ValueError):
                    publish.verify_remote_assets(dict(receipt, **change), assets, SHA, '42')
            receipt['assets'][0]['digest'] = None
            with self.assertRaises(ValueError):
                publish.verify_remote_assets(receipt, assets, SHA, '42')

    def download_fixture(self, root):
        source = root / 'source'
        source.mkdir()
        self.write_assets(source)
        payloads = {index: path.read_bytes() for index, path in enumerate(sorted(source.iterdir()), 1)}
        receipt = {'id': 42, 'draft': True, 'prerelease': False, 'target_commitish': SHA, 'tag_name': 'v1.0.0', 'body': 'What changed.',
                   'assets': [{'id': index, 'name': path.name, 'state': 'uploaded',
                               'size': path.stat().st_size,
                               'digest': 'sha256:' + hashlib.sha256(path.read_bytes()).hexdigest()}
                              for index, path in enumerate(sorted(source.iterdir()), 1)]}
        return receipt, payloads

    def test_existing_draft_download_uses_only_numeric_asset_ids(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            receipt, payloads = self.download_fixture(root)
            def download(command, *, stdout, check):
                self.assertEqual(command[:2], ['gh', 'api'])
                self.assertTrue(command[2].startswith('repos/owner/repo/releases/assets/'))
                stdout.write(payloads[int(command[2].rsplit('/', 1)[1])])
            with mock.patch.object(publish, 'release_receipt', return_value=receipt), mock.patch.object(publish.subprocess, 'run', side_effect=download) as call:
                publish.download_existing('owner/repo', '1.0.0', SHA, '42', root / 'download')
                self.assertEqual(call.call_count, 3)
            self.assertEqual(len(publish.validate_assets(root / 'download', '1.0.0', SHA, 'owner/repo')), 3)

    def test_existing_draft_download_rejects_wrong_id_or_unsafe_asset_before_writes(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            receipt, _ = self.download_fixture(root)
            cases = [dict(receipt, id=43), dict(receipt, draft=False), dict(receipt, prerelease=True)]
            evil = json.loads(json.dumps(receipt))
            evil['assets'][0]['name'] = '../../outside.dmg'
            cases.append(evil)
            missing_digest = json.loads(json.dumps(receipt))
            missing_digest['assets'][0]['digest'] = None
            cases.append(missing_digest)
            for case in cases:
                with self.subTest(case=case), mock.patch.object(publish, 'release_receipt', return_value=case), mock.patch.object(publish.subprocess, 'run') as call:
                    with self.assertRaises(ValueError):
                        publish.download_existing('owner/repo', '1.0.0', SHA, '42', root / 'download')
                    call.assert_not_called()
                    self.assertFalse((root / 'download').exists())
            for version, release_id in [('1.0.0', '../42'), ('../../evil', '42')]:
                with self.assertRaises(ValueError):
                    publish.download_existing('owner/repo', version, SHA, release_id, root / 'download')

    def test_existing_draft_download_rejects_remote_digest_mismatch(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            receipt, payloads = self.download_fixture(root)
            receipt['assets'][0]['digest'] = 'sha256:' + '0' * 64
            def download(command, *, stdout, check):
                stdout.write(payloads[int(command[2].rsplit('/', 1)[1])])
            with mock.patch.object(publish, 'release_receipt', return_value=receipt), mock.patch.object(publish.subprocess, 'run', side_effect=download):
                with self.assertRaisesRegex(ValueError, 'checksum'):
                    publish.download_existing('owner/repo', '1.0.0', SHA, '42', root / 'download')

    def test_existing_draft_and_failed_listing_never_trigger_create(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.write_assets(root)
            env = {'RELEASE_VERSION': '1.0.0', 'RELEASE_SHA': SHA,
                   'RELEASE_ASSETS': temp, 'GITHUB_REPOSITORY': 'owner/repo'}
            with mock.patch.object(publish.sys, 'argv', ['release-publish.py']), mock.patch.dict(publish.os.environ, env), mock.patch.object(publish.subprocess, 'check_output', return_value='[[{"tag_name":"v1.0.0","draft":true}]]'), mock.patch.object(publish.subprocess, 'run') as create:
                with self.assertRaises(ValueError):
                    publish.main()
                create.assert_not_called()
            with mock.patch.object(publish.sys, 'argv', ['release-publish.py']), mock.patch.dict(publish.os.environ, env), mock.patch.object(publish.subprocess, 'check_output', side_effect=subprocess.CalledProcessError(1, 'gh')), mock.patch.object(publish.subprocess, 'run') as create:
                with self.assertRaises(subprocess.CalledProcessError):
                    publish.main()
                create.assert_not_called()


DIGEST = 'the checksum of the prepared files'


class LatestReleaseTests(unittest.TestCase):
    write_assets = ReleaseAssetTests.write_assets
    download_fixture = ReleaseAssetTests.download_fixture

    def stable(self, version):
        return {'tag_name': 'v' + version, 'draft': False, 'prerelease': False,
                'published_at': '2026-09-13T00:00:00Z'}

    def test_version_comparison_covers_every_page_and_uses_numeric_components(self):
        for version, pages in [('1.0.0', [[]]), ('1.10.0', [[self.stable('1.9.9')]]),
                               ('2.0.0', [[self.stable('1.0.0')], [self.stable('1.99.9')]])]:
            with self.subTest(version=version), mock.patch.object(publish.subprocess, 'check_output', return_value=json.dumps(pages)) as call:
                publish.require_newer_stable_release('owner/repo', version)
                self.assertIn('--paginate', call.call_args.args[0])
        for pages in [[[self.stable('0.9.0')], [self.stable('1.0.0')]],
                      [[self.stable('2.0.0')]], [[self.stable('unrecognized')]]]:
            with self.subTest(pages=pages), mock.patch.object(publish.subprocess, 'check_output', return_value=json.dumps(pages)):
                with self.assertRaises(ValueError):
                    publish.require_newer_stable_release('owner/repo', '1.0.0')

    def test_drafts_and_prereleases_do_not_block_a_new_stable_release(self):
        pages = [[dict(self.stable('9.0.0'), draft=True),
                  dict(self.stable('10.0.0-beta'), prerelease=True), self.stable('0.2.0')]]
        with mock.patch.object(publish.subprocess, 'check_output', return_value=json.dumps(pages)):
            publish.require_newer_stable_release('owner/repo', '1.0.0')

    def publication_fixture(self, root):
        draft, _ = self.download_fixture(root)
        assets = publish.validate_assets(root / 'source', '1.0.0', SHA, 'owner/repo')
        fixed = mock.patch.object(publish, 'draft_digest', return_value=DIGEST)
        fixed.start()
        self.addCleanup(fixed.stop)
        published = dict(draft, draft=False, published_at='2026-09-13T00:00:00Z',
                         html_url='https://github.com/owner/repo/releases/tag/v1.0.0')
        return draft, assets, published

    def test_publication_sets_full_latest_and_verifies_exact_latest_receipt(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, published = self.publication_fixture(Path(temp))
            responses = [json.dumps([[self.stable('0.2.0')]]), json.dumps(published), json.dumps(published)]
            with mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': DIGEST}), mock.patch.object(publish, 'release_receipt', return_value=draft), mock.patch.object(publish.subprocess, 'check_output', side_effect=responses) as read, mock.patch.object(publish.subprocess, 'run') as write:
                publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                write.assert_called_once()
                command = write.call_args.args[0]
                for setting in ['draft=false', 'prerelease=false', 'make_latest=true']:
                    self.assertIn(setting, command)
                self.assertEqual(read.call_args.args[0][-1], 'repos/owner/repo/releases/latest')

    def test_prerelease_or_older_version_never_attempts_publication(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, _ = self.publication_fixture(Path(temp))
            for receipt, pages in [(dict(draft, prerelease=True), [[]]),
                                   (draft, [[self.stable('1.0.0')]]),
                                   (draft, [[self.stable('2.0.0')]])]:
                with self.subTest(receipt=receipt, pages=pages), mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': DIGEST}), mock.patch.object(publish, 'release_receipt', return_value=receipt), mock.patch.object(publish.subprocess, 'check_output', return_value=json.dumps(pages)), mock.patch.object(publish.subprocess, 'run') as write:
                    with self.assertRaises(ValueError):
                        publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                    write.assert_not_called()

    def test_only_the_tried_disk_image_with_written_notes_is_published(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, _ = self.publication_fixture(Path(temp))
            for digest, body, reason in [('', 'What changed.', 'not the files'), ('0' * 64, 'What changed.', 'not the files'),
                                         (DIGEST, publish.PLACEHOLDER_NOTES + '\n', 'no release notes'), (DIGEST, ' ', 'no release notes'),
                                         (DIGEST, None, 'no release notes')]:
                with self.subTest(digest=digest, body=body), mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': digest}), \
                        mock.patch.object(publish, 'release_receipt', return_value=dict(draft, body=body)), \
                        mock.patch.object(publish.subprocess, 'check_output', return_value='[[]]'), mock.patch.object(publish.subprocess, 'run') as write:
                    with self.assertRaisesRegex(ValueError, reason):
                        publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                    write.assert_not_called()

    def test_the_approved_checksum_covers_all_three_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.write_assets(root)
            assets = [str(path) for path in root.iterdir()]
            approved = publish.draft_digest(assets)
            self.assertEqual(publish.draft_digest(assets[::-1]), approved)
            for path in map(Path, assets):
                original = path.read_bytes()
                path.write_bytes(original + b' ')
                self.assertNotEqual(publish.draft_digest(assets), approved, path.name)
                path.write_bytes(original)

    def test_an_unclear_command_does_nothing(self):
        env = {'RELEASE_VERSION': '1.0.0', 'RELEASE_SHA': SHA, 'RELEASE_ASSETS': '/nonexistent', 'GITHUB_REPOSITORY': 'owner/repo'}
        for options in (['--download', '--publish'], ['--publsh'], ['--publish', '--publish']):
            with self.subTest(options=options), mock.patch.dict(publish.os.environ, env), mock.patch.object(publish.sys, 'argv', ['x', *options]), \
                    mock.patch.object(publish.subprocess, 'run') as write, self.assertRaisesRegex(ValueError, '--download or --publish'):
                publish.main()
            write.assert_not_called()

    def test_failed_listing_never_attempts_publication(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, _ = self.publication_fixture(Path(temp))
            with mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': DIGEST}), mock.patch.object(publish, 'release_receipt', return_value=draft), mock.patch.object(publish.subprocess, 'check_output', side_effect=subprocess.CalledProcessError(1, 'gh')), mock.patch.object(publish.subprocess, 'run') as write:
                with self.assertRaises(subprocess.CalledProcessError):
                    publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                write.assert_not_called()

    def test_latest_identity_or_assets_mismatch_fails_without_second_patch(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, published = self.publication_fixture(Path(temp))
            for change in [{'id': 43}, {'tag_name': 'v0.2.0'}, {'target_commitish': 'b' * 40},
                           {'prerelease': True}, {'draft': True}, {'assets': []}]:
                responses = [json.dumps([[]]), json.dumps(published), json.dumps(dict(published, **change))]
                with self.subTest(change=change), mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': DIGEST}), mock.patch.object(publish, 'release_receipt', return_value=draft), mock.patch.object(publish.subprocess, 'check_output', side_effect=responses), mock.patch.object(publish.subprocess, 'run') as write:
                    with self.assertRaises(ValueError):
                        publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                    write.assert_called_once()

    def test_uncertain_patch_or_postpublication_read_never_retries(self):
        with tempfile.TemporaryDirectory() as temp:
            draft, assets, published = self.publication_fixture(Path(temp))
            for failure_at in ['patch', 'published-read', 'latest-read']:
                responses = [json.dumps([[]]), subprocess.CalledProcessError(1, 'gh')]
                if failure_at == 'latest-read':
                    responses.insert(1, json.dumps(published))
                with self.subTest(failure_at=failure_at), mock.patch.dict(publish.os.environ, {'RELEASE_ID': '42', 'RELEASE_DIGEST': DIGEST}), mock.patch.object(publish, 'release_receipt', return_value=draft), mock.patch.object(publish.subprocess, 'check_output', side_effect=responses), mock.patch.object(publish.subprocess, 'run', side_effect=subprocess.CalledProcessError(1, 'gh') if failure_at == 'patch' else None) as write:
                    with self.assertRaises(subprocess.CalledProcessError):
                        publish.publish_existing('owner/repo', '1.0.0', SHA, assets)
                    write.assert_called_once()



PROJECT = """targets:
  Steno:
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: io.stenoapp.steno
        MARKETING_VERSION: {version}
        CURRENT_PROJECT_VERSION: {build}{configs}
  StenoTests:
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: {tests_identifier}
"""
ACCEPTANCE_CONFIGS = """
      configs:
        Acceptance:
          PRODUCT_BUNDLE_IDENTIFIER: io.stenoapp.steno.acceptance"""
ENTITLEMENTS = '<plist><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>\n'


class ReleasePlanTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-release-plan-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.repo, self.remote = root / 'repo', root / 'remote.git'
        subprocess.run(['git', 'init', '-q', '--bare', str(self.remote)], check=True)
        self.repo.mkdir()
        self.git('init', '-q')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('remote', 'add', 'origin', str(self.remote))
        self.commit(version='1.0.0', build=3, changelog='## [1.0.0] - 2026-09-17\n\n- First release.\n')
        self.git('tag', '-a', 'v1.0.0', '-m', 'v1.0.0')
        self.previous = self.git('rev-parse', 'HEAD')
        self.git('push', '-q', 'origin', 'HEAD:refs/heads/main', 'v1.0.0')
        self.commit(version='1.0.1', build=4,
                    changelog='## [Unreleased]\n\n## [1.0.1] - 2026-10-02\n\n- Fix.\n\n## [1.0.0] - 2026-09-17\n')

    def git(self, *args):
        return subprocess.check_output(['git', '-C', str(self.repo), *args], text=True).strip()

    def commit(self, version, build, changelog, tests_identifier='io.stenoapp.steno.tests',
               entitlements=ENTITLEMENTS, configs=''):
        (self.repo / 'Steno').mkdir(exist_ok=True)
        (self.repo / 'project.yml').write_text(PROJECT.format(version=version, build=build,
                                                              tests_identifier=tests_identifier,
                                                              configs=configs))
        (self.repo / 'CHANGELOG.md').write_text('# Changelog\n\n' + changelog)
        (self.repo / guard.DISTRIBUTION_ENTITLEMENTS).write_text(entitlements)
        self.git('add', '-A')
        self.git('commit', '-qm', f'release {version}')

    def plan(self, version='1.0.1', previous='v1.0.0', **options):
        return guard.validate_plan(self.repo, version, previous, today=datetime.date(2026, 10, 2), **options)

    def assert_fails(self, fragment, **options):
        passed, errors = self.plan(**options)
        self.assertTrue(any(fragment in error for error in errors), (fragment, errors))

    def test_ready_release_passes_every_check(self):
        passed, errors = self.plan()
        self.assertEqual(errors, [])
        self.assertEqual(len([line for line in passed if not line.startswith('note: ')]), 9, passed)

    def test_wrong_marketing_version_or_unadvanced_version_fails(self):
        self.assert_fails('MARKETING_VERSION is', version='1.0.2')
        self.assert_fails('1.0.0 does not advance beyond v1.0.0', version='1.0.0')

    def test_build_number_must_increase(self):
        self.commit(version='1.0.1', build=3, changelog='## [1.0.1] - 2026-10-02\n')
        self.assert_fails('CURRENT_PROJECT_VERSION 3 is not greater')

    def test_changelog_needs_one_dated_heading_and_no_leftover_unreleased_entries(self):
        for changelog, fragment in (
            ('## [Unreleased]\n\n- Fix.\n', "'## [1.0.1] - YYYY-MM-DD' heading"),
            ('## [1.0.1]\n\n- Fix.\n', "'## [1.0.1] - YYYY-MM-DD' heading"),
            ('## [1.0.1] - 2026-13-45\n', "'## [1.0.1] - YYYY-MM-DD' heading"),
            ('## [Unreleased]\n\n### Fixed\n- Late fix.\n\n## [1.0.1] - 2026-10-02\n', '[Unreleased] still has 1 entry'),
        ):
            with self.subTest(changelog=changelog):
                self.commit(version='1.0.1', build=4, changelog=changelog)
                self.assert_fails(fragment)

    def test_heading_dated_other_than_today_is_reported_without_failing(self):
        passed, errors = guard.validate_plan(self.repo, '1.0.1', 'v1.0.0', today=datetime.date(2026, 10, 3))
        self.assertEqual(errors, [])
        self.assertIn('note: the 1.0.1 heading is dated 2026-10-02, not today (UTC)', passed)

    def test_tag_may_be_absent_or_at_head_but_never_elsewhere(self):
        self.git('tag', 'v1.0.1')
        self.git('push', '-q', 'origin', 'v1.0.1')
        self.assertEqual(self.plan()[1], [])
        self.git('tag', '-d', 'v1.0.1')
        self.git('tag', '-a', 'v1.0.1', '-m', 'wrong', self.previous)
        self.assert_fails('v1.0.1 already exists (local)')
        self.git('tag', '-d', 'v1.0.1')
        self.git('push', '-q', '--force', 'origin', f'{self.previous}:refs/tags/v1.0.1')
        self.assert_fails('v1.0.1 already exists (remote)')

    def test_bundle_identifier_change_fails(self):
        self.commit(version='1.0.1', build=4, changelog='## [1.0.1] - 2026-10-02\n',
                    tests_identifier='io.stenoapp.other.tests')
        self.assert_fails('Release bundle identifiers changed')

    def test_an_identifier_only_another_configuration_builds_passes(self):
        self.commit(version='1.0.1', build=4, changelog='## [1.0.1] - 2026-10-02\n',
                    configs=ACCEPTANCE_CONFIGS)
        passed, errors = self.plan()
        self.assertEqual(errors, [])
        self.assertIn('Release bundle identifiers are unchanged from v1.0.0', passed)

    def test_a_release_override_of_the_shipped_identifier_fails(self):
        self.commit(version='1.0.1', build=4, changelog='## [1.0.1] - 2026-10-02\n',
                    configs=ACCEPTANCE_CONFIGS + '\n        Release:\n          PRODUCT_BUNDLE_IDENTIFIER: io.stenoapp.renamed')
        self.assert_fails("['io.stenoapp.renamed', 'io.stenoapp.steno.tests']")

    def test_entitlement_change_requires_explicit_acknowledgement(self):
        self.commit(version='1.0.1', build=4, changelog='## [1.0.1] - 2026-10-02\n',
                    entitlements=ENTITLEMENTS.replace('<true/>', '<false/>'))
        self.assert_fails('pass --accept-entitlements-change')
        passed, errors = self.plan(accept_entitlements_change=True)
        self.assertEqual(errors, [])
        self.assertIn('note: distribution entitlements changed from v1.0.0; acknowledged', passed)

    def test_checks_read_the_commit_not_the_working_tree(self):
        (self.repo / 'project.yml').write_text(PROJECT.format(version='9.9.9', build=1, tests_identifier='x', configs=''))
        (self.repo / 'CHANGELOG.md').write_text('## [Unreleased]\n\n- Uncommitted.\n')
        self.assertEqual(self.plan()[1], [])

    def test_missing_previous_tag_or_malformed_input_fails_before_checking(self):
        for version, previous, fragment in (('1.0.1', 'v0.9.0', 'not available locally'),
                                            ('v1.0.1', 'v1.0.0', 'stable X.Y.Z'),
                                            ('1.0.1', '1.0.0', 'stable vX.Y.Z tag')):
            with self.subTest(version=version, previous=previous), self.assertRaisesRegex(ValueError, fragment):
                self.plan(version=version, previous=previous)

    def test_command_lists_every_failure_and_exits_nonzero(self):
        self.commit(version='1.0.1', build=3, changelog='## [Unreleased]\n\n- Fix.\n')
        result = subprocess.run([sys.executable, str(ROOT / 'scripts/ci/release-guard.py'), 'plan', '1.0.1',
                                 '--repo', str(self.repo), '--previous-tag', 'v1.0.0'],
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('ok: MARKETING_VERSION is 1.0.1', result.stdout)
        self.assertEqual(result.stdout.count('FAIL: '), 3, result.stdout)
        self.assertIn('3 release plan check(s) failed', result.stderr)

    def test_latest_release_lookup_is_unauthenticated_unless_a_token_is_present(self):
        response = mock.MagicMock()
        response.__enter__.return_value = io.StringIO(json.dumps({'tag_name': 'v1.0.0'}))
        with mock.patch.dict(guard.os.environ, {}, clear=True), \
                mock.patch.object(guard.urllib.request, 'urlopen', return_value=response) as urlopen:
            self.assertEqual(guard.latest_release_tag('owner/repo'), 'v1.0.0')
        request = urlopen.call_args.args[0]
        self.assertEqual(request.full_url, 'https://api.github.com/repos/owner/repo/releases/latest')
        self.assertIsNone(request.get_header('Authorization'))
        with mock.patch.object(guard.urllib.request, 'urlopen', side_effect=guard.urllib.error.URLError('offline')), \
                self.assertRaisesRegex(ValueError, '--previous-tag'):
            guard.latest_release_tag('owner/repo')
        with self.assertRaises(ValueError):
            guard.latest_release_tag('owner/repo; echo injected')

    def test_checked_entitlements_are_the_ones_the_distribution_build_signs_with(self):
        self.assertIn(f'DIST_ENTITLEMENTS="$REPO_ROOT/{guard.DISTRIBUTION_ENTITLEMENTS}"',
                      (ROOT / 'scripts/release-dmg.sh').read_text())


class ReleaseIdentifierTests(unittest.TestCase):
    """The repository's own project.yml: what Release builds, read the way the guard reads it."""

    def test_the_acceptance_identifier_is_never_built_by_release(self):
        project = (ROOT / 'project.yml').read_text()
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER: io.stenoapp.steno.acceptance', project)
        identifiers = guard.release_bundle_identifiers(project)
        self.assertEqual(identifiers, ['io.stenoapp.steno', 'io.stenoapp.steno.tests'])
        self.assertNotIn('io.stenoapp.steno.acceptance', identifiers)

    def test_an_identifier_outside_a_target_setting_is_still_counted(self):
        project = 'settings:\n  base:\n    PRODUCT_BUNDLE_IDENTIFIER: io.example.project\n'
        self.assertEqual(guard.release_bundle_identifiers(project), ['io.example.project'])


if __name__ == '__main__':
    unittest.main()
