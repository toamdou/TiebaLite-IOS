#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:-booted}
work=$(mktemp -d "${TMPDIR:-/tmp}/bitmap-check.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
unzip -q bazel-bin/App.ipa -d "$work"
xcrun simctl install "$device" "$work"/Payload/*.app
SIMCTL_CHILD_TIEBA_UI_TEST=1 SIMCTL_CHILD_TIEBA_UI_BITMAP_CHECK=1 \
  xcrun simctl launch --terminate-running-process --stdout="$work/result" "$device" com.tiebalite.app
for ((i=0; i<100; i++)); do
  if grep -F '[SELF-CHECK] bitmap release' "$work/result" 2>/dev/null; then
    grep -qF '[SELF-CHECK] bitmap release PASS' "$work/result"
    exit 0
  fi
  sleep 0.1
done
echo 'Bitmap release self-check produced no result' >&2
exit 2
