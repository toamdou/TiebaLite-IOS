#!/bin/sh
# Bazel 在 macOS 上跑 swift_test 时需要显式给出 XCTest 运行时目录。
# 背景：本机 xcode-select 指向 CommandLineTools（没有 XCTest dylib），
# dyld 找不到 @rpath/libXCTestSwiftSupport.dylib；这里用 DEVELOPER_DIR
# （Bazel 构建时已指向 Xcode）补一条 fallback 搜索路径。
DEVELOPER="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export DYLD_FALLBACK_LIBRARY_PATH="${DEVELOPER}/Platforms/MacOSX.platform/Developer/usr/lib:${DEVELOPER}/Platforms/MacOSX.platform/Developer/Library/Frameworks"
exec "$@"
