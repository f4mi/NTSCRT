#!/usr/bin/env python3
"""Measure temporal luma variation in original camera clips and a simulated DV ramp.

Use with NumPy, Pillow, FFmpeg, FFprobe and the camera files in docs/VX-noise.md.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from PIL import Image


def luma(path):
    probe = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
        "stream=codec_name,width,height", "-of", "json", str(path)])
    stream = json.loads(probe)["streams"][0]
    height = stream["height"]
    if stream["width"] != 720 or height not in (480, 576) or stream["codec_name"] != "dvvideo":
        raise ValueError(f"{path} must contain native SD DV video")
    # Limit to ten 24-frame windows. Preserve native video-range code values.
    data = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-frames:v", "240",
        "-vf", "extractplanes=y", "-f", "rawvideo", "-"])
    return np.frombuffer(data, dtype=np.uint8).reshape(-1, height, 720)


def statistics(patch):
    p = patch.astype(float)
    centered = p - p.mean((1, 2), keepdims=True)
    rms = np.diff(centered, axis=0).std() / np.sqrt(2)
    # Remove stationary structure before measuring spatial correlation in the
    # changing component. A two-row offset stays within a single field.
    variable = centered - centered.mean(axis=0, keepdims=True)
    energy = np.mean(variable**2)
    if energy == 0:
        return [p.mean(), rms, np.nan, np.nan, np.nan]
    lag = np.mean(variable[1:] * variable[:-1]) / energy
    horizontal = np.mean(variable[:, :, 1:] * variable[:, :, :-1]) / energy
    same_field = np.mean(variable[:, 2:] * variable[:, :-2]) / energy
    return [p.mean(), rms, lag, horizontal, same_field]


def camera_samples(video):
    for frame in range(0, len(video) - 23, 24):
        for y in range(24, video.shape[1] - 24, 24):
            for x in range(24, video.shape[2] - 24, 24):
                patch = video[frame:frame+24, y:y+24, x:x+24].astype(np.float32)
                if patch.mean(0).std() < 0.85 and patch.mean((1, 2)).std() < 0.5:
                    yield statistics(patch)


def simulated_samples(video):
    if video.shape[1] != 480 or len(video) < 24:
        raise ValueError("Expected 24 or more NTSC DV frames of the synthetic ramp")
    for y in range(0, 480, 80):
        for x in range(0, 720, 90):
            yield statistics(video[:24, y+16:y+64, x+20:x+68])


def render(root):
    codes = [1, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48, 52, 56, 60] + list(range(66, 253, 6))
    chart = np.array(codes, dtype=np.uint8).reshape(6, 8).repeat(120, 0).repeat(120, 1)
    Image.fromarray(chart).convert("RGB").save(root/"ramp.png")
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-loop", "1", "-i", str(root/"ramp.png"),
        "-t", "0.801", "-r", "60000/1001", "-c:v", "libx264", "-crf", "0", "-pix_fmt",
        "yuv420p", str(root/"input.mov")], check=True)
    subprocess.run([str(Path(__file__).with_name("vx-dv.sh").resolve()), "vx1000",
                    str(root/"input.mov"), str(root/"test.dv"), "vx_gain=2,smear=0"], check=True)
    return luma(root/"test.dv")


def summarize(label, samples):
    rows = np.array(list(samples))
    print(label, len(rows), "samples")
    if not len(rows):
        return
    print("Band start | Count | Mean Y | Temporal RMS | Lag 1 | Horizontal | Same field")
    for start in range(30, 230, 20):
        group = rows[(rows[:, 0] >= start) & (rows[:, 0] < start+20)]
        if len(group):
            medians = [np.median(col[np.isfinite(col)]) if np.isfinite(col).any() else np.nan
                       for col in group.T]
            print(start, len(group), *(f"{m:.3f}" for m in medians), sep=" | ")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("camera", nargs="*", type=Path)
    parser.add_argument("--ramp", type=Path, help="Reuse an existing DV ramp instead of rendering")
    args = parser.parse_args()
    for clip in args.camera:
        summarize(clip.name, camera_samples(luma(clip)))
    with tempfile.TemporaryDirectory() as folder:
        video = luma(args.ramp) if args.ramp else render(Path(folder))
        summarize("NTSC ramp", simulated_samples(video))
