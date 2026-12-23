#!/usr/bin/env bash
# Build Steno for a CodeQL scan with only the compilers under CodeQL's tracer.
#
# CodeQL reads a compiled language by watching the compiler run. Its macOS tracer
# also forces every universal tool it can see to run translated, so tracing the
# whole build spends most of its time in Xcode's and CMake's own work, which
# compiles nothing. Here the build tools run natively, and each compiler call for
# project source goes through CodeQL's own runner. check-codeql-sources.py then
# proves that the scan read every source file.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LANGUAGE="${1:-}"
[[ $# -eq 1 && ( "$LANGUAGE" == swift || "$LANGUAGE" == c-cpp ) ]] || { echo "Usage: $0 swift|c-cpp" >&2; exit 2; }

die() { echo "Error: $*" >&2; exit 1; }

# An empty value on the workflow step keeps the tracer out of the build tools.
[[ -z "${DYLD_INSERT_LIBRARIES:-}" ]] || die 'the build itself must start outside the tracer; set DYLD_INSERT_LIBRARIES to an empty value on this step.'
unset DYLD_INSERT_LIBRARIES
[[ -x "${CODEQL_RUNNER:-}" ]] || die 'CODEQL_RUNNER is missing; run this after codeql-action/init with build-mode manual.'
[[ -f "${SEMMLE_PRELOAD_libtrace:-}" ]] || die 'the CodeQL tracer library is missing.'

SHIMS="$ROOT/build/codeql-shims"
mkdir -p "$ROOT/build"
mkdir "$SHIMS" || die "$SHIMS must not exist yet; wrappers are written fresh for each scan."

# Xcode passes compilers a reduced environment, so the tracer's settings are
# written into each wrapper instead of being inherited.
tracer_environment() {
  local name
  while IFS= read -r name; do
    printf 'export %s=%q\n' "$name" "${!name}"
  done < <(compgen -e | grep -E '^(CODEQL_|SEMMLE_|ODASA_)')
  printf 'export DYLD_INSERT_LIBRARIES=%q\n' "$SEMMLE_PRELOAD_libtrace"
}

# write_shim NAME COMMAND...: run COMMAND, then the caller's arguments, traced.
write_shim() {
  local name="$1"; shift
  {
    echo '#!/bin/bash'
    tracer_environment
    printf 'exec %q' "$CODEQL_RUNNER"
    if [[ $# -gt 0 ]]; then printf ' %q' "$@"; fi
    echo ' "$@"'
  } > "$SHIMS/$name"
  chmod 0700 "$SHIMS/$name"
}

build_swift() {
  local swiftc manifest_api
  swiftc="$(xcrun --find swiftc)"
  write_shim swiftc "$swiftc"
  # Xcode's in-process driver would never start the wrapper, and a compilation
  # cache could satisfy a file without compiling it.
  xcodebuild build -project "$ROOT/Steno.xcodeproj" -scheme Steno \
    -configuration Debug -destination 'generic/platform=macOS' \
    -derivedDataPath "$ROOT/build/codeql-swift" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    SWIFT_EXEC="$SHIMS/swiftc" SWIFT_USE_INTEGRATED_DRIVER=NO \
    COMPILATION_CACHE_ENABLE_CACHING=NO SWIFT_ENABLE_COMPILE_CACHE=NO
  # The package manifest is Swift source too. Xcode compiles it on its own while
  # it loads the package, so it is compiled once more here for the scan.
  manifest_api="$(dirname "$(dirname "$swiftc")")/lib/swift/pm/ManifestAPI"
  [[ -d "$manifest_api" ]] || die 'the Swift package manifest library is missing.'
  "$SHIMS/swiftc" -swift-version 6 -package-description-version 6.2.0 \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" -I "$manifest_api" \
    -c "$ROOT/StenoKit/Package.swift" -o "$ROOT/build/codeql-swift/Package.o"
}

build_cpp() {
  local clang real_xcrun
  clang="$(xcrun --find clang++)"
  real_xcrun="$(command -v xcrun)"
  write_shim compiler-launcher
  write_shim clang++ "$clang"
  # The build script compiles the helper with "xcrun clang++". Only that call is
  # traced; every other use of xcrun reaches the real tool.
  cat > "$SHIMS/xcrun" <<SHIM
#!/bin/bash
if [[ "\${1:-}" == clang++ ]]; then
  shift
  export SDKROOT="\${SDKROOT:-\$($real_xcrun --sdk macosx --show-sdk-path)}"
  exec "$SHIMS/clang++" "\$@"
fi
exec "$real_xcrun" "\$@"
SHIM
  chmod 0700 "$SHIMS/xcrun"
  # CMake runs every compile, and no link, through the launcher. The compile
  # database lets the source check know what the build compiled.
  PATH="$SHIMS:$PATH" \
    CMAKE_C_COMPILER_LAUNCHER="$SHIMS/compiler-launcher" \
    CMAKE_CXX_COMPILER_LAUNCHER="$SHIMS/compiler-launcher" \
    CMAKE_EXPORT_COMPILE_COMMANDS=ON \
    bash "$ROOT/scripts/build-whisper-runtime-helper.sh"
}

case "$LANGUAGE" in
  swift) build_swift ;;
  c-cpp) build_cpp ;;
esac
