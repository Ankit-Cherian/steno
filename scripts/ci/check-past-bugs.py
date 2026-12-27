#!/usr/bin/env python3
"""Every past bug keeps the check that catches it.

past-bugs.json lists the bugs, each with what a person saw and with what turns
red when it comes back: a test, a code rule or a script. A renamed or removed
check has to be replaced there, so a guard can't disappear unnoticed.

  Suite/function or File/function   a Swift test
  rule:id                           a rule in code-rules.toml
  test_file.py/test_name            a test of the CI scripts
  scripts/...                       a script that the checks run
"""
import json
from pathlib import Path
import re
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[2]
SWIFT_TESTS = ('StenoTests', 'StenoKit/Tests')
TYPE = re.compile(r'\b(?:struct|class|enum|actor|extension)\s+(\w+)')
TEST = re.compile(r'@Test\b(?:(?!\bfunc\b)[\s\S])*?\bfunc\s+`?(\w+)')


def swift_tests(root):
    """The names under which a Swift test can be listed: its file, and each type in that file."""
    names = {}
    for folder in SWIFT_TESTS:
        for path in (root / folder).rglob('*.swift'):
            source = path.read_text()
            for owner in {path.stem, *TYPE.findall(source)}:
                names.setdefault(owner, set()).update(TEST.findall(source))
    return names


def exists(guard, root, tests, rules, run):
    if guard.startswith('rule:'):
        return guard[5:] in rules
    if guard.startswith('scripts/'):
        return (root / guard).is_file() and Path(guard).name in run
    owner, slash, name = guard.partition('/')
    if slash and not name:
        return False
    if owner.endswith('.py'):
        path = root / 'scripts/ci/tests' / owner
        return path.is_file() and (not name or re.search(rf'\b(?:def|class) {re.escape(name)}\b', path.read_text()) is not None)
    return bool(tests.get(owner)) and (not name or name in tests[owner])


def problems(root):
    listed = json.loads((root / 'scripts/ci/past-bugs.json').read_text())
    rules = {rule['id'] for rule in tomllib.loads((root / 'scripts/ci/code-rules.toml').read_text())['rule'] if rule.get('level') != 'note'}
    callers = [*(root / 'scripts').glob('*.sh'), *(root / 'scripts/ci').glob('*.sh'), *(root / 'scripts/ci').glob('*.py'), *(root / '.github/workflows').glob('*.yml')]
    run = {name for path in callers for name in re.findall(r'[\w.-]+\.(?:sh|py)\b', path.read_text()) if name != path.name}
    tests, found = swift_tests(root), []
    for bug, entry in listed.items():
        guards = entry['checks']
        if not entry['bug'].strip():
            found.append(f'{bug} does not say what went wrong.')
        if not guards:
            found.append(f'{bug} has no check.')
        found += [f'{bug} ({entry["bug"]}) was caught by {guard}, which is gone. Name what catches it now.' for guard in guards if not exists(guard, root, tests, rules, run)]
    return len(listed), found


def main():
    count, found = problems(ROOT)
    for problem in found:
        print(f'past-bugs.json: {problem}')
    print(f'{count} past bugs, {len(found)} without their check.')
    sys.exit(1 if found else 0)


if __name__ == '__main__':
    main()
