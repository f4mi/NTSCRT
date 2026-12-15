"""Compare the measured zoom preset to the 25 fps VX1000E boat take."""
import argparse

import cv2 as cv
import numpy as np


def measure(path):
    video = cv.VideoCapture(path)
    try:
        if not video.isOpened() or abs(video.get(cv.CAP_PROP_FPS) - 25) > 0.01:
            raise ValueError(f"Expected readable 25 fps video at {path}")
        previous = None
        scale = [1.0]
        support = []
        while True:
            ok, image = video.read()
            if not ok:
                break
            # Track just one field to avoid treating comb teeth as features.
            current = cv.resize(cv.cvtColor(image[::2], cv.COLOR_BGR2GRAY), (640, 480))
            if previous is not None:
                points = cv.goodFeaturesToTrack(previous, 350, 0.005, 8)
                if points is None:
                    raise ValueError(f"No features near frame {len(scale)} of {path}")
                tracked, status, residual = cv.calcOpticalFlowPyrLK(previous, current, points, None)
                good = (status[:, 0] == 1) & (residual[:, 0] < 18)
                if good.sum() < 21:
                    raise ValueError(f"Insufficient tracks near frame {len(scale)} of {path}")
                matrix, mask = cv.estimateAffinePartial2D(
                    points[good], tracked[good], ransacReprojThreshold=1.5
                )
                if matrix is None or mask.sum() < 21:
                    raise ValueError(f"Unstable transform near frame {len(scale)} of {path}")
                support.append(mask.sum())
                scale.append(scale[-1] * np.hypot(*matrix[:, 0]))
            previous = current
    finally:
        video.release()
    if len(scale) != 239:
        raise ValueError(f"Expected 239 frames in {path}, got {len(scale)}")
    relative = np.array(scale) / min(scale)
    print(path, "wide frame", relative.argmin(), "tele frame", relative.argmax(),
          "peak", round(relative.max(), 6), "minimum inliers", min(support))
    return relative


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("boat")
    parser.add_argument("render")
    args = parser.parse_args()
    cv.setNumThreads(3)
    original = measure(args.boat)
    result = measure(args.render)
    print("Absolute relative error in percent (median, 95th, max)",
          np.percentile(100 * np.abs(result / original - 1), [50, 95, 100]))
