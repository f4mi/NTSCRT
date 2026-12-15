#!/usr/bin/env python3
"""Compare complete camera-only MP4 exports, including startup and finalization."""
import argparse
import json
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("clip", type=Path)
parser.add_argument("before", type=Path, help="previous .app bundle")
parser.add_argument("after", type=Path, help="new .app bundle")
parser.add_argument("--body", choices=["vx1000", "vx2000"], default="vx1000")
parser.add_argument("--depth", action="store_true")
parser.add_argument("--runs", type=int, default=3)
args = parser.parse_args()
if args.runs < 1:
    parser.error("--runs must be positive")


def decoded_hashes(movie):
    # Include timestamps, durations and decoded video/audio hashes.
    return subprocess.check_output([
        "ffmpeg", "-v", "error", "-nostdin", "-i", movie, "-map", "0:v:0",
        "-map", "0:a?", "-f", "framehash", "-"
    ])


with tempfile.TemporaryDirectory() as directory:
    outputs = [Path(directory) / f"{label}.mp4" for label in ("before", "after")]
    timings = [[], []]
    for run in range(args.runs):
        for i in ([0, 1] if run % 2 == 0 else [1, 0]):
            app = [args.before, args.after][i]
            command = [
                app.resolve() / "Contents/MacOS/NTSCRT", "render", args.clip.resolve(),
                "-o", outputs[i], "--format", "mp4", "--long-edge", "1920",
                "--digital", args.body, "--digital-set", f"vx_depth={int(args.depth)}",
                "--ntsc", "off", "--glitch", "off", "--vcr", "off", "--crt", "off"
            ]
            start = time.perf_counter()
            result = subprocess.run(command, stdout=subprocess.PIPE, check=True)
            seconds = time.perf_counter() - start
            report = json.loads(result.stdout.splitlines()[-1])
            timings[i].append(seconds)
            print(f"{app.name}  wall {seconds:.3f}s  renderer {report['elapsed']}s", flush=True)
    old, new = map(statistics.median, timings)
    print(f"Median wall time {old:.3f}s -> {new:.3f}s ({old/new:.2f}x)")
    if decoded_hashes(outputs[0]) != decoded_hashes(outputs[1]):
        raise SystemExit("Decoded samples or timestamps differ. Inspect the comparison before using the speedup.")
    print("Decoded video, audio and timestamps match on the last pair.")
