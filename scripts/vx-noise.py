#!/usr/bin/env python3
"""Measure noise on locked-off flat patches. Use the same exposure and crop on both clips."""
import argparse
import json
import math
from pathlib import Path
import statistics
import subprocess


def measure(path, crop, frames):
    x, y, w, h = crop
    command = ["ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-an",
               "-vf", f"format=yuv444p,crop={w}:{h}:{x}:{y}", "-frames:v", str(frames),
               "-pix_fmt", "yuv444p", "-f", "rawvideo", "-"]
    data = subprocess.check_output(command)
    area = w * h
    count = len(data) // (area * 3)
    if count < 8 or len(data) != count * area * 3:
        raise ValueError("Need at least eight complete frames and a crop inside the picture")
    results = {"frames": count, "patch": crop}
    for plane, name in enumerate(("Y", "Cb", "Cr")):
        stream = [data[i:i+area] for i in range(plane*area, len(data), 3*area)]
        means = [statistics.fmean(f) for f in stream]
        # Remove frame-wide drift. Adjacent differences reject stationary texture.
        diffs = [sum((a-b)**2 for a, b in zip(p, q))/area-(m-n)**2
                 for p, q, m, n in zip(stream, stream[1:], means, means[1:])]
        average = list(map(statistics.fmean, zip(*stream)))
        temporal = math.sqrt(max(0,statistics.fmean(diffs)/2))
        fixed = math.sqrt(max(0,statistics.pvariance(average)-temporal**2/count))
        columns = [statistics.fmean(average[i::w]) for i in range(w)]
        results[name] = {"mean":statistics.fmean(means), "temporal_rms":temporal,
                         "static_rms":fixed, "column_rms":statistics.pstdev(columns),
                         "drift_rms":statistics.pstdev(means)}
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("--render", type=Path)
    parser.add_argument("--crop", nargs=4, type=int, metavar=("X","Y","W","H"), default=[288,192,128,96])
    parser.add_argument("--frames", type=int, default=48)
    args = parser.parse_args()
    if min(args.crop[:2]) < 0 or min(args.crop[2:]) < 2 or not 8 <= args.frames <= 600:
        parser.error("Invalid crop or frame count (8–600)")
    ref = measure(args.reference, args.crop, args.frames)
    report = {"reference": ref}
    if args.render:
        render = measure(args.render, args.crop, args.frames)
        report["render"] = render
        report["temporal_error_dB"] = {}
        for name in ("Y","Cb","Cr"):
            a, b = ref[name]["temporal_rms"], render[name]["temporal_rms"]
            report["temporal_error_dB"][name] = 20*math.log10(b/a) if min(a,b)>0 else None
        report["luma_mismatch"] = abs(ref["Y"]["mean"]-render["Y"]["mean"])>5
    print(json.dumps(report, indent=2))
