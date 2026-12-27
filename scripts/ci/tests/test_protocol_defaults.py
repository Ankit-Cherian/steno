"""An empty function that only a protocol's extension has is the one Swift calls, whatever the type wrote for itself."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]


def body(text, start):
    depth = 0
    for position in range(start, len(text)):
        depth += {'{': 1, '}': -1}.get(text[position], 0)
        if depth == 0:
            return text[start:position + 1]
    raise ValueError('a brace is never closed')


def hidden_defaults(sources):
    declared, found = {}, []
    for text in sources:
        for match in re.finditer(r'\bprotocol (\w+)[^{]*\{', text):
            declared[match[1]] = body(text, match.end() - 1)
    for text in sources:
        for match in re.finditer(r'\bextension (\w+)[^{]*\{', text):
            if match[1] not in declared:
                continue
            members = body(text, match.end() - 1)
            empty = re.findall(r'\bfunc (\w+)[^{}]*\{\s*\}', members)
            empty += re.findall(r'\bvar (\w+)[^{}]*\{(?:[^{}]*\{[^{}]*\})*?[^{}]*\bset\s*\{\s*\}', members)
            found += [f'{match[1]}.{name}' for name in empty if not re.search(rf'\b(?:func|var) {name}\b', declared[match[1]])]
    return found


class ProtocolDefaults(unittest.TestCase):
    def test_it_finds_one(self):
        self.assertEqual(hidden_defaults(['''
            protocol Panel { func hide(); var onUndo: (() -> Void)? { get set } }
            extension Panel {
                func hide() {}
                func updateLevel(_: Float) {}
                var onUndo: (() -> Void)? { get { nil } set {} }
                var onCopy: (() -> Void)? { get { nil } set {} }
                func both() { hide() }
            }''']), ['Panel.updateLevel', 'Panel.onCopy'])

    def test_every_empty_default_is_asked_for_by_its_protocol(self):
        files = [path for folder in ('Steno', 'StenoKit/Sources') for path in (ROOT / folder).rglob('*.swift')]
        text = [re.sub(r'(?m)//.*$', '', path.read_text()) for path in files]
        self.assertTrue(any('protocol OverlayPresenter' in each for each in text))
        self.assertEqual(hidden_defaults(text), [], 'write it in the protocol too, or a type that has its own is never called')


if __name__ == '__main__':
    unittest.main()
