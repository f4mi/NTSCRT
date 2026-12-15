#!/bin/bash
# Exercise the actual wrapped binary, including the optional x264 module.
set -euo pipefail
app="${1:-build/NTSCRT.app}/Contents/MacOS/NTSCRT"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export CRT_PERF_LOG=1
ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=1280x720:rate=60000/1001 \
  -f lavfi -i sine=frequency=440:sample_rate=48000 -t 1.21 -c:a aac \
  -c:v libx265 -preset ultrafast -threads 4 -tag:v hvc1 \
  -x265-params log-level=error:bframes=0:keyint=12:scenecut=0:open-gop=0 \
  -pix_fmt yuv420p "$tmp/source.mov"
for backend in apple x264; do
  VX_ENCODER="$backend" "$app" render "$tmp/source.mov" -o "$tmp/$backend.mp4" \
    --format mp4 --long-edge 1280 --digital vx1000 --ntsc off --glitch off --vcr off --crt off \
    >"$tmp/$backend.log" 2>&1 || { cat "$tmp/$backend.log"; exit 1; }
  ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height,nb_frames \
    -of csv=p=0 "$tmp/$backend.mp4" | grep '^h264,1280,720,73$'
  ffprobe -v error -select_streams v:0 -show_entries frame=best_effort_timestamp_time \
    -of csv=p=0 "$tmp/$backend.mp4" | cut -d, -f1 | grep '[0-9]' >"$tmp/$backend.time"
  ffmpeg -nostdin -v error -i "$tmp/$backend.mp4" -map 0:a -f hash - >"$tmp/$backend.audio"
done
grep 'VX H.264 encoder: x264' "$tmp/x264.log"
grep 'VX HEVC parallel decode' "$tmp/x264.log"
ffprobe -v error -select_streams v:0 -show_entries frame=best_effort_timestamp_time \
  -of csv=p=0 "$tmp/source.mov" | cut -d, -f1 | grep '[0-9]' >"$tmp/source.time"
diff "$tmp/source.time" "$tmp/x264.time"
diff "$tmp/apple.audio" "$tmp/x264.audio"
ffmpeg -nostdin -nostats -i "$tmp/apple.mp4" -i "$tmp/x264.mp4" \
  -lavfi '[0:v]scale=out_color_matrix=bt709[a];[1:v]scale=out_color_matrix=bt709[b];[a][b]ssim' \
  -an -f null - 2>&1 | awk -F'All:' '/SSIM Y:/ { print; ok = ($2 + 0 >= 0.95) } END {exit !ok}'
