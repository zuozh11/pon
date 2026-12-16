#!/bin/bash
set -euo pipefail

if [[ $# != 1 || -z "$1" ]]; then
    echo "Usage: $0 OUTPUT_DIRECTORY" >&2
    exit 2
fi

out="$1"
mkdir -p "$out"
stage="$(mktemp -d "$out/.fixtures.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
MACOSX_DEPLOYMENT_TARGET=13.0 swiftc "$(dirname "$0")/TestWindows.swift" -o "$stage/TestWindows"

build_app() {
    local name="$1" id="local.windowisle.fixture.$2"
    local app="$stage/$name.app" dest="$out/$name.app"
    mkdir -p "$app/Contents/MacOS"
    cp "$stage/TestWindows" "$app/Contents/MacOS/$name"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>$id</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    plutil -lint "$app/Contents/Info.plist"
    codesign --force --timestamp=none --sign - "$app"
    codesign --verify --strict "$app"
    if [[ -e "$dest" ]]; then
        [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == "$id" ]] || {
            echo "Refusing to replace unrelated app: $dest" >&2
            exit 1
        }
        mv "$dest" "$stage/old-$name.app"
    fi
    mv "$app" "$dest"
    echo "$dest"
}

build_app IsleNotes notes
build_app IsleCanvas canvas
