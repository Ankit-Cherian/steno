#!/usr/bin/env python3
"""Select the validation a pull request needs from its complete Git diff.

Only a pull request against main can skip a job. Every other event, every
unrecognized path and every classification failure selects full validation.
Path names never reach standard output or GITHUB_OUTPUT; the step summary shows
them only in an escaped form.
"""
import json
import os
from pathlib import Path, PurePosixPath
import re
import string
import subprocess
import unicodedata

ROOT_DOCS = {'README.md', 'CHANGELOG.md', 'QUICKSTART.md', 'CONTRIBUTING.md', 'SECURITY.md', 'CODE_OF_CONDUCT.md'}

KEYS = ('scope', 'runtime_required', 'swift_scan_required', 'cpp_scan_required')
FULL = {'scope': 'full', 'runtime_required': 'true', 'swift_scan_required': 'true', 'cpp_scan_required': 'true'}

# What each kind of path requires: (runtime job, Swift scan, C/C++ scan).
# The package and hosted tests run for every change except one made only of
# 'docs' and 'policy' paths, which no macOS job reads.
EFFECTS = {
    'infrastructure': (True, False, True),
    'swift-scan': (True, True, True),
    'manifest': (True, True, False),
    'native': (True, False, True),
    'scans': (False, True, True),
    'runtime': (True, False, False),
    'reviewed': (False, False, True),
    'tests': (False, False, False),
    'policy': (False, False, False),
    'docs': (False, False, False),
    'unknown': (True, True, True),
}

# Each rule is an exact path or a directory prefix ending in '/'. The most
# specific rule decides a path: an exact path beats a prefix, and a longer
# prefix beats a shorter one. A path no rule covers is 'unknown'.
RULES = {
    # The Swift scan takes over 20 minutes. On a pull request it runs only for a
    # change to the scan itself, to what builds the scanned app, or to a path no
    # rule covers. Main, the weekly run and every release always run it.
    'swift-scan': (
        '.github/workflows/security.yml',
        'project.yml',
        # Pins the generator that turns project.yml into the scanned project.
        'scripts/ci/tools.sh',
    ),
    'manifest': (
        'StenoKit/Package.swift',
    ),
    # Other CI definitions, and any CI script without a rule of its own, run
    # everything except the Swift scan.
    'infrastructure': (
        '.github/workflows/',
        '.github/actions/',
        '.github/dependabot.yml',
        '.github/release.yml',
        'scripts/ci/',
    ),
    # Sources the C/C++ scan compiles, with the patch and revision they come from.
    'native': (
        'runtime-helper/',
        'scripts/build-whisper-runtime-helper.sh',
        'scripts/ci/patches/whisper-security.patch',
        'scripts/ci/configure-native-build.sh',
        'scripts/ci/prepare-patched-runtime.py',
        'scripts/ci/runtime-lock.json',
    ),
    # What judges the results of the two compiled scans.
    'scans': (
        'scripts/ci/check-codeql-sources.py',
        'scripts/ci/check-sarif.py',
    ),
    # The accepted C/C++ findings. Every file the record binds adds the same scan:
    # only the scan can show that a changed record or file still matches it.
    'reviewed': (
        'scripts/ci/reviewed-findings.json',
    ),
    # Code the runtime and distribution job executes: the native test drivers,
    # the retained-engine tests, the benchmark and its cleanup pipeline, and
    # what the preview bundles.
    'runtime': (
        'scripts/',
        # Copied into the app and the disk image.
        'LICENSE',
        'THIRD_PARTY_NOTICES.md',
        'scripts/ci/benchmark-manifest.json',
        'scripts/ci/benchmark.sh',
        'scripts/ci/diagnose-runtime-inference.py',
        'scripts/ci/diagnose-vad-runtime.py',
        'scripts/ci/prepare-runtime.sh',
        # The preview's packaging script calls this one.
        'scripts/ci/release-guard.py',
        'scripts/ci/runtime-checks.sh',
        'scripts/ci/test-backend-discovery.py',
        'scripts/ci/test-native-cancellation.cpp',
        'scripts/ci/test-native-cancellation.py',
        'scripts/ci/test-vendor-allocation-failures.py',
        'research/benchmarks/',
        'Steno/Steno.entitlements',
        'Steno/StenoDistribution.entitlements',
        'Steno/BundledWhisperRuntime.swift',
        'Steno/WhisperModelLibrary.swift',
        'Steno/Resources/',
        'Steno/Assets.xcassets/',
        'StenoKit/Sources/StenoBenchmarkCLI/',
        'StenoKit/Sources/StenoBenchmarkCore/',
        'StenoKit/Sources/StenoKit/Resources/',
        'StenoKit/Sources/StenoKit/Protocols/Engines.swift',
        'StenoKit/Sources/StenoKit/Models/AppContext.swift',
        'StenoKit/Sources/StenoKit/Models/CleanupRanking.swift',
        'StenoKit/Sources/StenoKit/Models/LivePCM.swift',
        'StenoKit/Sources/StenoKit/Models/LiveTranscription.swift',
        'StenoKit/Sources/StenoKit/Models/Profiles.swift',
        'StenoKit/Sources/StenoKit/Models/StorageRecovery.swift',
        'StenoKit/Sources/StenoKit/Models/Transcripts.swift',
        'StenoKit/Sources/StenoKit/Models/WhisperCompatibility.swift',
        'StenoKit/Sources/StenoKit/Models/WhisperModelCatalog.swift',
        'StenoKit/Sources/StenoKit/Services/CanonicalWAVFrameStreamer.swift',
        'StenoKit/Sources/StenoKit/Services/CommonEnglishWords.swift',
        'StenoKit/Sources/StenoKit/Services/LexiconMatcher.swift',
        'StenoKit/Sources/StenoKit/Services/LexiconSafety.swift',
        'StenoKit/Sources/StenoKit/Services/LocalCleanupRanker.swift',
        'StenoKit/Sources/StenoKit/Services/PhraseMatchPlanner.swift',
        'StenoKit/Sources/StenoKit/Services/ProcessWhisperRuntimeSession.swift',
        'StenoKit/Sources/StenoKit/Services/RetainedWhisperTranscriptionEngine.swift',
        'StenoKit/Sources/StenoKit/Services/RuleBasedCleanupCandidateGenerator.swift',
        'StenoKit/Sources/StenoKit/Services/RuleBasedCleanupEngine.swift',
        'StenoKit/Sources/StenoKit/Services/StyleProfileService.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperCLITranscriptionEngine.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperCompatibilityService.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperModelFileVerifier.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperRuntimeConfiguration.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperRuntimePathRepair.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperSetupSelfTest.swift',
        'StenoKit/Sources/StenoKit/Services/WhisperTranscriptDecoder.swift',
        'StenoKit/Sources/StenoKit/Utilities/ProcessRunner.swift',
        'StenoKit/Sources/StenoKit/Utilities/StaleTemporaryFileSweep.swift',
        'StenoKit/Tests/StenoKitTests/RetainedWhisperProcessIntegrationTests.swift',
    ),
    # The package and hosted tests cover these.
    'tests': (
        'Steno/',
        'StenoTests/',
        'StenoKit/Sources/',
        'StenoKit/Tests/',
        'StenoKit/.gitignore',
        'StenoKit/README.md',
        'Design/',
        'assets/',
        '.github/ISSUE_TEMPLATE/',
        '.github/PULL_REQUEST_TEMPLATE.md',
        '.github/CODEOWNERS',
        '.gitignore',
        'SUPPORT.md',
        # How the package and hosted tests are built and run.
        'scripts/ci/build-tests.sh',
        'scripts/ci/hosted-tests.py',
        'scripts/ci/hosted-test-timings.json',
    ),
    # Only the policy job runs these on a pull request. The release scripts run
    # in the release workflows, which no pull request starts.
    'policy': (
        'scripts/ci/tests/',
        'scripts/ci/check-doc-links.py',
        'scripts/ci/check-policy.py',
        'scripts/ci/patches/README.md',
        'scripts/ci/release-publish.py',
        'scripts/ci/release-recovery.py',
        'scripts/ci/release-rehearsal-signing.sh',
        'scripts/ci/release-sign.sh',
    ),
}
# A case or Unicode variant of a costly path keeps its cost; a variant of a
# cheap path falls through to a costlier rule or to 'unknown'.
FOLDED_TIERS = ('swift-scan', 'manifest', 'infrastructure', 'native', 'runtime')
COST = {'docs': 0, 'policy': 1, 'tests': 2, 'reviewed': 3, 'runtime': 4, 'scans': 5, 'native': 6, 'manifest': 7, 'infrastructure': 8, 'swift-scan': 9, 'unknown': 10}
REGULAR_MODES = {b'100644', b'100755'}
REVIEW_RECORD = 'scripts/ci/reviewed-findings.json'
GIT_ENV = dict(os.environ, GIT_LITERAL_PATHSPECS='1')


def documentation_path(path):
    p = PurePosixPath(path)
    return (path in ROOT_DOCS or (path.startswith('docs/') and p.suffix in {'.md', '.png', '.jpg', '.jpeg', '.webp'})) and '..' not in p.parts


def fold(path):
    return unicodedata.normalize('NFD', path).casefold()


def tier(path):
    best = None
    for name, patterns in RULES.items():
        candidate = fold(path) if name in FOLDED_TIERS else path
        for pattern in patterns:
            rule = fold(pattern) if name in FOLDED_TIERS else pattern
            if pattern.endswith('/'):
                matched, specificity = candidate.startswith(rule), len(pattern)
            else:
                matched, specificity = candidate == rule, float('inf')
            if matched and (best is None or (specificity, COST[name]) > best[:2]):
                best = (specificity, COST[name], name)
    if best is not None:
        return best[2]
    return 'docs' if documentation_path(path) else 'unknown'


def outputs_for(tiers):
    if all(name in {'docs', 'policy'} for name in tiers):
        return {'scope': 'docs', 'runtime_required': 'false', 'swift_scan_required': 'false', 'cpp_scan_required': 'false'}
    runtime, swift, cpp = (any(EFFECTS[name][index] for name in tiers) for index in range(3))
    flag = {True: 'true', False: 'false'}
    return {'scope': 'full', 'runtime_required': flag[runtime], 'swift_scan_required': flag[swift], 'cpp_scan_required': flag[cpp]}


def git(*args):
    # Git's own messages can quote path names, so they are discarded too.
    return subprocess.check_output(['git', *args], env=GIT_ENV, stderr=subprocess.DEVNULL)


def bound_paths(revision):
    """Files that the reviewed-findings record binds at a revision."""
    if not git('ls-tree', '--name-only', revision, '--', REVIEW_RECORD):
        return set()
    record = json.loads(git('show', f'{revision}:{REVIEW_RECORD}'))
    return {path for finding in record['findings'] for path in finding['source_sha256']}


def select(event_name, event, workflow, details=None):
    # Only pull requests may skip checks. Every commit on main, merge groups,
    # dispatches, schedules and release callers receive the full suite.
    if workflow not in {'CI', 'Security'} or event_name != 'pull_request':
        return dict(FULL)
    pull_request = event['pull_request']
    # A pull request against another branch is compared with that branch, which
    # may hold unvalidated changes and may later be retargeted to main.
    if pull_request['base'].get('ref') != 'main':
        return dict(FULL)
    base = pull_request['base']['sha']
    head = pull_request['head']['sha']
    if any(not isinstance(sha, str) or not re.fullmatch(r'[0-9a-f]{40}', sha) or sha == '0' * 40 for sha in (base, head)):
        return dict(FULL)
    base = git('merge-base', base, head).decode('ascii').strip()
    # No API pagination or file limit; renames retain both source and destination.
    raw = git('diff', '--name-only', '--no-renames', '-z', base, head, '--')
    paths = [p.decode('utf-8') for p in raw.split(b'\0') if p]
    if not paths:
        return dict(FULL)
    # A symbolic link or submodule anywhere in the diff could stand for a path
    # other than its own name.
    seen = set()
    for revision in (base, head):
        for row in git('ls-tree', '-r', '-z', revision, '--', *paths).split(b'\0'):
            if not row:
                continue
            metadata, name = row.split(b'\t', 1)
            if metadata.split(b' ', 1)[0] not in REGULAR_MODES:
                return dict(FULL)
            seen.add(name.decode('utf-8'))
    if not set(paths) <= seen:
        return dict(FULL)
    # Hosted macOS volumes ignore case, so two names differing only by case or
    # Unicode normalization become one file at checkout.
    names = [name.decode('utf-8') for name in git('ls-tree', '-r', '-z', '--name-only', 'HEAD').split(b'\0') if name]
    if len({fold(name) for name in names}) != len(names):
        return dict(FULL)
    tiers = [tier(path) for path in paths]
    if details is not None:
        details.extend(zip(paths, tiers))
    # Read at both ends, so a pull request cannot avoid the scan by dropping a
    # file from the record.
    bound = (bound_paths(base) | bound_paths(head)).intersection(paths)
    if bound:
        tiers.append('reviewed')
        if details is not None:
            details.extend((path, 'reviewed') for path in sorted(bound))
    return outputs_for(tiers)


SAFE = frozenset(string.ascii_letters + string.digits + '._-/+@ ')


def escaped(path):
    return ''.join(character if character in SAFE else f'\\u{{{ord(character):x}}}' for character in path)


def summary(outputs, details):
    lines = ['### Selected validation', '', '| Output | Value |', '| --- | --- |']
    lines += [f'| `{key}` | `{outputs[key]}` |' for key in KEYS]
    if details:
        lines += ['', '| Changed path | Requires |', '| --- | --- |']
        lines += [f'| `{escaped(path)}` | {name} |' for path, name in details[:500]]
        if len(details) > 500:
            lines.append(f'| {len(details) - 500} more paths | not listed |')
    return '\n'.join(lines) + '\n'


def main():
    details = []
    try:
        outputs = select(os.environ['GITHUB_EVENT_NAME'], json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text()), os.environ['GITHUB_WORKFLOW'], details)
        if set(outputs) != set(KEYS) or outputs['scope'] not in {'docs', 'full'} or any(outputs[key] not in {'true', 'false'} for key in KEYS[1:]):
            raise ValueError('classification outside its domain')
    except Exception:
        outputs, details = dict(FULL), []
        print('Change classification unavailable; requiring full validation.')
    summary_path = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary_path:
        try:
            with open(summary_path, 'a') as handle:
                handle.write(summary(outputs, details))
        except OSError:
            print('Step summary unavailable.')
    # Written last and only from fixed values; no path can add or replace a key.
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        for key in KEYS:
            output.write(f'{key}={outputs[key]}\n')
    print('Validation scope: ' + ', '.join(f'{key}={outputs[key]}' for key in KEYS))


if __name__ == '__main__':
    main()
