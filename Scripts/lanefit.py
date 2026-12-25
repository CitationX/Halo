"""
Ground calibration from lane lines on a straight road.

While the truck drives straight down its lane, every lane line on the ground runs parallel to the
truck. So, on a top-down grid of the road, each camera should draw the lane lines as straight
stripes along the direction of travel, and all cameras should put each stripe the same distance
from the truck. This fits each camera's angles and mounting height to that, which checks the
cameras against the ground directly instead of only against each other's thin overlaps.

Measures, per camera and frame:
  * coherence: how much of the lane-paint pattern survives averaging along the direction of travel
    (1.0 = stripes perfectly parallel to the truck; tilted or bent stripes smear out);
  * agreement: whether two cameras put the stripes at the same sideways positions.

The front camera's yaw stays 0: it defines "straight ahead". Frames where the truck isn't
going straight (lines tilted in the front camera too) are skipped.

Usage: python lanefit.py <start calibration.json> <out dir> <frames dir> [...]
"""
import json
import os
import sys

import cv2
import numpy as np
from scipy.optimize import minimize

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402

XSTEP, ZSTEP = 0.03, 0.06
HALF_W = float(cs.BODY_MAX[0])   # body half width (m), from the vehicle profile
# Ground patch each camera sees well: (x range, z range), metres, vehicle frame.
PATCH = {
    "frontCenter": ((-4.5, 4.5), (2.9, 7.5)),
    "rearCenter": ((-4.5, 4.5), (-7.5, -2.9)),
    "sideLeft": ((-4.5, -HALF_W - 0.15), (-2.2, 2.2)),
    "sideRight": ((HALF_W + 0.15, 4.5), (-2.2, 2.2)),
}
XS = np.arange(-4.5, 4.5 + 1e-6, XSTEP)
PAIRS = [("frontCenter", "rearCenter"), ("sideLeft", "frontCenter"), ("sideLeft", "rearCenter"),
         ("sideRight", "frontCenter"), ("sideRight", "rearCenter")]
# Parameter vector: per camera which entries are free.
FREE = {
    "frontCenter": ("pitch", "roll", "h"),
    "rearCenter": ("yaw", "pitch", "roll", "h"),
    "sideLeft": ("yaw", "pitch", "roll", "h"),
    "sideRight": ("yaw", "pitch", "roll", "h"),
}
SCALE = {"yaw": 1.0, "pitch": 1.0, "roll": 1.0, "h": 0.05, "x": 0.05}   # optimise in ~degree-sized units
POS_INDEX = {"x": 0, "h": 1}   # entries of "position" that can be fitted: sideways offset, height


def pack(cams):
    return np.array([(cams[c]["position"][POS_INDEX[k]] if k in POS_INDEX else cams[c][k]) / SCALE[k]
                     for c in cs.CAMS for k in FREE[c]])


def unpack(theta, base_cams):
    cams = json.loads(json.dumps(base_cams))
    i = 0
    for c in cs.CAMS:
        for k in FREE[c]:
            v = float(theta[i] * SCALE[k])
            if k in POS_INDEX:
                cams[c]["position"][POS_INDEX[k]] = v
            else:
                cams[c][k] = v
            i += 1
    return cams


class LaneFit:
    def __init__(self, sets, base, blur=1.2):
        self.base, self.f, self.k = base, base["focalPixels"], base["cubic"]
        self.grids, self.cols = {}, {}
        for cam, ((x0, x1), (z0, z1)) in PATCH.items():
            cols = (XS >= x0) & (XS <= x1)
            gx, gz = np.meshgrid(XS[cols], np.arange(z0, z1, ZSTEP))
            self.grids[cam] = np.stack([gx, np.zeros_like(gx), gz], axis=-1)
            self.cols[cam] = cols
        self.sets = [{c: cv2.GaussianBlur(cv2.cvtColor(s[c], cv2.COLOR_BGR2GRAY).astype(np.float32), (0, 0), blur)
                      for c in cs.CAMS} for s in sets]

    def remap(self, cam, c, img):
        pts = self.grids[cam]
        pos = np.array(c["position"], float)
        v = pts - pos
        v /= np.linalg.norm(v, axis=-1, keepdims=True)
        ax, ay, az = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
        cx, cy, cz = v @ ax, v @ ay, v @ az
        th = np.arccos(np.clip(cz, -1, 1))
        # A camera may have its own lens (R2's front camera is narrower than its side cameras).
        f, k = c.get("focalPixels", self.f), c.get("cubic", self.k)
        r = f * th * (1 + k * th * th)
        n = np.hypot(cx, cy) + 1e-9
        mx = (cs.IMG_W / 2 + r * cx / n).astype(np.float32)
        my = (cs.IMG_H / 2 + r * cy / n).astype(np.float32)
        ok = (th < np.radians(100)) & (r < cs.IMG_W / 2 * 0.97)
        g = cv2.remap(img, mx, my, cv2.INTER_LINEAR)
        g = np.where(ok, g, np.nan)
        # High-pass across the road so only paint edges remain.
        filled = np.where(np.isnan(g), np.nanmean(g), g).astype(np.float32)
        hp = filled - cv2.GaussianBlur(filled, (0, 0), sigmaX=8, sigmaY=0.1)
        return np.where(ok, hp, np.nan)

    def per_camera(self, cams, imgs):
        """Profile (stripes averaged along travel) and coherence for each camera, on the shared XS axis."""
        out = {}
        for cam in cs.CAMS:
            hp = self.remap(cam, cams[cam], imgs[cam])
            rows_ok = np.mean(np.isnan(hp), axis=1) < 0.3
            hp = hp[rows_ok]
            if len(hp) < 10:
                out[cam] = (None, 0.0)
                continue
            prof = np.nanmean(hp, axis=0)
            energy_rows = np.nanmean(np.nansum(hp * hp, axis=1))
            coh = float(np.nansum(prof * prof) / (energy_rows + 1e-6))
            full = np.full(XS.shape, np.nan)
            full[self.cols[cam]] = prof
            out[cam] = (full, coh)
        return out

    def terms(self, cams):
        coh, agree = [], []
        for imgs in self.sets:
            pc = self.per_camera(cams, imgs)
            coh.extend(pc[c][1] for c in cs.CAMS)
            for a, b in PAIRS:
                pa, pb = pc[a][0], pc[b][0]
                if pa is None or pb is None:
                    continue
                m = ~np.isnan(pa) & ~np.isnan(pb)
                if m.sum() < 40 or pa[m].std() < 0.5 or pb[m].std() < 0.5:
                    continue
                agree.append(np.corrcoef(pa[m], pb[m])[0, 1])
        return float(np.mean(coh)), float(np.mean(agree)) if agree else 0.0

    def cost(self, theta):
        cams = unpack(theta, self.base["cameras"])
        coh, agree = self.terms(cams)
        reg = 1e-3 * np.sum((theta - self.theta0) ** 2)   # stay near the start unless the data says otherwise
        return (1 - coh) + (1 - agree) + reg


def straight_frames(sets, base):
    """Keep frames where the front camera's own lane lines run straight ahead."""
    lf = LaneFit(sets, base)
    keep = []
    for s, imgs in zip(sets, lf.sets):
        coh = lf.per_camera(base["cameras"], imgs)["frontCenter"][1]
        keep.append((coh, s))
    keep.sort(key=lambda t: -t[0])
    good = [s for coh, s in keep if coh > 0.25]
    return good if len(good) >= 6 else [s for _, s in keep[: max(6, len(keep) // 2)]]


def main():
    start_json, out_dir, frame_dirs = sys.argv[1], sys.argv[2], sys.argv[3:]
    os.makedirs(out_dir, exist_ok=True)
    base = json.load(open(start_json))
    sets = []
    for d in frame_dirs:
        sets += cs.load_sets(d)
    sets = straight_frames(sets, base)
    print(f"{len(sets)} straight-road frame sets", flush=True)
    theta0 = pack(base["cameras"])
    for blur in (2.0, 1.0):
        prob = LaneFit(sets, base, blur)
        prob.theta0 = theta0
        if blur == 2.0:
            theta = theta0.copy()
            c0, a0 = prob.terms(base["cameras"])
            print(f"start: coherence {c0:.3f} agreement {a0:.3f}", flush=True)
        res = minimize(prob.cost, theta, method="Powell", options={"maxiter": 6, "xtol": 1e-2, "ftol": 1e-5})
        theta = res.x
        print(f"blur {blur}: cost {res.fun:.4f}", flush=True)
    cams = unpack(theta, base["cameras"])
    prob = LaneFit(sets, base, 1.0)
    c1, a1 = prob.terms(cams)
    c0, a0 = prob.terms(base["cameras"])
    print(f"coherence {c0:.3f} -> {c1:.3f}, agreement {a0:.3f} -> {a1:.3f}")
    for c in cs.CAMS:
        b, n = base["cameras"][c], cams[c]
        print(f"  {c:12s} yaw {b['yaw']:7.2f} -> {n['yaw']:7.2f}  pitch {b['pitch']:6.2f} -> {n['pitch']:6.2f}  "
              f"roll {b['roll']:6.2f} -> {n['roll']:6.2f}  height {b['position'][1]:.2f} -> {n['position'][1]:.2f}")
    result = json.loads(json.dumps(base))
    result["cameras"] = cams
    result["laneFit"] = {"coherence": [c0, c1], "agreement": [a0, a1]}
    json.dump(result, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)


if __name__ == "__main__":
    main()
