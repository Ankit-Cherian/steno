#!/usr/bin/env bash
# Local validation for contributors and coding agents. It regenerates the Xcode
# project with the pinned XcodeGen, runs the package tests, builds the app, runs
# the hosted tests, and fails if a test helper process outlived the run.
# CI runs the same checks in its own jobs; this does not replace them.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLEAN=0

usage() {
  cat <<'USAGE'
Usage: scripts/check.sh [--clean]

  --clean  Discard the package build and the derived data first. Use it after a
           shared struct or enum changes shape, when an incremental build can
           compile but crash at run time.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean) CLEAN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$(uname -s)" == Darwin ]] || { echo 'Error: scripts/check.sh requires macOS.' >&2; exit 1; }
cd "$ROOT"

# Test hosts can fail to launch from protected folders such as Desktop, so the
# derived data lives under /private/tmp, one directory per checkout.
CHECKOUT_ID="$(printf '%s' "$ROOT" | shasum -a 256 | cut -c1-12)"
DERIVED_DATA="/private/tmp/steno-check-$CHECKOUT_ID/DerivedData"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/steno-local-check.XXXXXX")"
# Keep renders only when the caller chose an output directory.
export STENO_OVERLAY_RENDER_OUTPUT="${STENO_OVERLAY_RENDER_OUTPUT:-$TEST_DIR/overlay}"
export TEST_RUNNER_STENO_UI_RENDER_OUTPUT="${TEST_RUNNER_STENO_UI_RENDER_OUTPUT:-$TEST_DIR/windows}"

# Compare helper identities. Never write process arguments to disk or to the log.
process_snapshot() {
  python3 - "$DERIVED_DATA/" <<'PY' | LC_ALL=C sort -u > "$1"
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

for row in subprocess.check_output(['ps', '-Aww', '-o', 'pid=', '-o', 'command='], text=True, errors='replace').splitlines():
    fields = row.split()
    if len(fields) < 2 or not fields[0].isdigit():
        continue
    path = executable(fields[1:])
    if '.app/Contents/' in path and not path.startswith(sys.argv[1]):
        continue
    name = Path(path).name
    if (name in ('steno-whisper-runtime', 'whisper-cli', 'fake-runtime')
            or (name == 'runtime' and ('/steno-' in path or '/vad-integrity-' in path))
            or re.fullmatch(r'(?:fake|failing)-whisper[-\w]*\.sh', name)):
        print(fields[0], path)
PY
}

check_leftovers() {
  # Give exiting helpers a moment to be reaped before judging them.
  sleep 2
  process_snapshot "$TEST_DIR/after.txt"
  local leftovers
  leftovers="$(LC_ALL=C comm -13 "$TEST_DIR/before.txt" "$TEST_DIR/after.txt")"
  if [[ -n "$leftovers" ]]; then
    echo 'Error: test helper processes were left running:' >&2
    echo "$leftovers" >&2
    echo 'Find the test that started them; this script does not stop them.' >&2
    return 1
  fi
  echo 'No test helper processes were left running.'
}

LEFTOVERS_CHECKED=0
finish() {
  local status=$?
  trap - EXIT
  # A failed step can also strand helpers; report them as well.
  if [[ "$LEFTOVERS_CHECKED" -eq 0 && -f "$TEST_DIR/before.txt" ]]; then
    check_leftovers || status=1
  fi
  rm -rf "$TEST_DIR"
  exit "$status"
}
trap finish EXIT
process_snapshot "$TEST_DIR/before.txt"

echo '==> Regenerate Steno.xcodeproj with the pinned XcodeGen'
PINNED_XCODEGEN="$(sed -n 's#.*XcodeGen/releases/download/\([0-9.]*\)/xcodegen.zip#\1#p' scripts/ci/tools.sh)"
XCODEGEN="$ROOT/build/ci-tools/xcodegen/xcodegen/bin/xcodegen"
if [[ ! -x "$XCODEGEN" || "$("$XCODEGEN" --version 2>/dev/null)" != *"$PINNED_XCODEGEN"* ]]; then
  bash scripts/ci/tools.sh xcodegen
fi
"$XCODEGEN" generate --quiet
# A stale project can silently skip both app and test files.
python3 - <<'PY'
from pathlib import Path
project = Path('Steno.xcodeproj/project.pbxproj').read_text()
missing = [str(path) for folder in ('Steno', 'StenoTests') for path in sorted(Path(folder).rglob('*.swift'))
           if f'/* {path.name} in Sources */' not in project]
if missing:
    raise SystemExit('Error: Swift sources missing from the generated project: ' + ', '.join(missing))
PY

if [[ "$CLEAN" -eq 1 ]]; then
  echo '==> Discard the package build and derived data'
  swift package --package-path StenoKit clean
  rm -rf "/private/tmp/steno-check-$CHECKOUT_ID"
fi

echo '==> Package tests'
swift test --package-path StenoKit

echo '==> Build the app'
xcodebuild build -project Steno.xcodeproj -scheme Steno -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO

echo '==> Hosted tests'
xcodebuild test -project Steno.xcodeproj -scheme Steno -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO

LEFTOVERS_CHECKED=1
check_leftovers
echo 'All local checks passed.'
