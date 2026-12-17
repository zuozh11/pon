#!/bin/bash
# Ask only the installed Pull instance to finish its normal shutdown.
set -euo pipefail
app="/Applications/Pull.app"
test -x "$app/Contents/MacOS/Pull" || { echo "未找到应用程序里的Pull。"; exit 1; }
codesign --verify --strict "$app"
pid="$(ps -axo pid=,comm= | awk -v exe="$app/Contents/MacOS/Pull" '$2 == exe { print $1 }')"
if [[ -n "$pid" ]]; then
    [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/Pull" ]] || exit 1
    kill -TERM "$pid"
    for i in {1..80}; do
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then echo "Pull仍在运行，未启动第二个实例。"; exit 1; fi
fi
# Also works after a forced exit, when the app had no chance to restore its lease.
result="$(mktemp)"
trap 'unlink "$result"' EXIT
open -n -g -W --stdout "$result" "$app" --args --background --restore-originals
if grep -q '^Restored=true' "$result"; then
    echo "Pull已退出，已交还本次临时接管的旧工具。重新打开Pull即可再次使用。"
else
    echo "还有旧工具未恢复，请检查原应用和服务是否仍在。"
    exit 1
fi
