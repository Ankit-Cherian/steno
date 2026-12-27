#!/usr/bin/env bash
# The local check: everything a change needs before it is merged, on this Mac.
#
# It builds the app under a test bundle ID, so it never touches an installed
# Steno, its settings or its History. GitHub's Macs run the same tests again on
# main and before a release.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLEAN=0
SCOPE=auto
RESULT=''

usage() {
  cat <<'USAGE'
Usage: scripts/check.sh [--clean] [--scope documents|app|engine] [--result FILE]

  --clean   Clean the earlier builds first. Use it after a shared struct or enum
            changes shape, when an incremental build can compile but crash.
  --scope   What to check. By default the changes since main decide:
            documents  links, workflow rules and the tests of the CI scripts
            app        those, plus the package and app tests, and a build with
                       the older compiler that GitHub and the releases use
            engine     those, plus the speech engine tests, with the graphics
                       processor and without, and the recorded speech check
  --result  Also write what ran, with counts and times, as JSON.

The older compiler comes with Apple's Command Line Tools for that Xcode.

The engine tests need the pinned speech engine and its models. Prepare them once
with scripts/ci/prepare-runtime.sh, or point STENO_WHISPER_ROOT at them.

Builds and logs stay in /private/tmp/steno-check-<id>, or in STENO_CHECK_DIRECTORY.
The folder is printed at the end. Delete it when you no longer need it.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean) CLEAN=1; shift ;;
    --scope) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; SCOPE="$2"; shift 2 ;;
    --result) [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }; RESULT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
case "$SCOPE" in auto|documents|app|engine) ;; *) usage >&2; exit 2 ;; esac
[[ "$(uname -s)" == Darwin ]] || { echo 'Error: scripts/check.sh requires macOS.' >&2; exit 1; }
cd "$ROOT"

if [[ "$SCOPE" == auto ]]; then
  BASE="$(git merge-base HEAD refs/remotes/origin/main 2>/dev/null || true)"
  if [[ -n "$BASE" ]]; then
    SCOPE="$(python3 scripts/ci/change-scope.py --base "$BASE")"
  else
    echo 'There is no copy of main to compare with, so every check is needed.'
    SCOPE=engine
  fi
fi
echo "Scope: $SCOPE"

# Test hosts can fail to launch from protected folders such as Desktop, so
# everything built lives under /private/tmp, one directory per checkout. Builds
# are reused. Each run keeps its logs and results in a directory of its own.
CHECKOUT_ID="$(printf '%s' "$ROOT" | shasum -a 256 | cut -c1-12)"
WORK="${STENO_CHECK_DIRECTORY:-/private/tmp/steno-check-$CHECKOUT_ID}"
BUILD="$WORK/build"
mkdir -p "$BUILD"
RUN="$(mktemp -d "$WORK/run.XXXXXX")"
touch "$RUN/steps.tsv" "$RUN/not-run.txt"

# Keep the screen awake: a sleeping screen stops window animations.
caffeinate -di -w $$ &

# Runs one step. Its output goes to a log, and the end of it here if it fails.
step() {
  local name="$1" log="$RUN/${1//[ ,]/-}.log" started=$SECONDS status=0 summary
  shift
  echo "==> $name"
  "$@" > "$log" 2>&1 || status=$?
  if [[ "$status" -ne 0 ]]; then
    tail -n 60 "$log" >&2
    echo "Error: $name failed (exit status $status). Full log: $log" >&2
    exit "$status"
  fi
  summary="$(awk 'NF { line = $0 } END { print substr(line, 1, 200) }' "$log" | tr '\t' ' ')"
  printf '%s\t%s\t%s\n' "$name" "$((SECONDS - started))" "$summary" >> "$RUN/steps.tsv"
  echo "    $((SECONDS - started)) s. $summary"
}

# List helpers whose parent has gone. One that a test still runs, here or in another
# checkout, has a parent. Never write process arguments to disk or to the log.
process_snapshot() {
  python3 - "$WORK/" <<'PY' | LC_ALL=C sort -u > "$1"
from pathlib import Path
import re
import subprocess
import sys

def executable(words):
    program = words[0]
    if not re.fullmatch(r'(?:python[0-9.]*|sh|bash|zsh)', Path(program).name.lower()):
        return program
    for word in words[1:]:
        if word in ('-c', '-m'):
            return ''
        if not word.startswith('-'):
            return word
    return ''

for row in subprocess.check_output(['ps', '-Aww', '-o', 'pid=', '-o', 'ppid=', '-o', 'command='], text=True, errors='replace').splitlines():
    fields = row.split()
    if len(fields) < 3 or not fields[0].isdigit() or fields[1] != '1':
        continue
    path = executable(fields[2:])
    if '.app/Contents/' in path and not path.startswith(sys.argv[1]):
        continue
    name = Path(path).name
    if (name in ('steno-whisper-runtime', 'whisper-cli', 'fake-runtime')
            or (name == 'runtime' and ('/steno-' in path or '/vad-integrity-' in path))
            or re.fullmatch(r'(?:fake|failing)-whisper[-\w]*\.sh', name)):
        print(fields[0], path)
PY
}

# A helper that outlives its test is a fault. It may still be on its way out when the
# tests end, so only one that stays counts.
check_leftovers() {
  local waited=0
  process_snapshot "$RUN/helpers-now.txt"
  LC_ALL=C comm -13 "$RUN/helpers-before.txt" "$RUN/helpers-now.txt" > "$RUN/leftovers.txt"
  while [[ -s "$RUN/leftovers.txt" && "$waited" -lt "${STENO_LEFTOVER_SECONDS:-30}" ]]; do
    sleep 1
    waited=$((waited + 1))
    process_snapshot "$RUN/helpers-now.txt"
    LC_ALL=C comm -12 "$RUN/leftovers.txt" "$RUN/helpers-now.txt" > "$RUN/still-there.txt"
    mv "$RUN/still-there.txt" "$RUN/leftovers.txt"
  done
  if [[ -s "$RUN/leftovers.txt" ]]; then
    echo 'Error: test helper processes were left running:' >&2
    cat "$RUN/leftovers.txt" >&2
    echo 'Find the test that started them; this script does not stop them.' >&2
    return 1
  fi
  echo 'No test helper processes were left running.'
}

settings_hash() {
  local settings="$HOME/Library/Application Support/Steno/preferences.json"
  if [[ -f "$settings" ]]; then shasum -a 256 "$settings" | cut -d' ' -f1; else echo none; fi
}

# Nothing here may touch the Steno in use. A change can also come from the person
# using it, so this reports the change, and scripts/land.py doesn't count the run.
check_settings() {
  [[ -n "${SETTINGS_BEFORE:-}" && "$(settings_hash)" != "$SETTINGS_BEFORE" ]] || return 0
  echo "Warning: Steno's settings changed during the check. If you didn't change them, a test did." >&2
  touch "$RUN/settings-changed"
}

LEFTOVERS_CHECKED=0
finish() {
  local status=$?
  trap - EXIT
  if [[ "$status" -ne 0 ]]; then check_settings; fi
  # A failed step can also strand helpers; report them as well.
  if [[ "$LEFTOVERS_CHECKED" -eq 0 && -f "$RUN/helpers-before.txt" ]]; then
    check_leftovers || status=1
  fi
  echo "Builds and logs: $WORK"
  exit "$status"
}
trap finish EXIT

generate_project() {
  local version xcodegen="$ROOT/build/ci-tools/xcodegen/xcodegen/bin/xcodegen"
  version="$(sed -n 's#.*XcodeGen/releases/download/\([0-9.]*\)/xcodegen.zip#\1#p' scripts/ci/tools.sh)"
  if [[ ! -x "$xcodegen" || "$("$xcodegen" --version 2>/dev/null)" != *"$version"* ]]; then
    bash scripts/ci/tools.sh xcodegen
  fi
  "$xcodegen" generate --quiet
  # A stale project can silently skip both app and test files.
  python3 - <<'PY'
from pathlib import Path
project = Path('Steno.xcodeproj/project.pbxproj').read_text()
missing = [str(path) for folder in ('Steno', 'StenoTests') for path in sorted(Path(folder).rglob('*.swift'))
           if f'/* {path.name} in Sources */' not in project]
if missing:
    raise SystemExit('Error: Swift sources missing from the generated project: ' + ', '.join(missing))
PY
}

check_app() {
  local identifier older
  process_snapshot "$RUN/helpers-before.txt"
  generate_project

  if [[ "$CLEAN" -eq 1 ]]; then
    step 'clean the package build' swift package --package-path StenoKit --scratch-path "$BUILD/package" clean
    step 'clean the app build' xcodebuild clean -project Steno.xcodeproj -scheme Steno -configuration Debug \
      -destination 'platform=macOS' -derivedDataPath "$BUILD/DerivedData" CODE_SIGNING_ALLOWED=NO
  fi

  # GitHub and the releases have an older compiler, which refuses some code that a newer one takes.
  if older="$(python3 scripts/ci/older-xcode.py --available 2>&1)"; then
    step 'older Xcode' python3 scripts/ci/older-xcode.py --output "$BUILD/older-xcode"
  else
    echo "older Xcode: $older" >> "$RUN/not-run.txt"
  fi

  # shellcheck disable=SC2016
  echo 'PRODUCT_BUNDLE_IDENTIFIER = io.stenoapp.steno.localcheck.$(TARGET_NAME:rfc1034identifier)' > "$RUN/identity.xcconfig"
  step 'build' bash scripts/ci/build-tests.sh --output "$BUILD" --xcconfig "$RUN/identity.xcconfig"
  identifier="$(defaults read "$BUILD/DerivedData/Build/Products/Debug/Steno.app/Contents/Info" CFBundleIdentifier)"
  if [[ "$identifier" != io.stenoapp.steno.localcheck.* ]]; then
    echo "Error: the test build has the bundle ID $identifier, not a test one." >&2
    exit 1
  fi

  step 'package tests' python3 scripts/ci/package-tests.py --log "$RUN/swift-test.log" --scratch-path "$BUILD/package"
  step 'prompt verification policy' bash scripts/test-whisper-prompt-verification.sh
  step 'window recovery policy' bash scripts/test-whisper-window-recovery.sh
  step 'app tests' python3 scripts/ci/hosted-tests.py --xctestrun-directory "$BUILD/DerivedData/Build/Products" \
    --output "$RUN/hosted" --renders "${STENO_RENDERS:-$RUN/renders}"
}

find_folder() {
  local candidate
  for candidate in "$@"; do
    if [[ -n "$candidate" && -d "$candidate" ]]; then (cd "$candidate" && pwd -P); return; fi
  done
}

check_engine() {
  local main engine recordings
  # Neither the engine nor the recordings are in Git. A worktree can use the
  # ones in the repository's main folder.
  main="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
  engine="$(find_folder "${STENO_WHISPER_ROOT:-}" "$ROOT/vendor/whisper.cpp" "$main/vendor/whisper.cpp")"
  recordings="$(find_folder "${STENO_RECORDINGS:-}" "$ROOT/research/benchmarks/fixtures/audio" "$main/research/benchmarks/fixtures/audio")"
  if [[ -z "$engine" ]]; then
    printf '%s: the speech engine is not on this Mac\n' 'speech engine tests' 'recorded speech check' >> "$RUN/not-run.txt"
    return
  fi
  export STENO_WHISPER_ROOT="$engine" STENO_SWIFT_SCRATCH_PATH="$BUILD/engine-package"
  if [[ "$CLEAN" -eq 1 ]]; then STENO_SWIFT_SCRATCH_PATH="$RUN/engine-package"; fi
  step 'engine tests, graphics processor' bash scripts/ci/runtime-checks.sh --backend metal --root "$engine" --output "$RUN/engine-metal"
  # Only the slower run reaches a cancel in the middle of the work.
  step 'engine tests, processor only' bash scripts/ci/runtime-checks.sh --backend cpu --root "$engine" --output "$RUN/engine-cpu"
  export STENO_WHISPER_BUILD_DIR="$RUN/engine-metal/build-steno"
  step 'public benchmark' env STENO_CI_BENCHMARK_OUTPUT="$RUN/benchmark" bash scripts/ci/benchmark.sh
  if [[ -z "$recordings" ]]; then
    echo 'recorded speech check: the recordings are not on this Mac' >> "$RUN/not-run.txt"
    return
  fi
  step 'recorded speech check' bash scripts/ci/recorded-speech.sh --recordings "$recordings" --output "$RUN/recorded-speech"
}

SETTINGS_BEFORE="$(settings_hash)"
step 'quick checks' bash scripts/ci/policy-checks.sh
if [[ "$SCOPE" != documents ]]; then check_app; fi
if [[ "$SCOPE" == engine ]]; then check_engine; fi
if [[ "$SCOPE" != documents ]]; then
  LEFTOVERS_CHECKED=1
  check_leftovers
fi
check_settings

python3 - "$RUN" "$SCOPE" "$SECONDS" "$RESULT" <<'PY'
import json, pathlib, platform, subprocess, sys

run, scope, seconds, result = pathlib.Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]), sys.argv[4]

def read(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout.strip()

steps = [dict(zip(('name', 'seconds', 'summary'), line.split('\t')))
         for line in (run / 'steps.tsv').read_text().splitlines()]
not_run = (run / 'not-run.txt').read_text().splitlines()
if result:
    pathlib.Path(result).write_text(json.dumps({
        'commit': read('git', 'rev-parse', 'HEAD'), 'tree': read('git', 'rev-parse', 'HEAD^{tree}'),
        'clean': not read('git', 'status', '--porcelain'), 'scope': scope, 'seconds': seconds,
        'macos': platform.mac_ver()[0],
        'xcode': read('xcodebuild', '-version').replace('\n', ' ') if scope != 'documents' else '',
        'steps': [{**step, 'seconds': int(step['seconds'])} for step in steps], 'not_run': not_run,
        'settings_changed': (run / 'settings-changed').exists()}, indent=2) + '\n')
print(f'Finished in {seconds // 60} min {seconds % 60} s.')
for item in not_run:
    print(f'NOT RUN: {item}')
print('Everything that ran passed, but not everything ran.' if not_run else 'All local checks passed.')
PY
