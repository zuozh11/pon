#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-release}"
case "$mode" in
    debug|release) flags=(-c "$mode") ;;
    lab) flags=(-c release --scratch-path "$PWD/.build/lab" -Xswiftc -DISLE_LAB) ;;
    *) echo "Usage: $0 [debug|release|lab]" >&2; exit 2;;
esac
identity="${WINDOWISLE_SIGN_IDENTITY:-EdgeIsland Local Signing}"
bundle="${WINDOWISLE_BUNDLE_ID:-local.zuozhi.EdgeIsland}"
if [[ "$identity" != "-" ]] && ! security find-identity -p codesigning | grep -Fq "\"$identity\""; then
    echo "未找到签名身份 $identity。可以用 WINDOWISLE_SIGN_IDENTITY 指定本机已有证书。" >&2
    exit 1
fi
swift build "${flags[@]}"
dir="$(swift build "${flags[@]}" --show-bin-path)"
app="$PWD/out/$mode/WindowIsle.app"
mkdir -p "$PWD/out/$mode"
stage="$(mktemp -d "$PWD/out/$mode/stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
candidate="$stage/WindowIsle.app"
mkdir -p "$candidate/Contents/"{MacOS,Resources}
cp "$dir/WindowIsle" "$candidate/Contents/MacOS/"
if [[ "$mode" == release ]] && LC_ALL=C grep -aEq -- '--(simulate-no-taps|showcase|verify-windows|gallery|inspect-overview)|local.windowisle.fixture' "$candidate/Contents/MacOS/WindowIsle"; then
    echo "正式版意外包含验收工具，已停止打包。" >&2
    exit 1
fi
cp Resources/Info.plist "$candidate/Contents/"
plutil -replace CFBundleIdentifier -string "$bundle" "$candidate/Contents/Info.plist"
cp Resources/*LICENSE* "$candidate/Contents/Resources/"
cp -R Sources/WindowIsle/Localization/*.lproj "$candidate/Contents/Resources/"
for file in AppIcon.icns AppIcon.png; do
    if [[ -f "Resources/$file" ]]; then cp "Resources/$file" "$candidate/Contents/Resources/"; fi
done
codesign --force --timestamp=none --sign "$identity" "$candidate"
codesign --verify --strict --verbose=1 "$candidate"
codesign -d -r- "$candidate"
if [[ -d "$app" ]]; then mv "$app" "$stage/old.app"; fi
mv "$candidate" "$app"
echo "$app"
