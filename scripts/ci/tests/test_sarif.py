"""Code scanning completion must not be confused with a clean severity gate."""

from copy import deepcopy
import importlib.util
import json
import subprocess
import sys
from pathlib import Path
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location('sarif_gate', Path(__file__).parents[1] / 'check-sarif.py')
GATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GATE)
CATEGORY = '/language:swift'
DOCUMENT = {
    'version': '2.1.0',
    'runs': [{
        'automationDetails': {'id': CATEGORY + '/'},
        'tool': {'driver': {'name': 'CodeQL', 'rules': [
            {'id': 'swift/test-rule', 'properties': {'security-severity': '8.1', 'tags': ['security']}}
        ]}},
        'invocations': [{'executionSuccessful': True}],
        'results': [],
    }],
}


class SarifGateTests(unittest.TestCase):
    def setUp(self):
        self.document = deepcopy(DOCUMENT)
        self.run = self.document['runs'][0]
        self.rule = self.run['tool']['driver']['rules'][0]

    def finding(self, **extra):
        self.run['results'].append({'ruleId': 'swift/test-rule', 'ruleIndex': 0, **extra})

    def test_clean_completed_scan_passes(self):
        self.assertEqual(GATE.inspect_sarif(self.document, CATEGORY), [])

    def test_high_critical_and_suppressed_findings_block(self):
        for severity in ('7.0', '8.9', '9.0', '10'):
            self.rule['properties']['security-severity'] = severity
            self.run['results'] = []
            self.finding(suppressions=[{'kind': 'external', 'status': 'accepted'}], baselineState='unchanged')
            self.assertEqual(len(GATE.inspect_sarif(self.document, CATEGORY)), 1)

    def test_blocking_output_preserves_location_and_escapes_scanner_text(self):
        self.finding(
            locations=[{'physicalLocation': {
                'artifactLocation': {'uri': 'vendor/runtime.cpp'},
                'region': {'startLine': 42, 'startColumn': 9},
            }}],
            message={'text': 'Allocation failed\nsecond line'},
        )
        finding, = GATE.inspect_sarif(self.document, CATEGORY)
        context = json.loads(finding[finding.index('{'):])
        self.assertEqual(context['locations'][0]['uri'], 'vendor/runtime.cpp')
        self.assertEqual(context['locations'][0]['line'], 42)
        self.assertEqual(context['locations'][0]['column'], 9)
        self.assertEqual(context['message']['text'], 'Allocation failed\nsecond line')
        self.assertNotIn('\n', finding)

    def test_blocking_output_resolves_indexed_artifact_location(self):
        self.run['artifacts'] = [{'location': {'uri': 'vendor/indexed.cpp'}}]
        self.finding(locations=[{'physicalLocation': {
            'artifactLocation': {'index': 0}, 'region': {'startLine': 7},
        }}])
        finding, = GATE.inspect_sarif(self.document, CATEGORY)
        self.assertIn('vendor/indexed.cpp', finding)

    def test_medium_finding_remains_available_without_blocking(self):
        self.rule['properties']['security-severity'] = '6.9'
        self.finding()
        self.assertEqual(GATE.inspect_sarif(self.document, CATEGORY), [])

    def test_current_codeql_pack_grouped_output_is_resolved(self):
        self.run['tool']['driver'] = {'name': 'CodeQL command-line toolchain'}
        self.run['tool']['extensions'] = [{'name': 'codeql/swift-queries', 'rules': [self.rule]}]
        self.run['results'] = [{'rule': {'id': 'swift/test-rule', 'index': 0, 'toolComponent': {'index': 0, 'name': 'codeql/swift-queries'}}}]
        self.assertEqual(len(GATE.inspect_sarif(self.document, CATEGORY)), 1)
        self.run['results'][0]['rule']['toolComponent']['index'] = 1
        with self.assertRaises(GATE.ScanError):
            GATE.inspect_sarif(self.document, CATEGORY)

    def test_empty_rule_coverage_cannot_claim_clean_scan(self):
        self.run['tool']['driver']['rules'] = []
        with self.assertRaises(GATE.ScanError):
            GATE.inspect_sarif(self.document, CATEGORY)

    def test_nonsecurity_error_blocks(self):
        self.rule['properties'] = {}
        self.finding(level='error')
        self.assertTrue(GATE.inspect_sarif(self.document, CATEGORY))

    def test_missing_or_wrong_tool_category_results_fail(self):
        invalid = [
            {}, {'version': '2.1.0', 'runs': []},
            {**self.document, 'version': '1.0.0'},
        ]
        for document in invalid:
            with self.assertRaises(GATE.ScanError):
                GATE.inspect_sarif(document, CATEGORY)
        for field, replacement in [('results', None), ('automationDetails', {}), ('tool', {'driver': {'name': 'Other', 'rules': []}})]:
            document = deepcopy(DOCUMENT)
            document['runs'][0][field] = replacement
            with self.assertRaises(GATE.ScanError):
                GATE.inspect_sarif(document, CATEGORY)
        with self.assertRaises(GATE.ScanError):
            GATE.inspect_sarif(self.document, '/language:actions')

    def test_rule_index_and_identity_must_resolve(self):
        for result in ({'ruleId': 'unknown'}, {'ruleIndex': 9}, {'ruleIndex': -1}, {'ruleIndex': True}, {'ruleId': 'unknown', 'ruleIndex': 0}):
            self.run['results'] = [result]
            with self.subTest(result=result), self.assertRaises(GATE.ScanError):
                GATE.inspect_sarif(self.document, CATEGORY)

    def test_invalid_or_missing_security_severity_fails(self):
        self.finding()
        for severity in ('NaN', 'Infinity', 'invalid', -1, 11, True, None):
            self.rule['properties']['security-severity'] = severity
            with self.subTest(severity=severity), self.assertRaises(GATE.ScanError):
                GATE.inspect_sarif(self.document, CATEGORY)

    def test_incomplete_invocation_fails(self):
        for invocation in ({}, {'executionSuccessful': False}, {'executionSuccessful': True, 'toolExecutionNotifications': [{'level': 'error'}]}):
            self.run['invocations'] = [invocation]
            with self.assertRaises(GATE.ScanError):
                GATE.inspect_sarif(self.document, CATEGORY)

    def test_a_scan_that_does_not_say_it_finished_fails(self):
        self.run['invocations'] = []
        with self.assertRaises(GATE.ScanError):
            GATE.inspect_sarif(self.document, CATEGORY)
        del self.run['invocations']
        with self.assertRaises(GATE.ScanError):
            GATE.inspect_sarif(self.document, CATEGORY)

    def test_an_execution_error_says_what_went_wrong(self):
        self.run['invocations'] = [{'executionSuccessful': True, 'toolExecutionNotifications': [
            {'level': 'error', 'message': {'text': 'Extraction failed in engine/src/a.cpp'}}]}]
        with self.assertRaisesRegex(GATE.ScanError, 'Extraction failed in engine/src/a.cpp'):
            GATE.inspect_sarif(self.document, CATEGORY)

    def test_missing_or_malformed_file_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaises(GATE.ScanError):
                GATE.check_directory(root, CATEGORY)
            path = root / 'swift.sarif'
            path.write_text('{broken')
            with self.assertRaises(GATE.ScanError):
                GATE.check_directory(root, CATEGORY)
            path.write_text(json.dumps(DOCUMENT))
            self.assertEqual(GATE.check_directory(root, CATEGORY), [])


SCAN = '/language:c-cpp-source'
SOURCE = """int main(int argc, char ** argv) {
    path = argv[1];
    other = argv[2];
    open_file(path);
}
"""


class ReviewedFindingTests(unittest.TestCase):
    """A review covers one finding in one piece of code, and nothing that changes it."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-reviewed-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        (self.root / 'scan').mkdir()
        self.source = self.root / 'engine/main.cpp'
        self.source.parent.mkdir()
        self.source.write_text(SOURCE)
        self.document = {'version': '2.1.0', 'runs': [{
            'automationDetails': {'id': SCAN + '/'},
            'invocations': [{'executionSuccessful': True}],
            'tool': {'driver': {'name': 'CodeQL', 'rules': [
                {'id': name, 'properties': {'security-severity': '7.5', 'tags': ['security']}} for name in ('cpp/path-injection', 'cpp/other')]}},
            'results': [self.finding()]}]}
        self.results = self.document['runs'][0]['results']
        self.entry = {'id': 'local-path', 'scans': [SCAN], 'rule': 'cpp/path-injection',
                      'at': {'file': 'engine/main.cpp', 'line': 'open_file(path);', 'text': 'path'},
                      'from': [{'file': 'engine/main.cpp', 'line': 'int main(int argc, char ** argv) {', 'text': 'argv'}],
                      'reason': 'Only its own app starts it.', 'depends_on': ['engine/main.cpp']}
        self.record = {'every_reason_depends_on': ['engine/'], 'findings': [self.entry]}

    @staticmethod
    def location(line, start, end, uri='engine/main.cpp', **region):
        return {'physicalLocation': {'artifactLocation': {'uri': uri, 'uriBaseId': '%SRCROOT%'},
                                     'region': {'startLine': line, 'startColumn': start, 'endColumn': end, **region}}}

    def finding(self, down=0, uri='engine/main.cpp'):
        steps = [self.location(1 + down, 28, 32, uri), self.location(2 + down, 12, 16, uri), self.location(4 + down, 15, 19, uri)]
        return {'ruleId': 'cpp/path-injection', 'locations': [steps[-1]],
                'codeFlows': [{'threadFlows': [{'locations': [{'location': step} for step in steps]}]}]}

    def check(self, category=SCAN):
        (self.root / 'scan/result.sarif').write_text(json.dumps(self.document))
        (self.root / 'reviews.json').write_text(json.dumps(self.record))
        self.reviewed = []
        return GATE.check_directory(self.root / 'scan', category, self.root / 'reviews.json', self.root, self.reviewed)

    def assert_blocked(self, fragment=''):
        try:
            blocked = self.check()
        except GATE.ScanError as error:
            blocked = [str(error)]
        self.assertTrue(blocked, 'the review was applied')
        self.assertIn(fragment, '\n'.join(blocked))

    def test_a_reviewed_finding_passes_and_is_shown_with_its_reason(self):
        self.assertEqual(self.check(), [])
        self.assertEqual(len(self.reviewed), 1)
        self.assertIn('local-path', self.reviewed[0])
        self.assertIn('Only its own app starts it.', self.reviewed[0])

    def test_code_that_only_moved_keeps_its_review(self):
        self.source.write_text('// one\n// two\n' + SOURCE)
        self.results[:] = [self.finding(down=2)]
        self.assertEqual(self.check(), [])

    def test_another_route_from_the_same_place_keeps_its_review(self):
        # The reason is about who chooses the value and what is opened, not the lines between.
        del self.results[0]['codeFlows'][0]['threadFlows'][0]['locations'][1]
        self.assertEqual(self.check(), [])

    def test_changed_code_needs_a_new_review(self):
        for old, new in (('open_file(path);', 'open_file(path, 1);'), ('open_file(path);', 'exec_file(path);'),
                         ('int argc, char ** argv', 'int count, char ** argv')):
            with self.subTest(new=new):
                changed = SOURCE.replace(old, new)
                self.source.write_text(changed)
                finding = self.finding()
                if 'count' in new:
                    finding['codeFlows'][0]['threadFlows'][0]['locations'][0]['location'] = self.location(1, 29, 33)
                self.results[:] = [finding]
                self.assert_blocked('local-path is gone or has changed')

    def test_the_same_line_elsewhere_was_not_reviewed(self):
        self.source.write_text(SOURCE + SOURCE)
        self.entry['at']['copy'] = '1 of 2'
        self.entry['from'][0]['copy'] = '1 of 2'
        self.assertEqual(self.check(), [])
        self.results[:] = [self.finding(down=5)]
        self.assert_blocked('local-path is gone or has changed')
        self.results[:] = [self.finding()]
        self.source.write_text(SOURCE * 3)
        self.assert_blocked('local-path is gone or has changed')

    def test_another_source_rule_or_marked_text_needs_a_new_review(self):
        changes = {
            'one more source': lambda f: f['codeFlows'].append({'threadFlows': [{'locations': [{'location': self.location(3, 13, 17)}]}]}),
            'one more thread': lambda f: f['codeFlows'][0]['threadFlows'].append({'locations': [{'location': self.location(3, 13, 17)}]}),
            'another source': lambda f: f['codeFlows'][0]['threadFlows'][0]['locations'].pop(0),
            'no source': lambda f: f.pop('codeFlows'),
            'another rule': lambda f: f.update(ruleId='cpp/other'),
            'another marked text': lambda f: f['locations'].__setitem__(0, self.location(4, 5, 14)),
        }
        for name, change in changes.items():
            with self.subTest(change=name):
                self.results[:] = [self.finding()]
                change(self.results[0])
                self.assert_blocked('local-path is gone or has changed')

    def test_a_finding_beside_the_reviewed_one_still_blocks(self):
        other = self.finding()
        other['ruleId'] = 'cpp/other'
        for extra in (other, self.finding()):
            self.results[:] = [self.finding(), extra]
            blocked = self.check()
            self.assertEqual((len(blocked), len(self.reviewed)), (1, 1))

    def test_a_reviewed_finding_that_disappears_blocks(self):
        self.results.clear()
        self.assert_blocked('local-path is gone or has changed')

    def test_a_mark_in_the_scan_itself_changes_nothing(self):
        self.record['findings'] = []
        self.results[0]['suppressions'] = [{'kind': 'external', 'status': 'accepted'}]
        self.assert_blocked()

    def test_a_place_that_cannot_be_read_exactly_blocks(self):
        for uri in ('engine/../engine/main.cpp', '/engine/main.cpp', 'engine/missing.cpp', 'engine/main%2ecpp', './engine/main.cpp'):
            with self.subTest(uri=uri):
                self.results[:] = [self.finding(uri=uri)]
                self.assert_blocked('cannot be compared')
        for region in ({'endLine': 5}, {'startLine': 0}, {'startLine': 99}, {'startColumn': None}, {'startColumn': 90, 'endColumn': 95}):
            with self.subTest(region=region):
                self.results[:] = [self.finding()]
                self.results[0]['locations'] = [self.location(4, 15, 19, **region) if not set(region) & {'startLine', 'startColumn'}
                                                else {'physicalLocation': {'artifactLocation': {'uri': 'engine/main.cpp'},
                                                                           'region': {'startLine': 4, 'startColumn': 15, 'endColumn': 19, **region}}}]
                self.assert_blocked('cannot be compared')
        self.results[:] = [self.finding()]
        self.results[0]['locations'] *= 2
        self.assert_blocked('exactly one location')
        self.results[:] = [self.finding()]
        self.results[0]['locations'][0]['physicalLocation']['artifactLocation']['uriBaseId'] = '/tmp'
        self.assert_blocked('unsupported URI base')

    def test_a_linked_source_blocks(self):
        real = self.root / 'real.cpp'
        self.source.rename(real)
        self.source.symlink_to(real)
        self.assert_blocked('symlink')

    def test_an_indexed_file_must_agree_with_the_named_one(self):
        self.document['runs'][0]['artifacts'] = [{'location': {'uri': 'engine/main.cpp'}}, {'location': {'uri': 'engine/other.cpp'}}]
        artifact = self.results[0]['locations'][0]['physicalLocation']['artifactLocation']
        artifact['index'] = 0
        self.assertEqual(self.check(), [])
        artifact['index'] = 1
        self.assert_blocked('disagree')

    def test_the_scan_with_a_build_finds_the_engine_under_its_long_name(self):
        name = f'vendor/whisper.cpp/build-steno/patched-source/{"a" * 40}-{"b" * 64}/source/main.cpp'
        (self.root / name).parent.mkdir(parents=True)
        self.source.rename(self.root / name)
        self.results[:] = [self.finding(uri=name)]
        self.document['runs'][0]['automationDetails']['id'] = '/language:c-cpp/'
        self.entry['scans'] = ['/language:c-cpp']
        self.assertEqual(self.check('/language:c-cpp'), [])

    def test_a_review_counts_only_for_the_scans_it_names(self):
        self.entry['scans'] = ['/language:c-cpp']
        self.assertEqual((len(self.check()), self.reviewed), (1, []))
        self.results.clear()
        self.assertEqual(self.check(), [])

    def test_a_malformed_record_accepts_nothing(self):
        good = deepcopy(self.record)
        changes = {
            'missing reason': lambda e: e.pop('reason'), 'empty reason': lambda e: e.update(reason=' '), 'extra field': lambda e: e.update(note='x'),
            'no scan': lambda e: e.update(scans=[]), 'unknown scan': lambda e: e.update(scans=['/language:swift']), 'files to watch that are no list': lambda e: e.update(depends_on='engine/main.cpp'),
            'path that climbs': lambda e: e.update(depends_on=['../main.cpp']), 'place without text': lambda e: e['at'].pop('text'),
        }
        for name, change in changes.items():
            with self.subTest(change=name):
                self.record = deepcopy(good)
                change(self.record['findings'][0])
                with self.assertRaises(GATE.ScanError):
                    self.check()
        for second in (dict(self.entry), {**self.entry, 'id': 'another-name'}):
            self.record = {**good, 'findings': [good['findings'][0], second]}
            with self.assertRaisesRegex(GATE.ScanError, 'the same'):
                self.check()
        for shared in ([], 'engine/', ['../engine/'], ['/'], [1]):
            self.record = {**good, 'every_reason_depends_on': shared}
            with self.subTest(shared=shared), self.assertRaises(GATE.ScanError):
                self.check()
        for text in ('{"every_reason_depends_on": ["engine/"], "findings": [], "findings": []}', '{"findings": []}', '[]', 'not json', '{"every_reason_depends_on": ["engine/"], "findings": [], "approved": true}'):
            (self.root / 'reviews.json').write_text(text)
            with self.subTest(text=text), self.assertRaises(GATE.ScanError):
                GATE.check_directory(self.root / 'scan', SCAN, self.root / 'reviews.json', self.root, [])

    def test_only_the_cpp_scans_take_reviews(self):
        self.document['runs'][0]['automationDetails']['id'] = '/language:swift/'
        with self.assertRaises(GATE.ScanError):
            self.check('/language:swift')

    def test_command_reports_each_case(self):
        def run():
            self.check()
            return subprocess.run([sys.executable, str(Path(GATE.__file__)), '--directory', str(self.root / 'scan'), '--category', SCAN,
                                   '--reviewed-findings', str(self.root / 'reviews.json'), '--source-root', str(self.root)], capture_output=True, text=True)
        result = run()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('reviewed finding: local-path', result.stdout)
        self.results.append(self.finding())
        self.assertEqual(run().returncode, 1)

    def test_the_recorded_findings_match_the_code_in_this_repository(self):
        root = Path(__file__).resolve().parents[3]
        record = json.loads((root / 'scripts/ci/reviewed-findings.json').read_text())
        entries = GATE.read_reviews(record)
        for path in record['every_reason_depends_on']:
            self.assertTrue((root / path).is_dir() if path.endswith('/') else (root / path).is_file(), f'{path} is gone')
        listed = (root / 'scripts/ci/cpp-scan-files.txt').read_text().split()
        for entry in entries:
            for path in entry['depends_on']:
                self.assertTrue((root / path).is_file(), f'{entry["id"]} depends on {path}, which is gone')
            for place in (entry['at'], *entry['from']):
                if place['file'].startswith('engine/'):
                    if SCAN in entry['scans']:
                        self.assertIn(place['file'], listed)
                    continue
                lines = [line.strip() for line in (root / place['file']).read_text().splitlines()]
                self.assertEqual(lines.count(place['line']), int(place.get('copy', '1 of 1').split()[-1]), place)
                self.assertIn(place['text'], place['line'])


if __name__ == '__main__':
    unittest.main()
