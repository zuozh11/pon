#!/bin/bash
# Run on macOS with Swift 6 and ffmpeg. No app target or user defaults.
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${MEDIA_OUTPUT:-Documentation/Media}
mkdir -p "$output"
tmp=$(mktemp -d "$PWD/.film.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# Build with the renderer as the only entry point. Keep complete product types,
# including the drawing helpers in GestureStudio and all preference defaults.
src=Sources/Pon
sources=()
for file in "$src"/*/*.swift; do
    case "$file" in
        "$src"/Lab/*) continue ;;
    esac
    sources+=("$file")
done

swiftc -swift-version 6 -j 3 -parse-as-library -package-name Pon -module-name PonLayout \
    -emit-module -emit-module-path "$tmp/PonLayout.swiftmodule" -emit-object -whole-module-optimization \
    Sources/PonLayout/*.swift -o "$tmp/PonLayout.o"
swiftc -swift-version 6 -j 3 -package-name Pon -I "$tmp" "$tmp/PonLayout.o" \
    "${sources[@]}" Scripts/Media/Render.swift -o "$tmp/render"
if [[ $# -eq 0 ]]; then set -- pair-windows resize-together switch-windows restore-layout; fi
for name in "$@"; do
    "$tmp/render" "$name" | ffmpeg -nostdin -v error -f rawvideo -pixel_format bgra -video_size 840x480 -framerate 20 -i - \
        -filter_complex 'split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle' \
        -loop 0 "$tmp/$name.gif"
    mv "$tmp/$name.gif" "$output/"
done
