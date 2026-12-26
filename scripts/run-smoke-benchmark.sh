#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

if (( $# > 1 )); then
  echo "Usage: scripts/run-smoke-benchmark.sh [new-output-directory]" >&2
  exit 2
fi

# Never replace a recognition run with scripted transcripts.
if (( $# )); then
  OUTPUT="$1"
  mkdir -- "$OUTPUT"
else
  mkdir -p research/benchmarks/generated
  OUTPUT="$(mktemp -d research/benchmarks/generated/synthetic.XXXXXXXX)"
fi
cleanup() {
  if [[ -n "$WORKSPACE" ]]; then rm -rf -- "$WORKSPACE"; fi
  # Keep any evidence already written, including a failed validation.
  rmdir -- "$OUTPUT" 2>/dev/null || true
}
WORKSPACE=""
trap cleanup EXIT
WORKSPACE="$(mktemp -d "${TMPDIR:-/tmp}/steno-smoke.XXXXXX")"
"${PYTHON_BIN:-python3}" "$SCRIPT_DIR/prepare-smoke-fixtures.py" research/benchmarks/manifest.json "$WORKSPACE/inputs"
MANIFEST="$WORKSPACE/inputs/manifest.json"
LEXICON=research/benchmarks/lexicon.json
cp "$MANIFEST" "$OUTPUT/manifest.json"

SWIFT_ARGS=(--package-path StenoKit)
if [[ -n "${STENO_SWIFT_SCRATCH_PATH:-}" ]]; then
  SWIFT_ARGS+=(--scratch-path "$STENO_SWIFT_SCRATCH_PATH")
fi
benchmark() { swift run "${SWIFT_ARGS[@]}" StenoBenchmarkCLI "$@"; }

echo "==> Synthetic cleanup check using scripted transcripts"
benchmark run-all \
  --manifest "$MANIFEST" --lexicon "$LEXICON" \
  --raw-output "$OUTPUT/raw_engine.json" --pipeline-output "$OUTPUT/steno_pipeline.json" \
  --mac-sanity "$OUTPUT/mac_sanity.json" --report-output "$OUTPUT/REPORT.md" \
  --whisper-cli "$WORKSPACE/inputs/fake-whisper-cli.sh" --model "$WORKSPACE/inputs/fake-model.bin" \
  --default-language en
benchmark validate-report --report "$OUTPUT/REPORT.md"
benchmark validate-pipeline \
  --pipeline "$OUTPUT/steno_pipeline.json" --manifest "$MANIFEST" --lexicon "$LEXICON" \
  --max-wer-delta 0 --max-cer-delta 0 --max-regressed-samples 0

echo "Synthetic cleanup check passed. Speech recognition was not measured."
echo "Report: $OUTPUT/REPORT.md"
