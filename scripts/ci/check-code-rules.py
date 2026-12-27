#!/usr/bin/env python3
"""Refuse code patterns that broke Steno before.

code-rules.toml holds the rules. Each one names the pattern, why it is refused,
and a good and a bad example, which run first. A file that still has the pattern
has an exact number there. More is refused, and so is fewer: then the number has
to go down with it, so that it can't be used up again later. --lower does that.
It never raises a number.

A rule with the level "note" often meets good code. It refuses nothing: its
hits are shown for the lines that are new since the branch left main.
"""
import argparse
import fnmatch
from pathlib import Path
import re
import subprocess
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[2]
RULES = Path(__file__).with_name('code-rules.toml')
OPENING = re.compile(r'(#*)("""|")')


def split(source):
    """The source twice, each as long as the original: code alone, and the text of
    its string literals alone. Comments are in neither. Code inside an
    interpolation counts as code."""
    code, text = [], []

    def put(piece, target):
        blank = re.sub(r'[^\n]', ' ', piece)
        code.append(piece if target is code else blank)
        text.append(piece if target is text else blank)

    def walk(at, closing):
        depth = 0
        while at < len(source):
            if source.startswith('//', at):
                end = source.find('\n', at)
                end = len(source) if end < 0 else end
                put(source[at:end], None)
                at = end
            elif source.startswith('/*', at):
                end, level = at + 2, 1
                while end < len(source) and level:
                    mark = source[end:end + 2]
                    level += {'/*': 1, '*/': -1}.get(mark, 0)
                    end += 2 if mark in ('/*', '*/') else 1
                put(source[at:end], None)
                at = end
            elif literal := OPENING.match(source, at):
                at = string(at, literal)
            else:
                if closing:
                    depth += {'(': 1, ')': -1}.get(source[at], 0)
                    if depth < 0:
                        return at
                put(source[at], code)
                at += 1
        return at

    def string(at, literal):
        hashes, quotes = literal.groups()
        put(literal.group(), code)
        at = literal.end()
        while at < len(source):
            if source.startswith(quotes + hashes, at):
                put(quotes + hashes, code)
                return at + len(quotes + hashes)
            if source.startswith('\\' + hashes, at):
                after = at + 1 + len(hashes)
                if source.startswith('(', after):
                    put(source[at:after + 1], code)
                    at = walk(after + 1, True)
                    put(source[at:at + 1], code)
                    at += 1
                    continue
                put(source[at:after + 1], text)
                at = after + 1
            elif source[at] == '\n' and quotes == '"':
                return at
            else:
                put(source[at], text)
                at += 1
        return at

    walk(0, False)
    return ''.join(code), ''.join(text)


class Rule:
    KEYS = {'id', 'why', 'instead', 'files', 'except', 'in', 'pattern', 'bad', 'good', 'allowed', 'level'}

    def __init__(self, entry):
        if set(entry) - self.KEYS or not {'id', 'why', 'instead', 'files', 'pattern', 'bad', 'good'} <= set(entry):
            raise ValueError(f'rule {entry.get("id")} has a missing or an unknown field')
        self.id, self.why, self.instead = entry['id'], entry['why'], entry['instead']
        self.files, self.but = entry['files'], entry.get('except', [])
        self.place = entry.get('in', 'code')
        if self.place not in ('code', 'text', 'both'):
            raise ValueError(f'rule {self.id} looks in an unknown place')
        self.pattern = re.compile(entry['pattern'], re.MULTILINE)
        self.allowed = entry.get('allowed', {})
        self.is_note = 'level' in entry
        if entry.get('level', 'note') != 'note' or self.is_note and self.allowed:
            raise ValueError(f'rule {self.id} has an unknown level, or is a note with allowed files')
        for example, wanted in (*((text, True) for text in entry['bad']), *((text, False) for text in entry['good'])):
            if bool(self.hits(split(example), example)) != wanted:
                raise ValueError(f'rule {self.id} {"misses" if wanted else "refuses"} its example: {example}')
        if not entry['bad'] or not entry['good']:
            raise ValueError(f'rule {self.id} needs a bad and a good example')

    def covers(self, path):
        return any(fnmatch.fnmatchcase(path, name) for name in self.files) and not any(fnmatch.fnmatchcase(path, name) for name in self.but)

    def hits(self, parts, source):
        """The line numbers of each hit."""
        subject = {'code': parts[0], 'text': parts[1]}.get(self.place)
        if subject is None:
            subject = ''.join(b if a == ' ' else a for a, b in zip(*parts))
        return [source.count('\n', 0, match.start()) + 1 for match in self.pattern.finditer(subject)]


def load(path=RULES):
    document = tomllib.loads(path.read_text())
    groups = document['groups']
    # A name with @ stands for a group of files.
    rules = []
    for entry in document['rule']:
        for field in ('files', 'except'):
            entry[field] = [file for name in entry.get(field, []) for file in (groups[name[1:]] if name.startswith('@') else [name])]
        rules.append(Rule(entry))
    if len({rule.id for rule in rules}) != len(rules):
        raise ValueError('two rules have the same id')
    return rules


def new_lines(root, paths):
    """The lines of each file that main does not have. Nothing without a main to compare with."""
    def git(*arguments):
        return subprocess.run(['git', '-C', str(root), *arguments], capture_output=True, text=True)
    base = git('merge-base', 'HEAD', 'origin/main')
    if base.returncode != 0:
        return {}
    known = set(git('ls-tree', '-r', '-z', '--name-only', base.stdout.strip()).stdout.split('\0'))
    changed = set(git('diff', '--name-only', '--no-renames', '-z', base.stdout.strip(), '--').stdout.split('\0'))
    found = {}
    for path in paths:
        if path not in known:
            found[path] = range(1, sys.maxsize)
        elif path in changed:
            ranges = re.findall(r'(?m)^@@ -\S+ \+(\d+)(?:,(\d+))? @@', git('diff', '-U0', base.stdout.strip(), '--', path).stdout)
            found[path] = {line for start, count in ranges for line in range(int(start), int(start) + int(count or 1))}
    return found


def check(root, rules, paths, fresh=None):
    """What is refused, and the notes on lines that `fresh` calls new."""
    problems, notes, used = [], [], {rule.id: set() for rule in rules}
    for path in paths:
        applied = [rule for rule in rules if rule.covers(path)]
        if not applied:
            continue
        source = (root / path).read_text()
        parts = split(source)
        for rule in applied:
            used[rule.id].add(path)
            hits, allowed = rule.hits(parts, source), rule.allowed.get(path, 0)
            if rule.is_note:
                notes += [f'{path}:{line}: {rule.id}: {rule.why} {rule.instead}' for line in hits if line in (fresh or {}).get(path, ())]
                continue
            if len(hits) > allowed:
                problems.append(f'{path}:{hits[-1] if allowed else hits[0]}: {rule.id}: {rule.why} {rule.instead}'
                                + (f' (lines {", ".join(map(str, hits))}; {allowed} allowed)' if allowed else ''))
            elif len(hits) < allowed:
                problems.append(f'{RULES.name}: {rule.id} allows {allowed} in {path}, which has {len(hits)}. Run scripts/ci/check-code-rules.py --lower, so that it stays fixed.')
    for rule in rules:
        if not used[rule.id]:
            problems.append(f'{RULES.name}: {rule.id} covers no file')
        problems += [f'{RULES.name}: {rule.id} allows {path}, which it does not cover' for path in rule.allowed if path not in used[rule.id]]
    return problems, notes


def lower(root, rules, paths, text):
    """The rules file with each number brought down to what is left."""
    sources = {path: (root / path).read_text() for path in paths}
    for rule in rules:
        for path, allowed in rule.allowed.items():
            left = len(rule.hits(split(sources[path]), sources[path])) if path in sources else 0
            if left < allowed:
                before, name, rest = text.partition(f"id = '{rule.id}'")
                entry, following, after = rest.partition('[[rule]]')
                entry = entry.replace(f"'{path}' = {allowed}\n", f"'{path}' = {left}\n" if left else '')
                # A rule that allows nothing anymore needs no empty list.
                if not re.search(r"(?m)^'.*' = \d+$", entry):
                    entry = entry.replace('[rule.allowed]\n', '')
                text = before + name + entry + following + after
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--lower', action='store_true', help='bring the numbers down to what is left')
    args = parser.parse_args()
    # New files count before they are committed.
    listed = subprocess.check_output(['git', '-C', str(args.root), 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], text=True)
    paths = sorted({path for path in listed.split('\0') if path.endswith('.swift') and (args.root / path).is_file()})
    try:
        rules = load()
        if args.lower:
            RULES.write_text(lower(args.root, rules, paths, RULES.read_text()))
            rules = load()
    except (OSError, KeyError, ValueError, re.error) as error:
        print(f'Error: {RULES.name}: {error}', file=sys.stderr)
        return 1
    problems, notes = check(args.root, rules, paths, new_lines(args.root, paths))
    if notes:
        print('Look at these new lines again. They may be right:')
    for note in notes:
        print(f'  {note}')
    for problem in problems:
        print(problem, file=sys.stderr)
    print(f'{len(rules)} code rules, {len(paths)} Swift files, {len(problems)} problems, {len(notes)} notes.')
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
