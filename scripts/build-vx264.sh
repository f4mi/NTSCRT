#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
prefix="${X264_PREFIX:-/opt/homebrew/opt/x264}"
if [[ -f "$prefix/include/x264.h" && -f "$prefix/lib/libx264.dylib" ]]; then
  xcrun clang -O3 -dynamiclib "$root/Plugins/VX264.m" -I"$prefix/include" -L"$prefix/lib" -lx264 \
    -framework CoreMedia -framework Foundation -framework AVFoundation -o "$1"
fi
