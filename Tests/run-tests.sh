#!/bin/sh
# 用法：DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer ./Tests/run-tests.sh
# 可选环境变量：BAZELISK（默认取仓库内 .tools/bin/bazelisk）、BAZEL_OUTPUT_ROOT。
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BAZELISK="${BAZELISK:-$ROOT/../.tools/bin/bazelisk}"
[ -x "$BAZELISK" ] || BAZELISK="$(command -v bazelisk || command -v bazel)"
OUTPUT_ROOT="${BAZEL_OUTPUT_ROOT:-$ROOT/../.bazel_out}"
exec "$BAZELISK" \
  --output_user_root="$OUTPUT_ROOT" \
  test //Tests:core_logic_tests \
  --apple_platform_type=macos --config=debug \
  --run_under="$PWD/Tests/xctest-runner.sh" "$@"
