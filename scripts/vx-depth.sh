#!/bin/bash
# Optional local research setup, with the Apple export revision tested here.
set -euo pipefail
if [[ ${1:-} != --research ]]; then
    echo "Read https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL"
    echo "For permitted noncommercial scientific research only, run $0 --research [destination]"
    exit 2
fi
dest="${2:-$(cd "$(dirname "$0")/../.." && pwd)/Research}"
mkdir -p "$dest"
dest="$(cd "$dest" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
git clone -q https://github.com/apple-aiml-research/ml-depth-pro-2.git "$tmp/depth"
cd "$tmp/depth"
git checkout -q aa389cbb0b74341664ed663a0966c859905cd6c0
uv run --extra coreml python -m demo.export stream -m depthpro2-s -w 1 -s 384x512
cp LICENSE_MODEL "$dest/"
echo 'Apple Machine Learning Research Model is licensed under the Apple Machine Learning Research Model License Agreement.
Local derivative exported to float16 Core ML, 384x512, single image, compiled with Xcode. No retraining.' > "$dest/NOTICE.txt"
xcrun coremlcompiler compile depthpro2-s_384x512_w1.mlpackage "$dest"
