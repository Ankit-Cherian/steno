#!/usr/bin/env bash
# Runs the native build script unchanged, but stops it where compiling would
# begin. Only CMake's configuration is left behind. The C++ scan does this before
# tracing starts, because the tracer makes each of CMake's compiler probes slow.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STENO_REAL_CMAKE="$(command -v cmake)"
export STENO_REAL_CMAKE
SHIM="$(mktemp -d "${TMPDIR:-/tmp}/steno-configure.XXXXXX")"
trap 'rm -f "$SHIM/cmake" "$SHIM/configured"; rmdir "$SHIM"' EXIT
cat > "$SHIM/cmake" <<'CMAKE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == --build ]]; then
  : > "$(dirname "$0")/configured"
  exit 75
fi
exec "$STENO_REAL_CMAKE" "$@"
CMAKE
chmod +x "$SHIM/cmake"

STATUS=0
PATH="$SHIM:$PATH" bash "$ROOT_DIR/scripts/build-whisper-runtime-helper.sh" || STATUS=$?
[[ "$STATUS" -eq 75 && -f "$SHIM/configured" ]] || {
  echo "Error: the native build did not stop after configuring (exit status $STATUS)." >&2
  exit 1
}
echo "Configured the native build. Nothing was compiled."
