#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:-}
if [[ -z "$device" ]]; then
  device=$(simslim list --booted | awk '/iOS/ && /slim/ {print $1; exit}')
fi
if [[ -z "$device" || "$device" == booted ]]; then
  echo 'Choose a booted iOS simulator managed by simslim' >&2
  exit 2
fi
simslim verify "$device"
work=$(mktemp -d "${TMPDIR:-/tmp}/bitmap-check.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
unzip -q bazel-bin/App.ipa -d "$work"
xcrun simctl install "$device" "$work"/Payload/*.app
SIMCTL_CHILD_TIEBA_UI_TEST=1 SIMCTL_CHILD_TIEBA_UI_BITMAP_CHECK=1 python3 - "$device" <<'PY'
import os, select, subprocess, sys, time
with subprocess.Popen(['xcrun', 'simctl', 'launch', '--terminate-running-process', '--console',
                       sys.argv[1], 'com.tiebalite.app'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
    try:
        deadline = time.monotonic() + 30
        data = b''
        while time.monotonic() < deadline:
            if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                break
            chunk = os.read(process.stdout.fileno(), 8192)
            if not chunk:
                break
            data = data[-128:] + chunk
            for result in (b'PASS', b'FAIL'):
                marker = b'[SELF-CHECK] bitmap release ' + result
                if marker in data:
                    print(marker.decode())
                    sys.exit(0 if result == b'PASS' else 1)
        sys.exit('Bitmap release self-check produced no result')
    finally:
        process.terminate()
PY
