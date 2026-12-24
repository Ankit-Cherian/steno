#!/usr/bin/env bash
# Builds the preview DMG while prompt scoring runs on the same runner. Scoring
# has no time limits and only reads the native libraries, which packaging never
# rebuilds. The protocol suite is timed and uses the helper that packaging
# relinks, so it must run on its own afterwards.
set -uo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ $# -eq 2 ]] || { echo "Usage: $0 WHISPER_ROOT FAST_STAGE_OUTPUT" >&2; exit 2; }
LOG="$2/scoring-stage.log"
# Creating the log first makes a missing fast stage fail before any work.
: > "$LOG" || exit 1

bash "$ROOT_DIR/scripts/ci/runtime-checks.sh" --stage scoring --backend cpu --root "$1" --output "$2" > "$LOG" 2>&1 &
SCORING_PID=$!
PREVIEW=0
bash "$ROOT_DIR/scripts/release-dmg.sh" --unsigned-preview || PREVIEW=$?
SCORING=0
wait "$SCORING_PID" || SCORING=$?
echo "==> prompt scoring, which ran beside the preview build"
cat "$LOG"
echo "Preview build exit status: $PREVIEW. Prompt scoring exit status: $SCORING."
[[ "$PREVIEW" -eq 0 && "$SCORING" -eq 0 ]]
