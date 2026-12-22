#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-release}"
case "$mode" in
    debug|release) flags=(-c "$mode") ;;
    lab) flags=(-c release --scratch-path "$PWD/.build/lab" -Xswiftc -DISLE_LAB) ;;
    *) echo "Usage: $0 [debug|release|lab]" >&2; exit 2;;
esac
identity="${PULL_SIGN_IDENTITY:-Zuozhi Local Signing}"
bundle="${PULL_BUNDLE_ID:-local.zuozhi.Pull}"
# Routine updates preserve the identity of the installed local upgrade.
installed="/Applications/Pull.app/Contents/Info.plist"
if [[ -z "${PULL_SIGN_IDENTITY:-}" && -z "${PULL_BUNDLE_ID:-}" && -f "$installed" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw "$installed")" == local.zuozhi.EdgeIsland ]]; then
    identity="EdgeIsland Local Signing"
    bundle="local.zuozhi.EdgeIsland"
fi
if [[ "$identity" != "-" ]] && ! security find-identity -p codesigning | grep -Fq "\"$identity\""; then
    echo "未找到签名身份 $identity。可以用 PULL_SIGN_IDENTITY 指定本机已有证书。" >&2
    exit 1
fi
export PULL_PACKAGE_UPDATES=0
if [[ "$mode" == release && "$bundle" == local.zuozhi.Pull ]]; then
    export PULL_PACKAGE_UPDATES=1
fi
swift build -j 3 "${flags[@]}"
dir="$(swift build -j 3 "${flags[@]}" --show-bin-path)"
output="${PULL_OUTPUT_ROOT:-$PWD/out}/$mode"
app="$output/Pull.app"
mkdir -p "$output"
stage="$(mktemp -d "$output/stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
candidate="$stage/Pull.app"
mkdir -p "$candidate/Contents/"{MacOS,Resources}
cp "$dir/Pull" "$candidate/Contents/MacOS/"
if [[ "$mode" == release ]] && LC_ALL=C grep -aEq -- '--(simulate-no-taps|showcase|verify-windows|gallery|setup-film|setup-gallery|check-guide|live-guide|inspect-overview)|local.windowisle.fixture' "$candidate/Contents/MacOS/Pull"; then
    echo "正式版意外包含验收工具，已停止打包。" >&2
    exit 1
fi
if [[ "$mode" == release ]]; then
    # SwiftPM leaves absolute object paths in the executable's debug map.
    strip -S -x "$candidate/Contents/MacOS/Pull"
fi
cp Resources/Info.plist "$candidate/Contents/"
plutil -replace CFBundleIdentifier -string "$bundle" "$candidate/Contents/Info.plist"
cp LICENSE "$candidate/Contents/Resources/Pon!-LICENSE.txt"
cp Resources/*LICENSE* "$candidate/Contents/Resources/"
cp -R Sources/WindowIsle/Localization/*.lproj "$candidate/Contents/Resources/"
# Icon Composer supplies the system icon. In-app artwork uses the transparent double-window mark.
cp Resources/{BrandMark.png,MenuBar.svg,GitHub.svg} "$candidate/Contents/Resources/"
if xcrun -f actool >/dev/null 2>&1 && [[ "$(xcodebuild -version | awk '/^Xcode / {print int($2)}')" -ge 26 ]]; then
    xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$candidate/Contents/Resources" \
        --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 13.0 \
        --output-partial-info-plist "$stage/icon.plist"
    plutil -insert CFBundleIconName -string AppIcon "$candidate/Contents/Info.plist"
else
    cp Resources/AppIcon.icns "$candidate/Contents/Resources/"
fi
if [[ "$PULL_PACKAGE_UPDATES" == 1 ]]; then
    framework="$candidate/Contents/Frameworks/Sparkle.framework"
    mkdir -p "$candidate/Contents/Frameworks"
    ditto --noextattr --noqtn "$dir/Sparkle.framework" "$framework"
    cp .build/artifacts/sparkle/Sparkle/LICENSE "$candidate/Contents/Resources/Sparkle-LICENSE.txt"
    nested="$framework/Versions/Current"
    for directory in Headers PrivateHeaders Modules; do
        rm -rf "$framework/$directory" "$nested/$directory"
    done
    for component in "$nested"/XPCServices/*.xpc "$nested/Autoupdate" "$nested/Updater.app" "$framework"; do
        codesign --force --timestamp=none --preserve-metadata=entitlements --sign "$identity" "$component"
    done
fi
codesign --force --timestamp=none --sign "$identity" "$candidate"
codesign --verify --deep --strict --verbose=1 "$candidate"
codesign -d -r- "$candidate"
if [[ -d "$app" ]]; then mv "$app" "$stage/old.app"; fi
mv "$candidate" "$app"
echo "$app"
