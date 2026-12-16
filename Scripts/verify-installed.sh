#!/bin/bash
# An external client of the signed app. No product code is linked or injected.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--live" ]]; then
    echo 'Usage: Scripts/verify-installed.sh --live'
    echo '需提前启动正式版本，使用单屏与默认操作设置。将打开专用测试窗口、移动鼠标、发送按键。'
    exit 2
fi
codesign --verify --strict /Applications/WindowIsle.app
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
Scripts/Fixtures/build.sh "$work"
swiftc -O Scripts/Fixtures/ObserveInstalled.swift -o "$work/ObserveInstalled"
"$work/ObserveInstalled" "$work"
