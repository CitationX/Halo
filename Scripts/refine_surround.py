"""
Second calibration pass: starts from an earlier result and weights the road surface near the vehicle,
where lane lines from neighbouring cameras must line up.

Usage: python refine_surround.py <frames dir> <start calibration.json> <out dir>
"""
import json
import os
import sys

import numpy as np
from scipy.optimize import minimize

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402


def main():
    frames_dir, start_json, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(out_dir, exist_ok=True)
    sets = cs.load_sets(frames_dir)
    print(f"{len(sets)} frame sets", flush=True)

    prev = json.load(open(start_json))
    pc = prev["cameras"]
    theta = np.array([prev["focalPixels"], prev["cubic"], pc["frontCenter"]["pitch"],
                      *[pc[c][k] for c in ["rearCenter", "sideLeft", "sideRight"] for k in ("yaw", "pitch", "roll")]])
    start = theta.copy()

    el = np.degrees(np.meshgrid(cs.AZ, cs.EL)[1])
    ground_weight = np.where(el < -8, 1.0, 0.25) * np.clip((el + 60) / 10, 0, 1)

    for blur in (3.0, 1.5):
        prob = cs.Problem(sets, blur)
        prob.weight = ground_weight
        before = prob.cost(theta)
        res = minimize(prob.cost, theta, method="Powell", bounds=cs.BOUNDS,
                       options={"maxiter": 5, "xtol": 1e-3, "ftol": 1e-5})
        theta = res.x
        print(f"blur {blur}: {before:.4f} -> {res.fun:.4f}  {np.round(theta, 3).tolist()}", flush=True)

    prob = cs.Problem(sets, 1.5)
    prob.weight = ground_weight
    f, k, cams = cs.unpack(theta)
    result = dict(prev)
    result["focalPixels"], result["cubic"] = float(f), float(k)
    for c in cs.CAMS:
        result["cameras"][c].update({"yaw": float(cams[c][0]), "pitch": float(cams[c][1]), "roll": float(cams[c][2])})
    result["cost"] = {"groundBefore": float(prob.cost(start)), "groundAfter": float(prob.cost(theta))}
    json.dump(result, open(os.path.join(out_dir, "calibration.json"), "w"), indent=2)
    print(json.dumps(result["cost"]))


if __name__ == "__main__":
    main()
