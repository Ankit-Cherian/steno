#!/usr/bin/env python3
"""Say which checks a change needs, from its complete Git diff.

  documents  only documents, or scripts that the quick checks already test
  app        the app and package tests
  engine     those, plus the speech engine tests and the recorded speech check

A path that no rule covers, a link, a submodule and any failure mean 'engine'.
"""
import argparse
import os
from pathlib import PurePosixPath
import subprocess
import sys
import unicodedata

SCOPES = ('documents', 'app', 'engine')
ROOT_DOCS = {'README.md', 'CHANGELOG.md', 'QUICKSTART.md', 'CONTRIBUTING.md', 'SECURITY.md', 'CODE_OF_CONDUCT.md'}

# Each rule is an exact path or a directory prefix ending in '/'. The most
# specific rule decides a path: an exact path beats a prefix, and a longer
# prefix beats a shorter one.
RULES = {
    'engine': (
        # What builds, checks and scans everything else.
        '.github/workflows/',
        '.github/actions/',
        '.github/dependabot.yml',
        '.github/release.yml',
        'scripts/',
        'project.yml',
        'StenoKit/Package.swift',
        # The engine, and the patch and revision it is built from.
        'runtime-helper/',
        # Copied into the app and the disk image.
        'LICENSE',
        'THIRD_PARTY_NOTICES.md',
        'research/benchmarks/',
        'Steno/Steno.entitlements',
        'Steno/StenoDistribution.entitlements',
        'Steno/BundledWhisperRuntime.swift',
        'Steno/WhisperModelLibrary.swift',
        'Steno/Resources/',
        'Steno/Assets.xcassets/',
        # Transcription, what happens to its text, and the benchmark.
        'StenoKit/Sources/StenoBenchmarkCLI/',
        'StenoKit/Sources/StenoBenchmarkCore/',
        'StenoKit/Sources/StenoKit/Resources/',
        # A new file or folder here is an engine file until it is listed below.
        'StenoKit/Sources/',
        'StenoKit/Tests/StenoKitTests/RetainedWhisperProcessIntegrationTests.swift',
    ),
    'app': (
        'Steno/',
        'StenoTests/',
        'StenoKit/Tests/',
        'StenoKit/.gitignore',
        # They take no part in turning speech into the final text.
        'StenoKit/Sources/StenoAudioRestart/',
        'StenoKit/Sources/StenoIconRenderer/',
        'StenoKit/Sources/StenoKitTestSupport/',
        'StenoKit/Sources/StenoKit/StenoKit.swift',
        'StenoKit/Sources/StenoKit/Brand/',
        'StenoKit/Sources/StenoKit/Overlay/',
        'StenoKit/Sources/StenoKit/Quill/',
        'StenoKit/Sources/StenoKit/Models/DictationRecord.swift',
        'StenoKit/Sources/StenoKit/Models/DictationResultPresentation.swift',
        'StenoKit/Sources/StenoKit/Models/DictationStep.swift',
        'StenoKit/Sources/StenoKit/Models/EditorTarget.swift',
        'StenoKit/Sources/StenoKit/Models/History.swift',
        'StenoKit/Sources/StenoKit/Models/InsertionCopyReason.swift',
        'StenoKit/Sources/StenoKit/Models/RecordingStateMachine.swift',
        'StenoKit/Sources/StenoKit/Models/UsageAnalytics.swift',
        'StenoKit/Sources/StenoKit/Models/WordFix.swift',
        'StenoKit/Sources/StenoKit/Protocols/Stores.swift',
        'StenoKit/Sources/StenoKit/Protocols/UX.swift',
        'StenoKit/Sources/StenoKit/Services/AppContextProvider.swift',
        'StenoKit/Sources/StenoKit/Services/AudioComponentWarmup.swift',
        'StenoKit/Sources/StenoKit/Services/AudioInputDevices.swift',
        'StenoKit/Sources/StenoKit/Services/GlobalShortcut.swift',
        'StenoKit/Sources/StenoKit/Services/HandsFreeEscapeFilter.swift',
        'StenoKit/Sources/StenoKit/Services/HandsFreeKey.swift',
        'StenoKit/Sources/StenoKit/Services/HandsFreeKeyFilter.swift',
        'StenoKit/Sources/StenoKit/Services/HistoryStore.swift',
        'StenoKit/Sources/StenoKit/Services/InputLevelMeter.swift',
        'StenoKit/Sources/StenoKit/Services/InsertionLanding.swift',
        'StenoKit/Sources/StenoKit/Services/InsertionService.swift',
        'StenoKit/Sources/StenoKit/Services/InsertionTrace.swift',
        'StenoKit/Sources/StenoKit/Services/InsertionTransports.swift',
        'StenoKit/Sources/StenoKit/Services/LaunchAtLoginMutationPolicy.swift',
        'StenoKit/Sources/StenoKit/Services/LiveTranscriptTrail.swift',
        'StenoKit/Sources/StenoKit/Services/MacAudioCaptureService.swift',
        'StenoKit/Sources/StenoKit/Services/MacEditorTargetHandle.swift',
        'StenoKit/Sources/StenoKit/Services/MacHotkeyMonitor.swift',
        'StenoKit/Sources/StenoKit/Services/MacInsertionTransports.swift',
        'StenoKit/Sources/StenoKit/Services/MacMediaInterruptionService.swift',
        'StenoKit/Sources/StenoKit/Services/MicrophoneTester.swift',
        'StenoKit/Sources/StenoKit/Services/OwnAppTextFocus.swift',
        'StenoKit/Sources/StenoKit/Services/PinnedAudioInput.swift',
        'StenoKit/Sources/StenoKit/Services/PressToTalkKeyFilter.swift',
        'StenoKit/Sources/StenoKit/Services/ProvisionalTranscriptReducer.swift',
        'StenoKit/Sources/StenoKit/Services/UsageAnalyticsStore.swift',
        'StenoKit/Sources/StenoKit/Utilities/DiagnosticsLogger.swift',
        'StenoKit/Sources/StenoKit/Utilities/DisplayTimeFormatter.swift',
        'StenoKit/Sources/StenoKit/Utilities/LiveWordsText.swift',
        'StenoKit/Sources/StenoKit/Utilities/OverlayHitTesting.swift',
        'StenoKit/Sources/StenoKit/Utilities/StenoStorageRoot.swift',
        'StenoKit/Sources/StenoKit/Utilities/WordCount.swift',
        'Design/',
        'assets/',
        '.gitignore',
        # How the package and app tests are built and run.
        'scripts/ci/build-tests.sh',
        'scripts/ci/hosted-tests.py',
        'scripts/ci/hosted-test-timings.json',
        'scripts/ci/package-tests.py',
    ),
    # The quick checks test all of these.
    'documents': (
        '.github/CODEOWNERS',
        '.github/ISSUE_TEMPLATE/',
        '.github/PULL_REQUEST_TEMPLATE.md',
        '.github/ci-failures.json',
        'StenoKit/README.md',
        'SUPPORT.md',
        'scripts/ci/tests/',
        'scripts/ci/check-code-rules.py',
        'scripts/ci/check-doc-links.py',
        'scripts/ci/check-past-bugs.py',
        'scripts/ci/check-policy.py',
        'scripts/ci/code-rules.toml',
        'scripts/ci/main_runs.py',
        'scripts/ci/past-bugs.json',
        'scripts/ci/patches/README.md',
        'scripts/ci/policy-checks.sh',
        'scripts/ci/release-publish.py',
        'scripts/ci/release-rehearsal-signing.sh',
        'scripts/ci/release-sign.sh',
        'scripts/land.py',
    ),
}
REGULAR_MODES = {b'100644', b'100755'}
GIT_ENV = dict(os.environ, GIT_LITERAL_PATHSPECS='1')


def documentation_path(path):
    parts = PurePosixPath(path)
    return (path in ROOT_DOCS or (path.startswith('docs/') and parts.suffix in {'.md', '.png', '.jpg', '.jpeg', '.webp'})) and '..' not in parts.parts


def fold(path):
    return unicodedata.normalize('NFD', path).casefold()


def scope_of(path):
    """The scope of one path, or None when no rule covers it."""
    best = None
    for name, patterns in RULES.items():
        # A case or Unicode variant of an engine path is still an engine path. A
        # variant of a cheaper one is not recognized, and so costs the most.
        candidate = fold(path) if name == 'engine' else path
        for pattern in patterns:
            rule = fold(pattern) if name == 'engine' else pattern
            matched = candidate.startswith(rule) if pattern.endswith('/') else candidate == rule
            specificity = len(pattern) if pattern.endswith('/') else float('inf')
            if matched and (best is None or (specificity, SCOPES.index(name)) > best[:2]):
                best = (specificity, SCOPES.index(name), name)
    if best is not None:
        return best[2]
    return 'documents' if documentation_path(path) else None


def git(*args):
    return subprocess.check_output(['git', *args], env=GIT_ENV)


def names(output):
    return [name.decode('utf-8') for name in output.split(b'\0') if name]


def classify(base, head=None):
    """The scope between two commits, or up to the files on disk, and why."""
    base = git('rev-parse', '--verify', f'{base}^{{commit}}').decode().strip()
    # Renames keep both names.
    paths = names(git('diff', '--name-only', '--no-renames', '-z', base, *([head] if head else []), '--'))
    if head is None:
        paths += names(git('ls-files', '--others', '--exclude-standard', '-z'))
    if not paths:
        return 'documents', []
    reasons = [(path, scope_of(path) or 'engine') for path in sorted(set(paths))]
    # A link or a submodule can stand for a path other than its own name.
    for revision in (base, head or 'HEAD'):
        for row in git('ls-tree', '-r', '-z', revision, '--', *paths).split(b'\0'):
            if row and row.split(b' ', 1)[0] not in REGULAR_MODES:
                reasons.append((row.split(b'\t', 1)[1].decode('utf-8'), 'engine'))
    if head is None:
        reasons += [(path, 'engine') for path in paths if os.path.islink(path)]
    # The Mac's disk ignores case, so two such names become one file.
    tracked = names(git('ls-tree', '-r', '-z', '--name-only', head or 'HEAD'))
    if len({fold(name) for name in tracked}) != len(tracked):
        reasons.append(('two names that differ only in case', 'engine'))
    return max((scope for _, scope in reasons), key=SCOPES.index), reasons


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--base', required=True)
    parser.add_argument('--head', help='a commit; without it, the files on disk')
    args = parser.parse_args()
    try:
        scope, reasons = classify(args.base, args.head)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'The change could not be read ({error}), so every check is needed.', file=sys.stderr)
        scope, reasons = 'engine', []
    for path, needed in reasons:
        if needed == scope and scope != 'documents':
            print(f'  {scope}: {ascii(path)[1:-1]}', file=sys.stderr)
    print(scope)


if __name__ == '__main__':
    main()
