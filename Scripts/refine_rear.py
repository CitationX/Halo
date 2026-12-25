"""
Rear-camera pass: starts from an existing calibration and fits only the rear camera, including its
position (height and how far back it sits), which the other passes keep fixed. Scores the two rear
seams (rear/left, rear/right), weighting the road surface near the vehicle, where a wrong position
shows up as doubled lane lines.

Usage: python refine_rear.py <start calibration.json> <out dir> <frames dir> [<frames dir> ...]
"""
import json
import os
import sys

import cv2
import numpy as np
from scipy.optimize import minimize

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402
cs.BOWL_RADIUS = float(os.environ.get("HALO_GROUND", 14.0))   # match the app's ground distance

PAIRS = [("rearCenter", "sideLeft"), ("rearCenter", "sideRight")]
# rear yaw, pitch, roll (deg), height y (m), position z (m, negative = behind the middle)
BOUNDS = [(-15, 15), (15, 55), (-12, 12), (0.6, 1.5), (-2.80, -2.35)]


class RearProblem:
    def __init__(self, sets, base, blur):
        self.base = base
        self.f, self.k = base["focalPixels"], base["cubic"]
        d = cs.ray_dirs()
        self.pts = cs.bowl_points(d)
        el = np.degrees(np.meshgrid(cs.AZ, cs.EL)[1])
        self.weight = np.where(el < -8, 1.0, 0.25) * np.clip((el + 60) / 10, 0, 1)
        self.side = {}
        for cam in ("sideLeft", "sideRight"):
            c = base["cameras"][cam]
            self.side[cam] = self.project(cam, np.array(c["position"]), c["yaw"], c["pitch"], c["roll"])
        self.sets = []
        for s in sets:
            self.sets.append({cam: cv2.GaussianBlur(cv2.cvtColor(s[cam], cv2.COLOR_BGR2GRAY).astype(np.float32),
                                                    (0, 0), blur) for cam in ("rearCenter", "sideLeft", "sideRight")})
        # Side-camera gradients don't change with the rear parameters: compute once.
        self.side_grads = [{cam: self.grad(imgs[cam], self.side[cam]) for cam in ("sideLeft", "sideRight")}
                           for imgs in self.sets]

    def project(self, cam, pos, yaw, pitch, roll):
        v = self.pts - pos
        v /= np.linalg.norm(v, axis=-1, keepdims=True)
        ax, ay, az = cs.cam_axes(cam, yaw, pitch, roll)
        cx, cy, cz = v @ ax, v @ ay, v @ az
        th = np.arccos(np.clip(cz, -1, 1))
        r = self.f * th * (1 + self.k * th * th)
        n = np.hypot(cx, cy) + 1e-9
        mx = (cs.IMG_W / 2 + r * cx / n).astype(np.float32)
        my = (cs.IMG_H / 2 + r * cy / n).astype(np.float32)
        # Keep the occlusion test's camera just outside the body so it never sits "inside" it.
        occ_pos = pos.copy()
        if cam == "rearCenter":
            occ_pos[2] = min(occ_pos[2], cs.BODY_MIN[2] - 0.02)
        valid = (th < np.radians(100)) & (r < cs.IMG_W / 2 * 0.97) & (mx > 2) & (my > 2) \
            & (mx < cs.IMG_W - 3) & (my < cs.IMG_H - 3) & ~cs.occluded(occ_pos, self.pts)
        return mx, my, valid

    @staticmethod
    def grad(img, m):
        mx, my, valid = m
        pano = cv2.remap(img, mx, my, cv2.INTER_LINEAR)
        return np.hypot(cv2.Sobel(pano, cv2.CV_32F, 1, 0, ksize=3), cv2.Sobel(pano, cv2.CV_32F, 0, 1, ksize=3)), valid

    def rear_map(self, t):
        yaw, pitch, roll, y, z = t
        return self.project("rearCenter", np.array([0.0, y, z]), yaw, pitch, roll)

    def cost(self, t):
        m = self.rear_map(t)
        total, n = 0.0, 0
        for imgs, sg in zip(self.sets, self.side_grads):
            gr, vr = self.grad(imgs["rearCenter"], m)
            for _, side in PAIRS:
                gs, vs = sg[side]
                mask = vr & vs
                if mask.sum() < 300:
                    total += 1.0
                    n += 1
                    continue
                w = self.weight[mask]
                a = gr[mask] - np.average(gr[mask], weights=w)
                b = gs[mask] - np.average(gs[mask], weights=w)
                total += 1.0 - np.sum(w * a * b) / np.sqrt(np.sum(w * a * a) * np.sum(w * b * b) + 1e-9)
                n += 1
        return total / n

    def panorama(self, t, i, color_sets):
        """Blended colour panorama of the rear half, for a visual check."""
        maps = dict(self.side)
        maps["rearCenter"] = self.rear_map(t)
        acc = np.zeros(self.pts.shape[:2] + (3,), np.float32)
        wsum = np.zeros(self.pts.shape[:2], np.float32)
        for cam, (mx, my, valid) in maps.items():
            img = color_sets[i][cam].astype(np.float32)
            p = cv2.remap(img, mx, my, cv2.INTER_LINEAR)
            r = np.hypot(mx - cs.IMG_W / 2, my - cs.IMG_H / 2) / (cs.IMG_W / 2)
            w = np.clip(1 - r, 0, 1) ** 2 * valid
            acc += p * w[..., None]
            wsum += w
        out = np.flipud(acc / np.maximum(wsum, 1e-6)[..., None]).clip(0, 255).astype(np.uint8)
        # Rear half only: azimuth beyond +-90 deg, rolled so straight back is in the middle.
        out = np.roll(out, out.shape[1] // 2, axis=1)
        return out[:, out.shape[1] // 4: 3 * out.shape[1] // 4]


def main():
    start_json, out_dir, frame_dirs = sys.argv[1], sys.argv[2], sys.argv[3:]
    os.makedirs(out_dir, exist_ok=True)
    sets = []
    for d in frame_dirs:
        sets += cs.load_sets(d)
    print(f"{len(sets)} frame sets", flush=True)
    base = json.load(open(start_json))
    rc = base["cameras"]["rearCenter"]
    start = np.array([rc["yaw"], rc["pitch"], rc["roll"], rc["position"][1], rc["position"][2]])
    t = start.copy()
    for blur in (3.0, 1.5):
        prob = RearProblem(sets, base, blur)
        before = prob.cost(t)
        res = minimize(prob.cost, t, method="Powell", bounds=BOUNDS,
                       options={"maxiter": 8, "xtol": 1e-3, "ftol": 1e-5})
        t = res.x
        print(f"blur {blur}: {before:.4f} -> {res.fun:.4f}  {np.round(t, 3).tolist()}", flush=True)

    prob = RearProblem(sets, base, 1.5)
    result = json.loads(json.dumps(base))
    result["cameras"]["rearCenter"].update({"yaw": float(t[0]), "pitch": float(t[1]), "roll": float(t[2]),
                                            "position": [0.0, float(t[3]), float(t[4])]})
    result["rearCost"] = {"before": float(prob.cost(start)), "after": float(prob.cost(t))}
    json.dump(result, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)
    print(json.dumps(result["rearCost"]))
    for i in range(len(sets)):
        cv2.imwrite(os.path.join(out_dir, f"rear_{i:02d}.jpg"),
                    np.vstack([prob.panorama(start, i, sets), prob.panorama(t, i, sets)]))


if __name__ == "__main__":
    main()
