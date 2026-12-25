"""
Rear-camera check on straight road: the angle at which the rear camera draws the lane lines behind
the truck, left and right of it, on a top-down grid. On a straight road both should run straight back
(0 degrees), like the front camera's. A wrong tilt splays them apart; a wrong left-right angle turns
both the same way.

As a module: angles(lanefit_problem, cams) -> (median left angle, median right angle, frames used)
Run directly: grid-search the rear camera's pitch and yaw to bring both to 0.
Usage: python rear_line_angles.py <start calibration.json> <out dir> <frames dir> [...]
"""
import json
import os
import sys

import cv2
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402
import lanefit as lf  # noqa: E402

ANGLES = np.radians(np.arange(-10, 10.01, 1.0))
ZS = np.arange(-7.0, -3.0, 0.06)
HALVES = {"left": np.arange(-4.0, -1.3, 0.03), "right": np.arange(1.3, 4.0, 0.03)}


def _coherence(hp):
    hp = hp[np.mean(np.isnan(hp), axis=1) < 0.3]
    if len(hp) < 10:
        return np.nan
    prof = np.nanmean(hp, axis=0)
    return float(np.nansum(prof * prof) / (np.nanmean(np.nansum(hp * hp, axis=1)) + 1e-6))


def angles(prob, cams):
    c = cams["rearCenter"]
    res = {"left": [], "right": []}
    for imgs in prob.sets:
        for half, xs in HALVES.items():
            # Lines through the patch at each trial angle: x = x0 + (z - z_mid) * tan(a)
            zmid = ZS.mean()
            best = (np.nan, -1.0)
            cohs = []
            for a in ANGLES:
                gx = xs[None, :] + (ZS[:, None] - zmid) * np.tan(a)
                gz = np.repeat(ZS[:, None], len(xs), axis=1)
                prob.grids["rearCenter"] = np.stack([gx, np.zeros_like(gx), gz], axis=-1)
                hp = prob.remap("rearCenter", c, imgs["rearCenter"])
                cohs.append(_coherence(hp))
            cohs = np.array(cohs)
            if np.all(np.isnan(cohs)):
                continue
            i = int(np.nanargmax(cohs))
            # Only clear lines: the best angle must stand out.
            if cohs[i] < 0.2 or cohs[i] < 1.5 * np.nanmedian(cohs):
                continue
            # Parabolic refinement around the best angle.
            if 0 < i < len(ANGLES) - 1 and not np.isnan(cohs[i - 1:i + 2]).any():
                y0, y1, y2 = cohs[i - 1:i + 2]
                d = 0.5 * (y0 - y2) / (y0 - 2 * y1 + y2 + 1e-9)
                ang = ANGLES[i] + d * (ANGLES[1] - ANGLES[0])
            else:
                ang = ANGLES[i]
            res[half].append(np.degrees(ang))
    med = lambda v: float(np.median(v)) if v else float("nan")
    return med(res["left"]), med(res["right"]), (len(res["left"]), len(res["right"]))


def main():
    start_json, out_dir, frame_dirs = sys.argv[1], sys.argv[2], sys.argv[3:]
    os.makedirs(out_dir, exist_ok=True)
    base = json.load(open(start_json))
    sets = []
    for d in frame_dirs:
        sets += cs.load_sets(d)
    sets = lf.straight_frames(sets, base)
    prob = lf.LaneFit(sets, base, 1.0)
    r = base["cameras"]["rearCenter"]
    l0, r0, n0 = angles(prob, base["cameras"])
    print(f"{len(sets)} straight-road frames; start pitch {r['pitch']:.2f} yaw {r['yaw']:.2f}: "
          f"left line {l0:+.1f} deg, right line {r0:+.1f} deg {n0}", flush=True)
    best = None
    for dp in np.arange(float(os.environ.get("DP0", -4)), float(os.environ.get("DP1", 4)) + 0.01, 1.0):
        for dy in np.arange(float(os.environ.get("DY0", -5)), float(os.environ.get("DY1", 5)) + 0.01, 1.0):
            cams = json.loads(json.dumps(base["cameras"]))
            cams["rearCenter"]["pitch"] = r["pitch"] + dp
            cams["rearCenter"]["yaw"] = r["yaw"] + dy
            la, ra, n = angles(prob, cams)
            if np.isnan(la) or np.isnan(ra) or min(n) < 4:
                continue
            e = la * la + ra * ra
            if best is None or e < best[0]:
                best = (e, dp, dy, la, ra, n)
    e, dp, dy, la, ra, n = best
    print(f"best: pitch {r['pitch'] + dp:.2f} yaw {r['yaw'] + dy:.2f}: left {la:+.1f} deg, right {ra:+.1f} deg {n}")
    out = json.loads(json.dumps(base))
    out["cameras"]["rearCenter"]["pitch"] = r["pitch"] + dp
    out["cameras"]["rearCenter"]["yaw"] = r["yaw"] + dy
    json.dump(out, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
