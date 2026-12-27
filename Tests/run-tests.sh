#!/bin/sh
# 用法：DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer ./Tests/run-tests.sh
# 可选环境变量：BAZELISK（默认取仓库内 .tools/bin/bazelisk）、BAZEL_OUTPUT_ROOT。
# 全部自检走仓内自研 selfCheck 执行器，不加载 XCTest / Xcode 测试运行时。
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BAZELISK="${BAZELISK:-$ROOT/../.tools/bin/bazelisk}"
[ -x "$BAZELISK" ] || BAZELISK="$(command -v bazelisk || command -v bazel)"
OUTPUT_ROOT="${BAZEL_OUTPUT_ROOT:-$ROOT/../.bazel_out}"
"$BAZELISK" \
  --output_user_root="$OUTPUT_ROOT" \
  build //Tests:core_logic_selfcheck \
  --apple_platform_type=macos --config=debug "$@"
exec "$ROOT/bazel-bin/Tests/core_logic_selfcheck"
