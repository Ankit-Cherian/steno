#!/usr/bin/env bash
# The quick checks: documents, workflow rules, code rules and the tests of the CI scripts.
# GitHub's Linux job and the local check both run this file.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
[[ $# -eq 0 ]] || { echo "Usage: $0" >&2; exit 2; }

[[ -z "$(git ls-files 'Steno.xcodeproj/*')" ]] || { echo 'Error: the Xcode project must stay generated and untracked.' >&2; exit 1; }
python3 scripts/ci/check-doc-links.py
python3 scripts/ci/check-policy.py
python3 scripts/ci/check-code-rules.py
python3 scripts/ci/check-past-bugs.py
for script in scripts/*.sh scripts/ci/*.sh; do bash -n "$script"; done
[[ -x build/ci-tools/actionlint/actionlint ]] || bash scripts/ci/tools.sh actionlint
build/ci-tools/actionlint/actionlint -shellcheck= -pyflakes=

# Each file in its own process, several at once. They mostly wait.
LOGS="$(mktemp -d "${TMPDIR:-/tmp}/steno-script-tests.XXXXXX")"
trap 'rm -rf "$LOGS"' EXIT
export LOGS
run_file() {
  python3 -m unittest "$1" > "$LOGS/$(basename "$1").log" 2>&1 && return
  echo "Failed: $1" >&2
  cat "$LOGS/$(basename "$1").log" >&2
  return 1
}
export -f run_file
printf '%s\0' scripts/ci/tests/test_*.py | xargs -0 -n 1 -P 8 bash -c 'run_file "$1"' _
files=(scripts/ci/tests/test_*.py)
python3 - "${#files[@]}" "$LOGS"/*.log <<'PY'
import re, sys
expected, logs = int(sys.argv[1]), sys.argv[2:]
counts = [re.search(r'^Ran (\d+) tests? in', open(log).read(), re.M) for log in logs]
if len(logs) != expected or not all(counts) or any(count[1] == '0' for count in counts):
    raise SystemExit('Error: a file of script tests ran no test.')
print(f'All {sum(int(count[1]) for count in counts)} script tests in {expected} files passed.')
PY
