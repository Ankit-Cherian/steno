"""A guard for a past bug can't be renamed or removed unnoticed."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('check_past_bugs', ROOT / 'scripts/ci/check-past-bugs.py')
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)

FILES = {
    'StenoTests/SaveTests.swift': '@Suite struct Saving {\n    @Test("A save lasts", arguments: [1, 2])\n    func saveLasts(n: Int) {}\n    func helper() {}\n}\n',
    'StenoKit/Tests/StenoKitTests/LooseTests.swift': '@Test func onItsOwn() {}\n',
    'scripts/ci/code-rules.toml': "[[rule]]\nid = 'strict'\n[[rule]]\nid = 'mild'\nlevel = 'note'\n",
    'scripts/ci/tests/test_scripts.py': 'def test_it():\n    pass\n',
    'scripts/ci/used.sh': '', 'scripts/ci/unused.sh': '', 'scripts/ci/all.sh': 'bash scripts/ci/used.sh\n',
}


class PastBugs(unittest.TestCase):
    def gone(self, guards, bug='A save was lost'):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, text in {**FILES, 'scripts/ci/past-bugs.json': json.dumps({'B001': {'bug': bug, 'checks': guards}})}.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(text)
            return CHECK.problems(root)[1]

    def test_a_guard_that_exists_is_found(self):
        self.assertEqual(self.gone(['Saving', 'Saving/saveLasts', 'SaveTests/saveLasts', 'LooseTests/onItsOwn', 'rule:strict',
                                    'test_scripts.py/test_it', 'scripts/ci/used.sh']), [])

    def test_a_guard_that_is_gone_is_named(self):
        for guard in ('Saving/saveGone', 'Saving/helper', 'Saving/', 'Gone', 'Gone/saveLasts', 'rule:gone', 'rule:mild', 'test_scripts.py/test_gone',
                      'test_gone.py', 'scripts/ci/unused.sh', 'scripts/ci/gone.sh'):
            with self.subTest(guard=guard):
                self.assertEqual(self.gone([guard]), [f'B001 (A save was lost) was caught by {guard}, which is gone. Name what catches it now.'])

    def test_a_bug_without_a_guard_is_named(self):
        self.assertEqual(self.gone([]), ['B001 has no check.'])

    def test_a_bug_nobody_can_understand_is_named(self):
        self.assertEqual(self.gone(['Saving'], bug=' '), ['B001 does not say what went wrong.'])


if __name__ == '__main__':
    unittest.main()
