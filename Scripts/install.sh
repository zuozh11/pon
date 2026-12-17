#!/bin/bash
# Install only the signed native bundle. Original apps and login files stay put.
set -euo pipefail
cd "$(dirname "$0")/.."
# Keep a second installer from replacing the build while its guide is open.
exec 9>>"${TMPDIR:-/tmp}/local.zuozhi.Pull.install.lock"
if ! /usr/bin/lockf -s -t 0 9; then
    echo "另一份 Pull 安装程序仍在运行。" >&2
    exit 1
fi
action="${1:---install-only}"
original=""
dst="/Applications/Pull.app"
[[ -w /Applications && ! -L "$dst" ]] || { echo "无法写入标准应用目录。" >&2; exit 1; }
case "$action" in
    --take-over|--install-only)
        # The shell may have variables exported for a separate developer build.
        # A routine upgrade of the original identity must not touch the new key.
        if [[ -f "$dst/Contents/Info.plist" ]] &&
            [[ "$(plutil -extract CFBundleIdentifier raw "$dst/Contents/Info.plist")" == local.zuozhi.EdgeIsland ]]; then
            export PULL_SIGN_IDENTITY='EdgeIsland Local Signing'
            export PULL_BUNDLE_ID=local.zuozhi.EdgeIsland
        fi
        ;;
    --switch-signing)
        # Switch only from this Mac's verified original build, and only on explicit request.
        [[ -x "$dst/Contents/MacOS/Pull" ]] || { echo "请先确认现有 Pull 安装位置。"; exit 1; }
        leaf="$(security find-certificate -c 'EdgeIsland Local Signing' -Z | awk '/^SHA-1 hash:/ {print $3}')"
        [[ "$leaf" =~ ^[[:xdigit:]]{40}$ ]] || exit 1
        original="identifier \"local.zuozhi.EdgeIsland\" and certificate leaf = H\"$leaf\""
        codesign --verify --strict "-R=$original" "$dst"
        export PULL_SIGN_IDENTITY='Zuozhi Local Signing'
        export PULL_BUNDLE_ID=local.zuozhi.Pull
        export PULL_OUTPUT_ROOT="${PULL_OUTPUT_ROOT:-$PWD/out}/signature-preflight"
        ;;
    *) echo "Usage: $0 [--install-only|--take-over|--switch-signing]" >&2; exit 2 ;;
esac
Scripts/build.sh release
src="${PULL_OUTPUT_ROOT:-$PWD/out}/release/Pull.app"
requirement="$(codesign -d -r- "$src" 2>&1 | sed -n 's/^designated => //p')"
[[ "$requirement" == *'certificate leaf'* ]] || { echo "本机安装需要稳定的签名证书。" >&2; exit 1; }

# Check through LaunchServices. The terminal can have different permissions.
check_access() {
    local result
    result="$(mktemp)"
    if open -n -g -W --stdout "$result" "$1" --args --check-access &&
        grep -q '^AX=true tap=true ' "$result"; then
        cat "$result"
        unlink "$result"
        return 0
    fi
    cat "$result" >&2
    unlink "$result"
    return 1
}
if [[ "$action" == --switch-signing ]] && ! check_access "$src"; then
    echo "新签名需要单独授权。原版 Pull 会继续运行，请跟随权限向导操作。"
    result="$(mktemp)"
    if ! open -n -W --stdout "$result" "$src" --args --prepare-access ||
        ! grep -qx 'Pull-Continue-Installation' "$result"; then
        unlink "$result"
        echo "未确认切换，保留当前版本。若系统要求重启，完成授权后可重新运行本命令。"
        exit 3
    fi
    unlink "$result"
    codesign --verify --strict "-R=$requirement" "$src"
    check_access "$src" || { echo "新身份未通过复查，保留当前版本。"; exit 3; }
fi

stage="$(mktemp -d /Applications/.pull.XXXXXXXX)"
next="$stage/Pull.app"
backup=""
displaced=0
installed=0
complete=0
was_running=0
rollback() {
    set +e
    if (( ! complete )); then
        if (( installed )) && [[ -e "$dst" ]]; then mv "$dst" "$stage/unverified.app"; fi
        if (( displaced )) && [[ -n "$backup" && -d "$backup" && ! -e "$dst" ]]; then mv "$backup" "$dst"; fi
        if (( was_running )) && [[ -d "$dst" ]]; then open -g "$dst" --args --background; fi
    fi
    rmdir "$stage" 2>/dev/null || echo "暂存目录保留在 $stage" >&2
}
trap rollback EXIT
trap 'exit 1' INT TERM
ditto "$src" "$next"
codesign --verify --strict "-R=$requirement" "$next"
if [[ -n "$original" && ( ! -x "$dst/Contents/MacOS/Pull" || -L "$dst" ) ]]; then
    echo "原安装位置已变化，取消切换。" >&2
    exit 3
fi
if [[ -e "$dst" ]]; then
    codesign --verify --strict "-R=${original:-$requirement}" "$dst"
    [[ -x "$dst/Contents/MacOS/Pull" ]] || exit 1
    pid="$(ps -axo pid=,comm= | awk -v exe="$dst/Contents/MacOS/Pull" '$2 == exe {print $1}')"
    if [[ -n "$pid" ]]; then
        [[ "$pid" =~ ^[0-9]+$ && "$(ps -p "$pid" -o comm=)" == "$dst/Contents/MacOS/Pull" ]] || exit 1
        kill -TERM "$pid"
        for i in {1..80}; do
            if ! kill -0 "$pid" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then echo '原版本仍在运行，未替换。' >&2; exit 1; fi
        was_running=1
    fi
    folder="$HOME/Library/Application Support/Pull/Backups"
    mkdir -p "$folder"
    backup="$(mktemp -d "$folder/$(date '+%Y%m%d-%H%M%S').XXXXXXXX")/Pull.app.saved"
    mv "$dst" "$backup"
    displaced=1
    echo "前一版 Pull 已保存在 $backup"
fi
mv "$next" "$dst"
installed=1
codesign --verify --strict --verbose=2 "-R=$requirement" "$dst"
cmp "$src/Contents/MacOS/Pull" "$dst/Contents/MacOS/Pull"
if [[ "$action" == --switch-signing ]]; then
    check_access "$dst" || { echo "安装后权限检查未通过，正在还原。"; exit 3; }
    # Finish setup from the installed app so optional preview access is
    # requested for the real bundle, never the temporary signing assistant.
    open -n "$dst" --args --setup
    if (( was_running )); then
        started=0
        for i in {1..30}; do
            sleep 0.2
            if ps -axo comm= | awk -v exe="$dst/Contents/MacOS/Pull" '$0 == exe { found=1 } END { exit !found }'; then
                (( ++started >= 3 )) && break
            else
                started=0
            fi
        done
        (( started >= 3 )) || { echo "新版未能启动，正在还原。"; exit 3; }
    fi
fi
complete=1
echo "已安装 $dst"
if [[ "$action" == --take-over ]]; then
    open -g -n "$dst" --args --background --take-over
fi
