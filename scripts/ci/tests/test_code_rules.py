"""The code rules must read Swift as the compiler does and never let a number go stale."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CI = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('check_code_rules', CI / 'check-code-rules.py')
RULES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RULES)


def rule(**changes):
    return RULES.Rule({'id': 'no-nap', 'why': 'It waits.', 'instead': 'Await it.', 'files': ['Steno/*'], 'pattern': r'\bnap\(',
                       'bad': ['nap()'], 'good': ['wake()'], **changes})


class SplitTests(unittest.TestCase):
    def test_comments_strings_and_the_code_inside_strings_are_told_apart(self):
        for source, code, text in (
            ('a // nap()\nb', 'a \nb', ''),
            ('a /* x /* nap() */ y */ b', 'a  b', ''),
            ('f("nap()")', 'f("")', 'nap()'),
            (r'f("one \(nap("two")) three")', r'f("\(nap(""))")', 'one two three'),
            (r'f("\(a ? ")" : "(") // x")', r'f("\(a ? "" : "")")', ')( // x'),
            (r'"a\"nap()" + b', '"" + b', r'a\"nap()'),
            (r'#"a "quoted" \(nap()) \#(nap())"# + b', r'#"\#(nap())"# + b', r'a "quoted" \(nap()) '),
            ('"""\nnap() "x"\n// y\n""" + b', '"""\n\n\n""" + b', 'nap() "x"// y'),
            ('let url = "https://x.org" + nap()', 'let url = "" + nap()', 'https://x.org'),
        ):
            with self.subTest(source=source):
                parts = RULES.split(source)
                self.assertEqual([len(part) for part in parts], [len(source)] * 2)
                self.assertEqual([part.count('\n') for part in parts], [source.count('\n')] * 2)
                squeeze = lambda part: part.replace(' ', '').replace('\n', '')
                self.assertEqual(squeeze(parts[0]), squeeze(code))
                self.assertEqual(squeeze(parts[1]), squeeze(text))

    def test_every_swift_file_ends_outside_a_string_and_a_comment(self):
        # A file that is read wrong would hide everything after the mistake.
        root = CI.parents[1]
        for path in subprocess.check_output(['git', '-C', str(root), 'ls-files', '*.swift'], text=True).split('\n'):
            if path and (root / path).is_file():
                source = (root / path).read_text() + '\nendMarker()'
                self.assertTrue(RULES.split(source)[0].endswith('endMarker()'), path)


class CheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='steno-code-rules-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / 'Steno').mkdir()

    def check(self, source, **changes):
        (self.root / 'Steno/A.swift').write_text(source)
        return RULES.check(self.root, [rule(**changes)], ['Steno/A.swift', 'Other/B.swift'])[0]

    def test_a_new_use_is_refused_with_its_line_the_reason_and_the_way_out(self):
        self.assertEqual(self.check('wake()\n'), [])
        [problem] = self.check('wake()\nnap()\n')
        for part in ('Steno/A.swift:2', 'no-nap', 'It waits.', 'Await it.'):
            self.assertIn(part, problem)

    def test_a_number_must_match_exactly(self):
        self.assertEqual(self.check('nap()\nnap()\n', allowed={'Steno/A.swift': 2}), [])
        [more] = self.check('nap()\nnap()\nnap()\n', allowed={'Steno/A.swift': 2})
        self.assertIn('2 allowed', more)
        [fewer] = self.check('nap()\n', allowed={'Steno/A.swift': 2})
        self.assertIn('--lower', fewer)
        [gone] = self.check('wake()\n', allowed={'Steno/Old.swift': 1})
        self.assertIn('does not cover', gone)

    def test_numbers_are_brought_down_and_never_raised(self):
        text = ("[[rule]]\nid = 'other'\n\n[rule.allowed]\n'Steno/A.swift' = 3\n\n"
                "[[rule]]\nid = 'no-nap'\n\n[rule.allowed]\n'Steno/A.swift' = 3\n'Steno/B.swift' = 1\n'Steno/Gone.swift' = 2\n\n# Next\n[[rule]]\nid = 'last'\n")
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / 'Steno').mkdir()
            (Path(folder) / 'Steno/A.swift').write_text('nap()\n')
            (Path(folder) / 'Steno/B.swift').write_text('nap()\nnap()\n')
            nap = rule(allowed={'Steno/A.swift': 3, 'Steno/B.swift': 1, 'Steno/Gone.swift': 2})
            lowered = RULES.lower(Path(folder), [nap], ['Steno/A.swift', 'Steno/B.swift'], text)
            self.assertEqual(lowered, text.replace("'no-nap'\n\n[rule.allowed]\n'Steno/A.swift' = 3", "'no-nap'\n\n[rule.allowed]\n'Steno/A.swift' = 1")
                             .replace("'Steno/Gone.swift' = 2\n", ''))
            (Path(folder) / 'Steno/A.swift').write_text('')
            nap = rule(allowed={'Steno/A.swift': 3})
            emptied = RULES.lower(Path(folder), [nap], ['Steno/A.swift'], text.replace("'Steno/B.swift' = 1\n'Steno/Gone.swift' = 2\n", ''))
            self.assertIn("id = 'no-nap'\n\n\n# Next", emptied)

    def test_a_rule_that_covers_nothing_fails(self):
        [problem] = self.check('nap()\n', files=['Moved/*'])
        self.assertIn('covers no file', problem)

    def test_a_rule_chooses_code_text_or_both(self):
        for place, found in (('code', [1]), ('text', [2]), ('both', [1, 2])):
            bad = '"nap()"' if place == 'text' else 'nap()'
            source = 'nap()\n"nap()"\n// nap()\n'
            self.assertEqual(rule(**{'in': place, 'bad': [bad]}).hits(RULES.split(source), source), found)

    def test_a_rule_that_does_not_do_what_its_examples_say_is_refused(self):
        for changes in ({'bad': ['wake()']}, {'good': ['nap()']}, {'bad': []}, {'good': []}, {'in': 'comments'}, {'note': 'x'}, {'level': 'maybe'}, {'level': 'note', 'allowed': {'Steno/A.swift': 1}}, {'bad': ['// nap()']}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                rule(**changes)

    def test_a_note_refuses_nothing_and_shows_new_lines_only(self):
        def git(*arguments):
            subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'core.hooksPath=/dev/null', *arguments],
                           check=True, capture_output=True)
        source = self.root / 'Steno/A.swift'
        source.write_text('nap()\nwake()\n')
        git('init', '-q')
        git('add', '.')
        git('commit', '-qm', 'one')
        self.assertEqual(RULES.new_lines(self.root, ['Steno/A.swift']), {})
        git('update-ref', 'refs/remotes/origin/main', 'HEAD')
        source.write_text('nap()\nwake()\nnap()\n')
        (self.root / 'Steno/é.swift').write_text('nap()\n')
        paths = ['Steno/A.swift', 'Steno/é.swift']
        problems, notes = RULES.check(self.root, [rule(level='note')], paths, RULES.new_lines(self.root, paths))
        self.assertEqual(problems, [])
        self.assertEqual([note.split(': ')[0] for note in notes], ['Steno/A.swift:3', 'Steno/é.swift:1'])

    def test_the_command_reads_this_repository_and_new_files_too(self):
        def run(root):
            return subprocess.run([sys.executable, str(CI / 'check-code-rules.py'), '--root', str(root)], capture_output=True, text=True)
        result = run(CI.parents[1])
        self.assertEqual(result.returncode, 0, result.stderr)
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        (self.root / 'Steno/New.swift').write_text('dlclose(handle)\n')
        result = run(self.root)
        self.assertEqual(result.returncode, 1)
        self.assertIn('Steno/New.swift:1: unload-library', result.stderr)


if __name__ == '__main__':
    unittest.main()
