#!/usr/bin/env python3
"""Compare the app's decoded flat-field texture to published JPEG reference patches.

Needs NumPy, Pillow and the original files listed in docs/VX-noise.md. No network access.
"""
import argparse
import io
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, JpegImagePlugin


def metrics(image, rectangle):
    x, y, w, h = rectangle
    channels = np.asarray(image.convert("YCbCr"), dtype=float)[y:y+h, x:x+w]
    tiles = channels.reshape(h//16, 16, w//16, 16, 3)
    centered = (tiles - tiles.mean(axis=(1, 3), keepdims=True)).reshape(h, w, 3)
    return np.array([channels[..., 0].mean(), *centered.std(axis=(0, 1)),
                     *[np.sqrt(np.mean(np.diff(centered[..., 0], axis=a)**2)) for a in (1, 0)]])


def render(app, folder, body, controls, stride):
    # All 15 code values in one raster. Keep well away from step boundaries.
    ramp = np.repeat(np.arange(15, dtype=np.uint8) * stride, 48)
    Image.fromarray(np.tile(ramp, (480, 1))).convert("RGB").save(folder/"step.png")
    subprocess.run([str(app.resolve()), "render", str(folder/"step.png"),
                    "-o", str(folder/"render.png"), "--long-edge", "720",
                    "--ntsc", "off", "--crt", "off", "--glitch", "off", "--vcr", "off",
                    "--digital", body, "--digital-set", controls],
                   stdout=subprocess.DEVNULL, check=True)
    return Image.open(folder/"render.png").convert("RGB")


def compare(app, refs, name, body, controls, rectangles, stride=1):
    ref = Image.open(refs/name)
    with tempfile.TemporaryDirectory() as root:
        output = render(app, Path(root), body, controls, stride)
    if output.size != ref.size:
        output = output.resize(ref.size, Image.Resampling.BICUBIC)
    buf = io.BytesIO()
    output.save(buf, "JPEG", qtables=ref.quantization, subsampling=JpegImagePlugin.get_sampling(ref))
    decoded = Image.open(buf)
    choices = [metrics(decoded, (round((48*i+16)*ref.width/720), 0, 16, 480)) for i in range(15)]
    for rect in rectangles:
        target = metrics(ref, rect)
        # Select by mean luma only. Do not optimize the match using noise.
        index = min(range(len(choices)), key=lambda i: abs(choices[i][0]-target[0]))
        result = choices[index]
        print(name, controls, rect, "input", index*stride)
        print("  camera", target.round(2))
        print("  render", result.round(2))
        yield np.abs(target-result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to Contents/MacOS/NTSCRT")
    parser.add_argument("refs", type=Path, help="Directory containing reference JPEG files")
    parser.add_argument("--additional", action="store_true",
                        help="Measure disjoint patches from the same JPEGs")
    parser.add_argument("--extremes", action="store_true",
                        help="Use Beale's 43-lux clips at 0 and +18 dB instead")
    args = parser.parse_args()
    print("Columns: mean Y, RMS Y, RMS Cb, RMS Cr, RMS horizontal and vertical Y differences")
    cloth = [(16, 16, 256, 80), (432, 400, 256, 64)]
    doll = [(80, 16, 176, 48), (560, 160, 64, 160)]
    sky = [(192, 96, 144, 48)]
    if args.additional:
        cloth = [(64, 96, 80, 80), (32, 432, 144, 32)]
        doll = [(176, 64, 64, 32)]
        sky = [(192, 16, 144, 48)]
    cases = [
        ("VX2k-dark.jpg", "vx2000", "vx_gain=4,sharpening=0", cloth),
        ("VX2k.jpg", "vx2000", "vx_gain=7", cloth),
        ("VX1000F.jpg", "vx1000", "vx_gain=8", doll),
        ("VX2000F.jpg", "vx2000", "vx_gain=6", doll),
        ("VX1000R.jpg", "vx1000", "vx_gain=8", sky),
        ("VX2000R.jpg", "vx2000", "vx_gain=6", sky),
    ]
    if args.extremes:
        patches = [(0, 80, 48, 48), (480, 160, 48, 48), (640, 160, 48, 48)]
        cases = [("VX2k-open+0dB.jpg", "vx2000", "vx_gain=2,vx_iris=1", patches, 2),
                 ("VX2k-open+18dB.jpg", "vx2000", "vx_gain=8,vx_iris=1", patches, 1)]
    errors = [err for case in cases for err in compare(args.app, args.refs, *case)]
    print("Mean absolute differences", np.mean(errors, axis=0).round(3))


if __name__ == "__main__":
    main()
