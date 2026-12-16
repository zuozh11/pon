#!/bin/bash
# Opens two disposable, clearly named test applications. No writes to user windows.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
Scripts/Fixtures/build.sh "$work"
mode="${WINDOWISLE_TEST_MODE:-debug}"
[[ "$mode" == debug || "$mode" == lab ]] || exit 2
Scripts/build.sh "$mode"
open -W -g -n --stdout "$work/result" --stderr "$work/error" \
    "$PWD/out/$mode/WindowIsle.app" --args --verify-windows "$work" "$@"
cat "$work/error" >&2
cat "$work/result"
if [[ -d "$work/overlays" && -n "${WINDOWISLE_CAPTURE_DIR:-}" ]]; then
    mkdir -p "$WINDOWISLE_CAPTURE_DIR"
    ditto "$work/overlays" "$WINDOWISLE_CAPTURE_DIR"
fi
if grep -Eq 'data race detected|Fatal error|Assertion failed' "$work/error"; then exit 1; fi
grep -q "^RESULT PASS" "$work/result"
