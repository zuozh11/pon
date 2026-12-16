#!/bin/bash
# Opens two disposable, clearly named test applications. No writes to user windows.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
Scripts/Fixtures/build.sh "$work"
Scripts/build.sh debug
open -W -g -n --stdout "$work/result" --stderr "$work/error" \
    "$PWD/out/debug/WindowIsle.app" --args --verify-windows "$work" "$@"
cat "$work/error" >&2
cat "$work"/Isle*.json 2>/dev/null || true
echo
cat "$work/result"
grep -q "^RESULT PASS" "$work/result"
