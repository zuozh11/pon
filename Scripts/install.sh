#!/bin/bash
# Install only the signed native bundle. Original apps and login files stay put.
set -euo pipefail
cd "$(dirname "$0")/.."
action="${1:---install-only}"
case "$action" in
    --take-over|--install-only) ;;
    *) echo "Usage: $0 [--install-only|--take-over]" >&2; exit 2 ;;
esac
Scripts/build.sh release
src="$PWD/out/release/WindowIsle.app"
dst="/Applications/WindowIsle.app"
legacy="/Applications/EdgeIsland.app"
[[ -w /Applications && ! -L "$dst" ]] || { echo "无法写入标准应用目录。" >&2; exit 1; }
requirement="$(codesign -d -r- "$src" 2>&1 | sed -n 's/^designated => //p')"
[[ "$requirement" == *'certificate leaf'* ]] || { echo "本机安装需要稳定的签名证书。" >&2; exit 1; }
if [[ -d "$legacy" && "$action" == --take-over ]]; then
    codesign --verify --strict "-R=$requirement" "$legacy"
fi

stage="$(mktemp -d /Applications/.window-isle.XXXXXXXX)"
next="$stage/WindowIsle.app"
backup=""
displaced=0
installed=0
complete=0
rollback() {
    set +e
    if (( ! complete )); then
        if (( installed )) && [[ -e "$dst" ]]; then mv "$dst" "$stage/unverified.app"; fi
        if (( displaced )) && [[ -n "$backup" && -d "$backup" && ! -e "$dst" ]]; then mv "$backup" "$dst"; fi
    fi
    rmdir "$stage" 2>/dev/null || echo "暂存目录保留在 $stage" >&2
}
trap rollback EXIT
trap 'exit 1' INT TERM
ditto "$src" "$next"
codesign --verify --strict "-R=$requirement" "$next"
if [[ -e "$dst" ]]; then
    codesign --verify --strict "-R=$requirement" "$dst"
    [[ -x "$dst/Contents/MacOS/WindowIsle" ]] || exit 1
    pid="$(ps -axo pid=,comm= | awk -v exe="$dst/Contents/MacOS/WindowIsle" '$2 == exe {print $1}')"
    if [[ -n "$pid" ]]; then
        kill -TERM "$pid"
        for i in {1..80}; do
            if ! kill -0 "$pid" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then echo '原版本仍在运行，未替换。' >&2; exit 1; fi
    fi
    folder="$HOME/Library/Application Support/WindowIsle/Backups"
    mkdir -p "$folder"
    backup="$(mktemp -d "$folder/$(date '+%Y%m%d-%H%M%S').XXXXXXXX")/WindowIsle.app.saved"
    mv "$dst" "$backup"
    displaced=1
    echo "前一版窗屿已保存在 $backup"
fi
mv "$next" "$dst"
installed=1
codesign --verify --strict --verbose=2 "-R=$requirement" "$dst"
cmp "$src/Contents/MacOS/WindowIsle" "$dst/Contents/MacOS/WindowIsle"
complete=1
echo "已安装 $dst"
if [[ "$action" == --take-over ]]; then
    open -g -n "$dst" --args --background --take-over
fi
