#!/usr/bin/env bash
# Cleanup must not make any recorded sample worse than the recognizer left it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RECORDINGS='' OUTPUT=''
usage() { echo "Usage: $0 --recordings DIRECTORY --output NEW_DIRECTORY" >&2; exit 2; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recordings) RECORDINGS="${2:?--recordings requires a path}"; shift 2 ;;
    --output) OUTPUT="${2:?--output requires a path}"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$RECORDINGS" && -n "$OUTPUT" ]] || usage
ENGINE="${STENO_WHISPER_ROOT:-$ROOT/vendor/whisper.cpp}"
CLI="${STENO_WHISPER_BUILD_DIR:-$ENGINE/build}/bin/whisper-cli"
LEXICON="$ROOT/research/benchmarks/lexicon.json"
mkdir "$OUTPUT"

# The manifest is in Git. The recordings it names are not.
python3 - "$ROOT/research/benchmarks/manifest.json" "$RECORDINGS" "$OUTPUT/manifest.json" <<'PY'
import json, pathlib, sys
manifest, recordings = json.loads(pathlib.Path(sys.argv[1]).read_text()), pathlib.Path(sys.argv[2])
for sample in manifest['samples']:
    sample['audioPath'] = str((recordings / pathlib.Path(sample['audioPath']).name).resolve(strict=True))
pathlib.Path(sys.argv[3]).write_text(json.dumps(manifest, indent=2) + '\n')
PY

SWIFT_ARGS=(--package-path "$ROOT/StenoKit")
if [[ -n "${STENO_SWIFT_SCRATCH_PATH:-}" ]]; then SWIFT_ARGS+=(--scratch-path "$STENO_SWIFT_SCRATCH_PATH"); fi
benchmark() { swift run "${SWIFT_ARGS[@]}" StenoBenchmarkCLI "$@"; }

benchmark run-all --manifest "$OUTPUT/manifest.json" --lexicon "$LEXICON" \
  --whisper-cli "$CLI" --model "$ENGINE/models/ggml-small.en.bin" --threads 8 --default-language en \
  --raw-output "$OUTPUT/raw_engine.json" --pipeline-output "$OUTPUT/steno_pipeline.json" \
  --mac-sanity "$OUTPUT/mac_sanity.json" --report-output "$OUTPUT/REPORT.md"
benchmark validate-report --report "$OUTPUT/REPORT.md"
benchmark validate-pipeline --pipeline "$OUTPUT/steno_pipeline.json" --manifest "$OUTPUT/manifest.json" --lexicon "$LEXICON" \
  --max-wer-delta 0 --max-cer-delta 0 --max-regressed-samples 0
