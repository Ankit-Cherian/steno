# shellcheck shell=bash
# Sourced by the runtime checks and by the disk image build.
#
# Runs package tests that require the retained helper to serve every request
# itself. The engine falls back to the one-shot helper, which would otherwise
# hide a broken one. Each test must also leave the expected receipt: a filter
# that matches nothing and a test that returns early both succeed.
#
# SWIFT_TEST holds the command to run the package tests with.
# Usage: retained_helper_serves LOG RECEIPTS EXPECTED SETTING... -- TEST...
retained_helper_serves() {
  local log="$1" receipts="$2" expected="$3" name filter=""
  shift 3
  local settings=()
  while [[ "$1" != -- ]]; do
    settings+=("$1")
    shift
  done
  shift
  for name in "$@"; do
    filter="${filter:+$filter|}$name"
  done
  mkdir "$receipts" || return 1
  if ! env "${settings[@]}" STENO_TEST_REQUIRE_RETAINED_HELPER=1 "STENO_TEST_RETAINED_RECEIPTS=$receipts" \
    "${SWIFT_TEST[@]}" --filter "$filter" >>"$log" 2>&1; then
    return 1
  fi
  for name in "$@"; do
    if [[ "$(cat "$receipts/$name" 2>/dev/null)" != "$expected" ]]; then
      echo "Error: $name did not report '$expected'." | tee -a "$log" >&2
      return 1
    fi
  done
}
