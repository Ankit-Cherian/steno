"""Draft creation receipts are verified without publishing or contacting GitHub."""
import contextlib
import copy
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock


def load(name):
    path = Path(__file__).resolve().parents[1] / (name + '.py')
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


publisher = load('release-publish')
REPOSITORY, VERSION, SHA = 'owner/repo', '1.0.0', 'a' * 40


class DraftDiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.assets_root = self.root / 'assets'
        self.assets_root.mkdir()
        filename = 'Steno-1.0.0.dmg'
        (self.assets_root / filename).write_bytes(b'test installer')
        digest = hashlib.sha256(b'test installer').hexdigest()
        (self.assets_root / 'SHA256SUMS').write_text(f'{digest}  {filename}\n')
        (self.assets_root / 'release-manifest.json').write_text(json.dumps({
            'version': VERSION, 'source_sha': SHA, 'tag': 'v' + VERSION,
            'asset': filename, 'sha256': digest, 'notarized': True,
            'architecture': 'arm64', 'minimum_macos': '13.0',
            'workflow_run': f'https://github.com/{REPOSITORY}/actions/runs/7'}))
        self.assets = publisher.validate_assets(self.assets_root, VERSION, SHA, REPOSITORY)
        self.receipt = {
            'id': 42, 'draft': True, 'prerelease': False,
            'tag_name': 'v' + VERSION, 'target_commitish': SHA,
            'html_url': 'https://github.com/owner/repo/releases/tag/v1.0.0',
            'body': 'Reviewed notes',
            'assets': [{'name': Path(path).name, 'state': 'uploaded',
                        'digest': 'sha256:' + hashlib.sha256(Path(path).read_bytes()).hexdigest()}
                       for path in self.assets],
        }
        self.output = self.root / 'output'
        self.env = {'GITHUB_REPOSITORY': REPOSITORY, 'RELEASE_VERSION': VERSION,
                    'RELEASE_SHA': SHA, 'RELEASE_ASSETS': str(self.assets_root),
                    'GITHUB_OUTPUT': str(self.output), 'RUNNER_TEMP': str(self.root)}

    def discover(self):
        return publisher.created_draft_receipt(REPOSITORY, VERSION, SHA, self.assets)

    def create(self):
        with mock.patch.object(publisher.sys, 'argv', ['release-publish.py']), contextlib.redirect_stdout(io.StringIO()):
            publisher.main()

    def test_later_page_draft_is_refetched_by_numeric_id(self):
        pages = [[{'tag_name': 'v0.2.0'}], [self.receipt]]
        with mock.patch.object(publisher.subprocess, 'check_output',
                               side_effect=[json.dumps(pages), json.dumps(self.receipt)]) as read:
            self.assertEqual(self.discover(), self.receipt)
        self.assertEqual(read.call_args_list[0].args[0], ['gh', 'api', '--paginate', '--slurp',
                         f'repos/{REPOSITORY}/releases?per_page=100'])
        self.assertEqual(read.call_args_list[1].args[0],
                         ['gh', 'api', f'repos/{REPOSITORY}/releases/42'])

    def test_absent_duplicate_and_published_matches_are_rejected(self):
        cases = [[[]], [[self.receipt], [self.receipt]],
                 [[dict(self.receipt, draft=False)]]]
        for pages in cases:
            with self.subTest(pages=pages), mock.patch.object(publisher.subprocess, 'check_output',
                    return_value=json.dumps(pages)) as read, self.assertRaises(ValueError):
                self.discover()
            self.assertEqual(read.call_count, 1)

    def test_invalid_ids_never_become_api_paths(self):
        for value in [True, False, 0, -1, '42', '../latest', 10**20]:
            with self.subTest(value=value), mock.patch.object(publisher.subprocess, 'check_output',
                    return_value=json.dumps([[dict(self.receipt, id=value)]])) as read, \
                    self.assertRaises(ValueError):
                self.discover()
            self.assertEqual(read.call_count, 1)

    def test_source_upload_and_digest_must_match_before_and_after_discovery(self):
        bad_digest = copy.deepcopy(self.receipt['assets'])
        bad_digest[0]['digest'] = 'sha256:' + '0' * 64
        uploading = copy.deepcopy(self.receipt['assets'])
        uploading[0]['state'] = 'new'
        for changes in [{'target_commitish': 'b' * 40}, {'prerelease': True},
                        {'draft': False}, {'assets': []},
                        {'assets': bad_digest}, {'assets': uploading}]:
            for stage in ['list', 'refetch']:
                changed = dict(self.receipt, **changes)
                listed = changed if stage == 'list' else self.receipt
                fetched = changed if stage == 'refetch' else self.receipt
                with self.subTest(changes=changes, stage=stage), \
                        mock.patch.object(publisher.subprocess, 'check_output',
                            side_effect=[json.dumps([[listed]]), json.dumps(fetched)]), \
                        self.assertRaises(ValueError):
                    self.discover()

    def test_refetch_rejects_changed_id_or_tag(self):
        for changes in [{'id': 43}, {'tag_name': 'v2.0.0'}]:
            with self.subTest(changes=changes), \
                    mock.patch.object(publisher.subprocess, 'check_output', side_effect=[
                        json.dumps([[self.receipt]]), json.dumps(dict(self.receipt, **changes))]), \
                    self.assertRaises(ValueError):
                self.discover()

    def test_a_new_draft_reports_its_exact_id_and_disk_image(self):
        summary = self.root / 'summary'
        with mock.patch.dict(publisher.os.environ, {**self.env, 'GITHUB_STEP_SUMMARY': str(summary)}), \
                mock.patch.object(publisher.subprocess, 'run') as create, \
                mock.patch.object(publisher.subprocess, 'check_output', side_effect=[
                    '[[]]', json.dumps([[self.receipt]]), json.dumps(self.receipt)]) as read:
            self.create()
        create.assert_called_once()
        command = create.call_args.args[0]
        self.assertEqual(command[:3], ['gh', 'release', 'create'])
        self.assertEqual(command[3], 'v' + VERSION)
        for flag in ('--verify-tag', '--draft'):
            self.assertIn(flag, command)
        for option, value in (('--repo', REPOSITORY), ('--target', SHA)):
            self.assertEqual(command[command.index(option) + 1], value)
        self.assertEqual(command[-3:], self.assets)
        digest = publisher.draft_digest(self.assets)
        self.assertEqual(self.output.read_text(), f'release_id=42\ndigest={digest}\n')
        self.assertIn(f'42:{digest}', summary.read_text())
        self.assertIn(hashlib.sha256(b'test installer').hexdigest(), summary.read_text())
        self.assertFalse(any('/releases/tags/' in str(call) for call in read.call_args_list))

    def test_creation_stops_without_retry_on_ambiguous_create_or_read_failure(self):
        for stage in ['create', 'listing', 'refetch', 'ambiguous']:
            self.output.write_text('')
            failure = subprocess.CalledProcessError(1, 'gh')
            responses = {'create': [], 'listing': [failure], 'refetch': [json.dumps([[self.receipt]]), failure],
                         'ambiguous': [json.dumps([[self.receipt, self.receipt]])]}[stage]
            with self.subTest(stage=stage), mock.patch.dict(publisher.os.environ, self.env), \
                    mock.patch.object(publisher.subprocess, 'run', side_effect=failure if stage == 'create' else None) as create, \
                    mock.patch.object(publisher.subprocess, 'check_output', side_effect=['[[]]', *responses]), \
                    self.assertRaises((ValueError, subprocess.CalledProcessError)):
                self.create()
            create.assert_called_once()
            self.assertEqual(self.output.read_text(), '')


if __name__ == '__main__':
    unittest.main()
