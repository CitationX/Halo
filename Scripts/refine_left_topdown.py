"""
Left-camera pass on a top-down grid of the road: holds the front, rear and right cameras fixed and fits
only the left (mirror) camera's angles and position so its view of the ground lines up with the rear
camera's behind the truck. Lane lines are flat, so on a top-down grid two cameras that agree draw them
in the same place. The front/left seam is checked too and may not get worse.

Usage: python refine_left_topdown.py <start calibration.json> <out dir> <frames dir> [...]
"""
import json
import os
import sys

import cv2
import numpy as np
from scipy.optimize import minimize

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402

STEP = 0.04                                    # metres per grid cell
XS = np.arange(-7.0, 0.3, STEP)                # left of the truck (x < 0)
ZS = np.arange(-9.0, 9.0, STEP)                # rear (z < 0) to front


class TopDown:
    def __init__(self, sets, base, blur):
        self.base, self.f, self.k = base, base["focalPixels"], base["cubic"]
        gx, gz = np.meshgrid(XS, ZS)
        self.pts = np.stack([gx, np.zeros_like(gx), gz], axis=-1)
        # The road close to the truck, where both cameras see lane lines sharply.
        near = self.pts[..., 0] > -4.5
        self.rear_zone = near & (self.pts[..., 2] < -2.4) & (self.pts[..., 2] > -6.5)
        self.front_zone = near & (self.pts[..., 2] > 2.4) & (self.pts[..., 2] < 6.5)
        self.fixed = {cam: self.project(cam, base["cameras"][cam]) for cam in ("frontCenter", "rearCenter")}
        self.sets = [{cam: cv2.GaussianBlur(cv2.cvtColor(s[cam], cv2.COLOR_BGR2GRAY).astype(np.float32), (0, 0), blur)
                      for cam in ("frontCenter", "rearCenter", "sideLeft")} for s in sets]
        self.fixed_grads = [{cam: self.grad(imgs[cam], self.fixed[cam]) for cam in self.fixed} for imgs in self.sets]

    def project(self, cam, c):
        pos = np.array(c["position"], float)
        v = self.pts - pos
        v /= np.linalg.norm(v, axis=-1, keepdims=True)
        ax, ay, az = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
        cx, cy, cz = v @ ax, v @ ay, v @ az
        th = np.arccos(np.clip(cz, -1, 1))
        r = self.f * th * (1 + self.k * th * th)
        n = np.hypot(cx, cy) + 1e-9
        mx = (cs.IMG_W / 2 + r * cx / n).astype(np.float32)
        my = (cs.IMG_H / 2 + r * cy / n).astype(np.float32)
        occ_pos = pos.copy()
        if np.all(occ_pos > cs.BODY_MIN) and np.all(occ_pos < cs.BODY_MAX):   # recessed camera: test from outside
            occ_pos[2] = cs.BODY_MIN[2] - 0.02 if cam == "rearCenter" else occ_pos[2]
        valid = (th < np.radians(100)) & (r < cs.IMG_W / 2 * 0.97) & (mx > 2) & (my > 2) \
            & (mx < cs.IMG_W - 3) & (my < cs.IMG_H - 3) & ~cs.occluded(occ_pos, self.pts)
        return mx, my, valid

    @staticmethod
    def grad(img, m):
        mx, my, valid = m
        g = cv2.remap(img, mx, my, cv2.INTER_LINEAR)
        return np.hypot(cv2.Sobel(g, cv2.CV_32F, 1, 0, ksize=3), cv2.Sobel(g, cv2.CV_32F, 0, 1, ksize=3)), valid

    def left_cam(self, t):
        c = dict(self.base["cameras"]["sideLeft"])
        c.update(yaw=t[0], pitch=t[1], roll=t[2], position=[c["position"][0], t[3], t[4]])
        return c

    def seams(self, t):
        m = self.project("sideLeft", self.left_cam(t))
        out = {"rear": [], "front": []}
        for imgs, fg in zip(self.sets, self.fixed_grads):
            gl, vl = self.grad(imgs["sideLeft"], m)
            for key, cam, zone in (("rear", "rearCenter", self.rear_zone), ("front", "frontCenter", self.front_zone)):
                go, vo = fg[cam]
                mask = vl & vo & zone
                if mask.sum() < 300:
                    out[key].append(1.0)
                    continue
                a = gl[mask] - gl[mask].mean()
                b = go[mask] - go[mask].mean()
                out[key].append(1.0 - np.sum(a * b) / np.sqrt(np.sum(a * a) * np.sum(b * b) + 1e-9))
        return float(np.mean(out["rear"])), float(np.mean(out["front"]))

    def cost(self, t):
        rear, front = self.seams(t)
        # Front/left seam may not get worse than where it started.
        return rear + 3.0 * max(0.0, front - self.front0)

    def image(self, t, i, color_sets):
        """Top-down colour picture of the left and rear cameras, half each where they overlap."""
        maps = {"rearCenter": self.fixed["rearCenter"], "frontCenter": self.fixed["frontCenter"],
                "sideLeft": self.project("sideLeft", self.left_cam(t))}
        acc = np.zeros(self.pts.shape[:2] + (3,), np.float32)
        wsum = np.zeros(self.pts.shape[:2], np.float32)
        for cam, (mx, my, valid) in maps.items():
            p = cv2.remap(color_sets[i][cam].astype(np.float32), mx, my, cv2.INTER_LINEAR)
            acc += p * valid[..., None]
            wsum += valid
        img = (acc / np.maximum(wsum, 1e-6)[..., None]).clip(0, 255).astype(np.uint8)
        return np.flipud(img)   # front at the top


def main():
    start_json, out_dir, frame_dirs = sys.argv[1], sys.argv[2], sys.argv[3:]
    os.makedirs(out_dir, exist_ok=True)
    sets = []
    for d in frame_dirs:
        sets += cs.load_sets(d)
    print(f"{len(sets)} frame sets", flush=True)
    base = json.load(open(start_json))
    c = base["cameras"]["sideLeft"]
    start = np.array([c["yaw"], c["pitch"], c["roll"], c["position"][1], c["position"][2]])
    bounds = [(start[0] - 12, start[0] + 12), (25, 65), (start[2] - 10, start[2] + 10), (0.95, 1.35), (0.6, 1.3)]
    t = start.copy()
    for blur in (2.5, 1.2):
        prob = TopDown(sets, base, blur)
        prob.front0 = prob.seams(start)[1]
        before = prob.cost(t)
        res = minimize(prob.cost, t, method="Powell", bounds=bounds,
                       options={"maxiter": 8, "xtol": 1e-3, "ftol": 1e-5})
        t = res.x
        print(f"blur {blur}: {before:.4f} -> {res.fun:.4f}  {np.round(t, 3).tolist()}", flush=True)
    prob = TopDown(sets, base, 1.2)
    rb, fb = prob.seams(start)
    ra, fa = prob.seams(t)
    result = json.loads(json.dumps(base))
    result["cameras"]["sideLeft"] = prob.left_cam(t)
    result["cameras"]["sideLeft"] = {k: (float(v) if not isinstance(v, list) else [float(x) for x in v])
                                     for k, v in result["cameras"]["sideLeft"].items()}
    result["topDownLeft"] = {"rearBefore": rb, "rearAfter": ra, "frontBefore": fb, "frontAfter": fa}
    json.dump(result, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)
    print(json.dumps(result["topDownLeft"]))
    for i in range(min(len(sets), 14)):
        cv2.imwrite(os.path.join(out_dir, f"top_{i:02d}.jpg"), np.hstack([prob.image(start, i, sets), prob.image(t, i, sets)]))


if __name__ == "__main__":
    main()
