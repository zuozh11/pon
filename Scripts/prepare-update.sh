#!/bin/bash
# Prepare local release assets only. Run from the checkout that will be tagged.
set -euo pipefail
cd "$(dirname "$0")/.."
key="$HOME/Library/Application Support/PullRelease/ed25519.key"
if [[ ! -f "$key" || -L "$key" || ! -O "$key" || $(stat -f %Lp "$key") != 600 ]]; then
    echo "Pull signing key missing or unsafe (expected owner-only 0600)." >&2
    exit 1
fi
export PULL_OUTPUT_ROOT="$PWD/out" PULL_BUNDLE_ID=local.zuozhi.Pull PULL_SIGN_IDENTITY="Zuozhi Local Signing"
Scripts/build.sh release
app="$PULL_OUTPUT_ROOT/release/Pull.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ $(lipo -archs "$app/Contents/MacOS/Pull") == arm64 ]]
if LC_ALL=C grep -aFrq "$HOME/" "$app"; then
    echo "Local home path found in release bundle." >&2
    exit 1
fi
stage=$(mktemp -d "$PULL_OUTPUT_ROOT/updates.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
name="Pull-$version-arm64.zip"
ditto -c -k --keepParent --norsrc --noextattr --noqtn "$app" "$stage/$name"
.build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file "$key" \
    --download-url-prefix "https://github.com/zuozh11/pull/releases/download/v$version/" "$stage"
swift Scripts/verify-update.swift "$stage"
ditto -x -k "$stage/$name" "$stage/check"
codesign --verify --deep --strict "$stage/check/Pull.app"
mv "$stage/$name" "$stage/appcast.xml" "$PULL_OUTPUT_ROOT/"
