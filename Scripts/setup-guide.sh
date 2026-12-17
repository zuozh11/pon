#!/bin/bash
# Exercise the guide offscreen. Optional mp4 uses sample windows and no real screen.
set -euo pipefail
cd "$(dirname "$0")/.."
lang="${1:-zh-Hans}"
case "$lang" in
    en) title="Pull · Permission Guide" ;;
    zh-Hans) title="Pull · 权限向导" ;;
    *) echo "Usage: $0 [zh-Hans|en] [optional.mp4] [--night]" >&2; exit 2 ;;
esac
root="$PWD/out/setup"
PULL_OUTPUT_ROOT="$root" PULL_SIGN_IDENTITY=- Scripts/build.sh debug >&2
app="$root/debug/Pull.app/Contents/MacOS/Pull"
dir="$root/gallery/$lang"
"$app" -AppleLanguages "($lang)" --setup-gallery "$dir" --check-guide
"$app" -AppleLanguages "($lang)" --setup-gallery "$dir"
[[ -n "${2:-}" ]] || exit 0
args=("$app" -AppleLanguages "($lang)" --setup-film "$dir")
if [[ "${3:-}" == --night ]]; then args+=(--night); fi
"${args[@]}" | ffmpeg -nostdin -y -v error -f rawvideo -pixel_format bgra -video_size 1920x1200 \
    -framerate 60 -i - -an -c:v libx264 -preset fast -crf 16 -threads 4 -pix_fmt yuv420p \
    -movflags +faststart -metadata title="$title" "$2"
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,nb_frames,duration -of default "$2"
