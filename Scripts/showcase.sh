#!/bin/bash
# Offline walkthrough of the same Swift views used by the app. No screen access.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:-$PWD/out/WindowIsle-demo.mp4}"
command -v ffmpeg >/dev/null || { echo "Only the showcase needs ffmpeg." >&2; exit 1; }
Scripts/build.sh debug >&2
app="out/debug/WindowIsle.app/Contents/MacOS/WindowIsle"
"$app" --showcase | ffmpeg -nostdin -y -v warning -f rawvideo -pixel_format bgra \
    -video_size 1920x1080 -framerate 60 -i - -an -c:v libx264 -crf 16 -preset fast -threads 4 \
    -pix_fmt yuv420p -movflags +faststart -metadata title="窗屿 · 24 秒操作演示" "$output"
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,nb_frames,duration -of default "$output"
