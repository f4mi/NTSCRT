#!/bin/bash
# Make true NTSC DV25 from a progressive clip. NTSCRT handles optics,
# exposure and interlacing. FFmpeg handles the DV bitstream and audio.
set -euo pipefail
if [[ $# -lt 3 || $# -gt 4 ]]; then
    echo "Usage: $0 vx1000|vx2000 input.mov output.dv [vx_osd=REC,vx_zoom=0.2,...]" >&2
    exit 2
fi
case "$1" in vx1000|vx2000) ;; *) echo "Unknown camera" >&2; exit 2;; esac
[[ ! -e "$3" ]] || { echo "Output exists" >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${VX_APP:-$root/../NTSCRT VX.app/Contents/MacOS/NTSCRT}"
if [[ ! -x "$app" ]]; then app="$root/build/NTSCRT.app/Contents/MacOS/NTSCRT"; fi
[[ -x "$app" ]] || { echo 'Build with scripts/wrap-app.sh first' >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Center crop display aspect to 4:3, retain native scan lines throughout the
# app, and generate a tick per field. Low-rate input repeats source frames.
ffmpeg -v error -nostdin -i "$2" -an -vf "fps=60000/1001,scale=960:720:force_original_aspect_ratio=increase:reset_sar=1,crop=960:720,scale=720:480,setsar=1" \
    -c:v prores_ks -profile:v 2 -pix_fmt yuv422p10le "$tmp/input.mov"
"$app" render "$tmp/input.mov" -o "$tmp/weave.mov" --format prores-hq --long-edge 720 \
    --digital "$1" --digital-set "${4:+$4,}fields=2,frame_rate=30,quality=1,fixed_bitrate=0" \
    --ntsc off --glitch off --vcr off --crt off >&2
duration=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$tmp/weave.mov")
ffmpeg -v error -nostdin -n -i "$tmp/weave.mov" -i "$2" -map 0:v:0 -map '1:a:0?' \
    -vf "select='not(mod(n,2))',setpts=N*1001/30000/TB,setsar=8/9,setfield=bff" \
    -r 30000/1001 -c:v dvvideo -pix_fmt yuv411p -flags +ildct -field_order bb \
    -c:a pcm_s16le -ar 48000 -ac 2 -af "apad=whole_dur=$duration,apad=pad_dur=0.1" -f dv "$3"
