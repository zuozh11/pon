#!/bin/bash
# Run without flags for a non-interactive build check. --live uses the desktop.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    ""|--live) ;;
    *) echo "Usage: $0 [--live]" >&2; exit 2 ;;
esac
swift test
for script in Scripts/*.sh Scripts/*.command Scripts/Fixtures/*.sh; do bash -n "$script"; done
Scripts/build.sh release
app="${PULL_OUTPUT_ROOT:-$PWD/out}/release/Pull.app"
plutil -lint "$app/Contents/Info.plist"
codesign --verify --strict --verbose=2 "$app"
[[ "${1:-}" == --live ]] || exit 0

# Never direct the gestures at a real user's window. Run in an unlocked session
# with no other interaction and quit the installed Pull copy first.
echo '开始桌面回放，会临时暂停三款旧工具并打开专用测试窗口。'
Scripts/check-live.sh --isolate
Scripts/check-live.sh --isolate --interface
Scripts/check-live.sh --isolate --multi
Scripts/check-live.sh --isolate --visuals
Scripts/check-live.sh --isolate --overview-actions
Scripts/check-live.sh --isolate --system-input
Scripts/check-live.sh --isolate --system-input --stress-chords
Scripts/check-live.sh --isolate --system-input --stress-presets
PULL_TEST_MODE=lab Scripts/check-live.sh --isolate --system-input --benchmark --queued-release
echo '全部验收通过。'
