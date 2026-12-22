#!/bin/bash
# Render exercise animations as one contact sheet (PNG) to review by eye: a row per
# exercise, the rep at evenly spaced stills, drawn by the app's own FigureRenderer. Prints joint bends,
# the share of the worked muscles the camera shows, and the GPU time per still.
#
# Usage: Scripts/pose-sheet.sh [-f frames] [-o out.png] [--light] exercise_id...
#   Scripts/pose-sheet.sh hack_squat leg_press
#   Scripts/pose-sheet.sh -f 6 -o ~/Desktop/rows.png seated_cable_row
#   Scripts/pose-sheet.sh --all              # every exercise that has a pose
#
# Runs the gated renderPoseSheet "test" (TriGeniusTests/Tools/PoseSheet.swift) on macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

FRAMES=4
OUT="pose-sheet.png"
IDS=()
while [[ $# -gt 0 ]]; do
	case "$1" in
	-f) FRAMES="$2"; shift 2 ;;
	-o) OUT="$2"; shift 2 ;;
	--light) export TEST_RUNNER_POSE_SHEET_LIGHT=1; shift ;;
	--all)
		IDS+=($(python3 -c 'import json; print(" ".join(json.load(open("TriGenius/Assets/Exercises/exercise-poses.json"))))'))
		shift
		;;
	-*) echo "error: unknown flag: $1" >&2; exit 1 ;;
	*) IDS+=("$1"); shift ;;
	esac
done
if [[ ${#IDS[@]} -eq 0 ]]; then
	echo "usage: Scripts/pose-sheet.sh [-f frames] [-o out.png] [--light] exercise_id... | --all" >&2
	exit 1
fi

LIST=$(IFS=,; echo "${IDS[*]}")
WORK=$(mktemp -d -t pose-sheet)
LOG="$WORK/xcodebuild.log"
export TEST_RUNNER_POSE_SHEET="$LIST" TEST_RUNNER_POSE_SHEET_FRAMES="$FRAMES"

if ! xcodebuild test -project TriGenius.xcodeproj -scheme TriGenius -destination 'platform=macOS' \
	-only-testing:TriGeniusTests/renderPoseSheet\(\) -allowProvisioningUpdates \
	-resultBundlePath "$WORK/result.xcresult" >"$LOG" 2>&1; then
	grep -E "error:|Expectation failed|failed" "$LOG" | head -20 >&2
	echo "error: render failed, full log: $LOG" >&2
	exit 1
fi

xcrun xcresulttool export attachments --path "$WORK/result.xcresult" --output-path "$WORK/attachments" >/dev/null
SRC=$(find "$WORK/attachments" -name '*.png' | head -1)
if [[ -z "$SRC" ]]; then
	echo "error: no sheet rendered, full log: $LOG" >&2
	exit 1
fi
cp "$SRC" "$OUT"
cat "$(find "$WORK/attachments" -name '*.txt' | head -1)"
rm -rf "$WORK"
echo "$OUT"
