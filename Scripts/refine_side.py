"""
Side-camera pass: starts from an existing calibration and fits one side (mirror) camera's angles and
position, holding the other cameras fixed. Scores that camera's two seams (with the front and the
rear camera), weighting the road near the vehicle.

Usage: python refine_side.py <sideLeft|sideRight> <start calibration.json> <out dir> <frames dir> [...]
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
from refine_rear import RearProblem  # noqa: E402  (projection and gradient helpers)


class SideProblem(RearProblem):
    def __init__(self, side, sets, base, blur):
        self.side_cam = side
        self.base = base
        self.f, self.k = base["focalPixels"], base["cubic"]
        self.pts = cs.bowl_points(cs.ray_dirs())
        el = np.degrees(np.meshgrid(cs.AZ, cs.EL)[1])
        self.weight = np.where(el < -8, 1.0, 0.25) * np.clip((el + 60) / 10, 0, 1)
        self.fixed = {}
        for cam in ("frontCenter", "rearCenter"):
            c = base["cameras"][cam]
            self.fixed[cam] = self.project(cam, np.array(c["position"], float), c["yaw"], c["pitch"], c["roll"])
        self.sets = []
        for s in sets:
            self.sets.append({cam: cv2.GaussianBlur(cv2.cvtColor(s[cam], cv2.COLOR_BGR2GRAY).astype(np.float32),
                                                    (0, 0), blur) for cam in ("frontCenter", "rearCenter", side)})
        self.fixed_grads = [{cam: self.grad(imgs[cam], self.fixed[cam]) for cam in self.fixed} for imgs in self.sets]
        self.x = base["cameras"][side]["position"][0]

    def side_map(self, t):
        yaw, pitch, roll, y, z = t
        return self.project(self.side_cam, np.array([self.x, y, z]), yaw, pitch, roll)

    def cost(self, t):
        m = self.side_map(t)
        total, n = 0.0, 0
        for imgs, fg in zip(self.sets, self.fixed_grads):
            gs, vs = self.grad(imgs[self.side_cam], m)
            for other in ("frontCenter", "rearCenter"):
                go, vo = fg[other]
                mask = vs & vo
                if mask.sum() < 300:
                    total += 1.0
                    n += 1
                    continue
                w = self.weight[mask]
                a = gs[mask] - np.average(gs[mask], weights=w)
                b = go[mask] - np.average(go[mask], weights=w)
                total += 1.0 - np.sum(w * a * b) / np.sqrt(np.sum(w * a * a) * np.sum(w * b * b) + 1e-9)
                n += 1
        return total / n


def main():
    side, start_json, out_dir, frame_dirs = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    os.makedirs(out_dir, exist_ok=True)
    sets = []
    for d in frame_dirs:
        sets += cs.load_sets(d)
    print(f"{len(sets)} frame sets", flush=True)
    base = json.load(open(start_json))
    c = base["cameras"][side]
    start = np.array([c["yaw"], c["pitch"], c["roll"], c["position"][1], c["position"][2]])
    bounds = [(start[0] - 15, start[0] + 15), (20, 70), (start[2] - 12, start[2] + 12), (0.9, 1.35), (0.6, 1.3)]
    t = start.copy()
    for blur in (3.0, 1.5):
        prob = SideProblem(side, sets, base, blur)
        before = prob.cost(t)
        res = minimize(prob.cost, t, method="Powell", bounds=bounds,
                       options={"maxiter": 8, "xtol": 1e-3, "ftol": 1e-5})
        t = res.x
        print(f"blur {blur}: {before:.4f} -> {res.fun:.4f}  {np.round(t, 3).tolist()}", flush=True)
    prob = SideProblem(side, sets, base, 1.5)
    result = json.loads(json.dumps(base))
    result["cameras"][side].update({"yaw": float(t[0]), "pitch": float(t[1]), "roll": float(t[2]),
                                    "position": [float(prob.x), float(t[3]), float(t[4])]})
    result[side + "Cost"] = {"before": float(prob.cost(start)), "after": float(prob.cost(t))}
    json.dump(result, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)
    print(json.dumps(result[side + "Cost"]))


if __name__ == "__main__":
    main()
