#!/usr/bin/env bash
# Compile the package tests, and the app with its hosted tests, at the same time.
#
# Each build leaves processor cores idle while it plans, links or waits for one
# module, so together they finish sooner than one after the other. Nothing is
# tested here, so sharing the machine cannot disturb a test. Both builds must
# succeed, and both logs are printed whatever happens.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUTPUT="$ROOT/build/ci"
PACKAGE_OPTIONS=()
APP_OPTIONS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) OUTPUT="${2:?--output requires a path}"; PACKAGE_OPTIONS=(--scratch-path "$OUTPUT/package"); shift 2 ;;
    --xcconfig) APP_OPTIONS=(-xcconfig "${2:?--xcconfig requires a path}"); shift 2 ;;
    *) echo "Usage: $0 [--output DIRECTORY] [--xcconfig FILE]" >&2; exit 2 ;;
  esac
done
cd "$ROOT" || exit 1
mkdir -p "$OUTPUT" || exit 1

# A compiler warning is an error in both, except for what macOS has deprecated:
# that depends on the Xcode version, not on the change. The last flag wins, so
# Xcode's own SWIFT_TREAT_WARNINGS_AS_ERRORS, which it adds at the end, stays out.
#
# The package test step must pass the same options, or it compiles again. The
# index is an editor feature that no check reads.
build_package_tests() {
  swift build --package-path StenoKit --build-tests --enable-code-coverage --disable-index-store \
    -Xswiftc -warnings-as-errors -Xswiftc -Wwarning -Xswiftc DeprecatedDeclaration \
    ${PACKAGE_OPTIONS[@]+"${PACKAGE_OPTIONS[@]}"}
}

# One instrumented Debug build of the app and its tests.
build_app() {
  xcodebuild build-for-testing -project Steno.xcodeproj -scheme Steno \
    -configuration Debug -destination 'platform=macOS' -derivedDataPath "$OUTPUT/DerivedData" \
    ${APP_OPTIONS[@]+"${APP_OPTIONS[@]}"} \
    'OTHER_SWIFT_FLAGS=$(inherited) -warnings-as-errors -Wwarning DeprecatedDeclaration' \
    -enableCodeCoverage YES COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO
}

SECONDS=0
{ build_package_tests; status=$?; echo "Finished after $SECONDS seconds with exit status $status."; exit "$status"; } > "$OUTPUT/package-build.log" 2>&1 &
package=$!
{ build_app; status=$?; echo "Finished after $SECONDS seconds with exit status $status."; exit "$status"; } > "$OUTPUT/app-build.log" 2>&1 &
app=$!

package_status=0; app_status=0
wait "$package" || package_status=$?
wait "$app" || app_status=$?
for log in package-build app-build; do
  echo "::group::$log"
  cat "$OUTPUT/$log.log"
  echo "::endgroup::"
done
tail -n 1 "$OUTPUT/package-build.log" "$OUTPUT/app-build.log"
if [[ "$package_status" -ne 0 ]]; then echo "Error: the package tests did not build (exit status $package_status)." >&2; fi
if [[ "$app_status" -ne 0 ]]; then echo "Error: the app and its hosted tests did not build (exit status $app_status)." >&2; fi
[[ "$package_status" -eq 0 && "$app_status" -eq 0 ]]
