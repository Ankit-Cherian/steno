#!/usr/bin/env bash
# Real-inference regression test for recordings longer than one 30-second
# window. Uses the public jfk sample, system speech and generated silence, so no
# recording is stored in the repository.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WHISPER_ROOT="${STENO_WHISPER_ROOT:-$ROOT_DIR/vendor/whisper.cpp}"
BUILD_DIR="${STENO_WHISPER_BUILD_DIR:-$WHISPER_ROOT/build-steno}"
HELPER="${STENO_TEST_RETAINED_HELPER:-$BUILD_DIR/bin/steno-whisper-runtime}"
MODEL="${STENO_TEST_WHISPER_MODEL:-$WHISPER_ROOT/models/ggml-small.en.bin}"
VAD_MODEL="${STENO_TEST_WHISPER_VAD:-$WHISPER_ROOT/models/ggml-silero-v6.2.0.bin}"
VOICE="${STENO_TEST_SPEECH_VOICE:-Samantha}"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/steno-long-dictation.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

python3 "$ROOT_DIR/scripts/test-whisper-long-dictation.py" \
  --helper "$HELPER" --model "$MODEL" --vad-model "$VAD_MODEL" --jfk "$WHISPER_ROOT/samples/jfk.wav" \
  --voice "$VOICE" --directory "$TEST_DIR"
