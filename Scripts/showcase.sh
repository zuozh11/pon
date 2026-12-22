#!/bin/bash
# Offline walkthrough of the same Swift views used by the app. No screen access.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:-$PWD/out/Pull-demo.mp4}"
command -v ffmpeg >/dev/null || { echo "Only the showcase needs ffmpeg." >&2; exit 1; }
# The demo renders example views offscreen. It does not use the user's signing key.
lang="${2:-zh-Hans}"
case "$lang" in
    en) title="Pon! · Quick Tour" ;;
    zh-Hans) title="Pon! · 24 秒操作演示" ;;
    *) echo "Usage: Scripts/showcase.sh [file] [zh-Hans|en]" >&2; exit 2 ;;
esac
outputRoot="$PWD/out/tour"
PULL_OUTPUT_ROOT="$outputRoot" PULL_SIGN_IDENTITY=- Scripts/build.sh debug >&2
app="$outputRoot/debug/Pull.app/Contents/MacOS/Pull"
"$app" -AppleLanguages "($lang)" --showcase | ffmpeg -nostdin -y -v warning -f rawvideo -pixel_format bgra \
    -video_size 1920x1080 -framerate 60 -i - -an -c:v libx264 -crf 16 -preset fast -threads 4 \
    -pix_fmt yuv420p -movflags +faststart -metadata title="$title" "$output"
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,nb_frames,duration -of default "$output"
