#!/usr/bin/env bash
# Compile the package tests, and the app with its hosted tests, at the same time.
#
# Each build leaves processor cores idle while it plans, links or waits for one
# module, so together they finish sooner than one after the other. Nothing is
# tested here, so sharing the machine cannot disturb a test. Both builds must
# succeed, and both logs are printed whatever happens.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ $# -eq 0 ]] || { echo "Usage: $0" >&2; exit 2; }
cd "$ROOT" || exit 1
mkdir -p build/ci || exit 1

# The package test step must pass the same options, or it compiles again. The
# index is an editor feature that no check reads.
build_package_tests() {
  swift build --package-path StenoKit --build-tests --enable-code-coverage --disable-index-store
}

# One instrumented Debug build of the app and its tests.
build_app() {
  xcodebuild build-for-testing -project Steno.xcodeproj -scheme Steno \
    -configuration Debug -destination 'platform=macOS' -derivedDataPath build/ci/DerivedData \
    -enableCodeCoverage YES COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO
}

SECONDS=0
{ build_package_tests; status=$?; echo "Finished after $SECONDS seconds with exit status $status."; exit "$status"; } > build/ci/package-build.log 2>&1 &
package=$!
{ build_app; status=$?; echo "Finished after $SECONDS seconds with exit status $status."; exit "$status"; } > build/ci/app-build.log 2>&1 &
app=$!

package_status=0; app_status=0
wait "$package" || package_status=$?
wait "$app" || app_status=$?
for log in package-build app-build; do
  echo "::group::$log"
  cat "build/ci/$log.log"
  echo "::endgroup::"
done
tail -n 1 build/ci/package-build.log build/ci/app-build.log
if [[ "$package_status" -ne 0 ]]; then echo "Error: the package tests did not build (exit status $package_status)." >&2; fi
if [[ "$app_status" -ne 0 ]]; then echo "Error: the app and its hosted tests did not build (exit status $app_status)." >&2; fi
[[ "$package_status" -eq 0 && "$app_status" -eq 0 ]]
