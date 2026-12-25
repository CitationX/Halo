"""
Fits the surround-view camera model to real Rivian footage.

Model (vehicle frame: x right, y up, z forward, metres, origin on the ground under the truck's center):
  * Each camera sits at a fixed spot on the truck (bumper, tailgate, mirrors).
  * The world is a "bowl": flat ground near the truck, a vertical wall at BOWL_RADIUS for far scenery.
  * A view ray from the eye point hits the bowl; each camera looks at that same bowl point from its own
    position, through a fisheye lens r = f * theta * (1 + k * theta^2).
The solver adjusts each camera's yaw / pitch / roll plus the shared lens (f, k) so the overlapping parts
of neighbouring cameras agree, measured on edge images across many frames.

Usage: python calibrate_surround.py <frames dir> <out dir>
Frames are named <anything>_<camera>.png at 960x768 (half resolution).
"""
import glob
import json
import os
import sys

import cv2
import numpy as np
from scipy.optimize import minimize

CAMS = ["frontCenter", "rearCenter", "sideLeft", "sideRight"]
IMG_W, IMG_H = 960, 768

# Vehicle profiles (metres, origin on the ground under the middle of the vehicle).
# Body sizes are published figures; camera spots are estimates from where Rivian mounts them:
# front camera low in the front fascia, rear camera above the plate, side cameras under the mirrors.
PROFILES = {
    # R1S (published): 5,100 mm long (Rivian), 3,075 mm wheelbase, 2,007 mm wide without mirrors, 1,964 mm tall.
    "R1S": {
        "frontCenter": [0.0, 0.59, 2.50],     # heights from lanefit.py
        "rearCenter": [0.0, 0.79, -2.39],
        "sideLeft": [-1.10, 1.29, 0.95],
        "sideRight": [1.10, 1.15, 0.95],
        "bodyMin": [-1.0035, 0.0, -2.55],     # 5,100 x 2,007 (no mirrors) x 1,964 mm
        "bodyMax": [1.0035, 1.964, 2.55],
    },
    # R1T (published): 5,514 mm long, 3,449 mm wheelbase, 2,007 mm wide without mirrors, 1,986 mm tall.
    "R1T": {
        "frontCenter": [0.0, 0.68, 2.70],
        "rearCenter": [0.0, 0.95, -2.73],
        "sideLeft": [-1.10, 1.12, 1.15],
        "sideRight": [1.10, 1.12, 1.15],
        "bodyMin": [-1.0035, 0.0, -2.757],    # 5,514 x 2,007 (no mirrors) x 1,986 mm
        "bodyMax": [1.0035, 1.986, 2.757],
    },
    # R2 (Rivian spec): 4,722 mm long, 2,935 mm wheelbase, 1,700 mm tall, ~1,904 mm wide without mirrors.
    # Body box centred on the vehicle; cameras: front fascia, above the rear plate, under the mirrors
    # (mirror cameras about 1.03 m out). Heights are starting values; lanefit.py fits them.
    "R2": {
        "frontCenter": [0.0, 0.62, 2.30],
        "rearCenter": [0.0, 0.95, -2.30],
        "sideLeft": [-1.03, 1.05, 0.85],
        "sideRight": [1.03, 1.05, 0.85],
        "bodyMin": [-0.952, 0.0, -2.361],     # 4,722 x 1,904 (no mirrors) x 1,700 mm
        "bodyMax": [0.952, 1.700, 2.361],
    },
}
PROFILE = os.environ.get("RIVIAN_PROFILE", "R1S")
CAM_POS = {c: np.array(PROFILES[PROFILE][c]) for c in ["frontCenter", "rearCenter", "sideLeft", "sideRight"]}
# Facing direction and image-right direction of each camera when level.
BASE = {
    "frontCenter": ((0, 0, 1), (1, 0, 0)),
    "rearCenter": ((0, 0, -1), (-1, 0, 0)),
    "sideLeft": ((-1, 0, 0), (0, 0, 1)),
    "sideRight": ((1, 0, 0), (0, 0, -1)),
}
EYE = np.array([0.0, 1.6, 0.0])
BOWL_RADIUS = 8.0
# Body of the truck, for hiding parts of the view the truck blocks.
BODY_MIN = np.array(PROFILES[PROFILE]["bodyMin"])
BODY_MAX = np.array(PROFILES[PROFILE]["bodyMax"])

# Panorama sampled for the cost: all the way round, from well below the horizon to a bit above.
AZ = np.radians(np.arange(-180, 180, 0.5))
EL = np.radians(np.arange(-60, 20, 0.5))


def ray_dirs():
    az, el = np.meshgrid(AZ, EL)
    return np.stack([np.sin(az) * np.cos(el), np.sin(el), np.cos(az) * np.cos(el)], axis=-1)


def bowl_points(d):
    """Where each view ray from EYE meets the bowl (ground inside BOWL_RADIUS, wall outside)."""
    down = d[..., 1] < -1e-6
    t_ground = np.where(down, EYE[1] / np.maximum(-d[..., 1], 1e-6), np.inf)
    p_ground = EYE + np.where(down, t_ground, 0.0)[..., None] * d
    horiz = np.hypot(p_ground[..., 0], p_ground[..., 2])
    # wall: |EYE.xz + t d.xz| = R  (EYE.xz = 0)
    dxz = np.hypot(d[..., 0], d[..., 2])
    t_wall = BOWL_RADIUS / np.maximum(dxz, 1e-6)
    use_ground = np.isfinite(t_ground) & (horiz <= BOWL_RADIUS)
    t = np.where(use_ground, t_ground, t_wall)
    return EYE + t[..., None] * d


def occluded(cam_pos, pts):
    """True where the line from the camera to the point passes through the truck body."""
    occ = np.zeros(pts.shape[:-1], dtype=bool)
    for frac in (0.08, 0.2, 0.4, 0.7):
        q = cam_pos + frac * (pts - cam_pos)
        inside = np.all((q > BODY_MIN) & (q < BODY_MAX), axis=-1)
        occ |= inside
    return occ


def cam_axes(cam, yaw, pitch, roll):
    """Columns: image-right, image-down, optical axis, in the vehicle frame (angles in degrees)."""
    f0, r0 = (np.array(v, dtype=float) for v in BASE[cam])
    down = np.array([0.0, -1.0, 0.0])
    p, rl, yw = np.radians([pitch, roll, yaw])
    z = f0 * np.cos(p) + down * np.sin(p)
    y = down * np.cos(p) - f0 * np.sin(p)
    x = r0
    # roll about the optical axis
    x, y = x * np.cos(rl) + y * np.sin(rl), -x * np.sin(rl) + y * np.cos(rl)
    # yaw about vehicle up (positive = turn right)
    def ry(v):
        return np.array([v[0] * np.cos(yw) + v[2] * np.sin(yw), v[1], -v[0] * np.sin(yw) + v[2] * np.cos(yw)])
    return ry(x), ry(y), ry(z)


def unpack(theta):
    f, k = theta[0], theta[1]
    cams = {
        "frontCenter": (0.0, theta[2], 0.0),
        "rearCenter": (theta[3], theta[4], theta[5]),
        "sideLeft": (theta[6], theta[7], theta[8]),
        "sideRight": (theta[9], theta[10], theta[11]),
    }
    return f, k, cams


# f in pixels at half resolution; 190 deg equidistant over a 480 px radius is ~290.
THETA0 = np.array([290.0, 0.0, 35.0, 0.0, 35.0, 0.0, 0.0, 35.0, 0.0, 0.0, 35.0, 0.0])
BOUNDS = [(220, 360), (-0.12, 0.12), (0, 60), (-15, 15), (0, 60), (-15, 15),
          (-25, 25), (10, 75), (-20, 20), (-25, 25), (10, 75), (-20, 20)]


class Problem:
    def __init__(self, frame_sets, blur):
        d = ray_dirs()
        self.pts = bowl_points(d)
        self.shape = d.shape[:2]
        self.view = {}
        for cam in CAMS:
            v = self.pts - CAM_POS[cam]
            v /= np.linalg.norm(v, axis=-1, keepdims=True)
            self.view[cam] = v
        self.occ = {cam: occluded(CAM_POS[cam], self.pts) for cam in CAMS}
        self.sets = []
        for s in frame_sets:
            imgs = {}
            for cam in CAMS:
                g = cv2.cvtColor(s[cam], cv2.COLOR_BGR2GRAY).astype(np.float32)
                imgs[cam] = cv2.GaussianBlur(g, (0, 0), blur)
            self.sets.append(imgs)
        # Elevation weight: road and scenery near the horizon count; far below (under the truck) less.
        el = np.degrees(np.meshgrid(AZ, EL)[1])
        self.weight = np.clip((el + 60) / 25, 0, 1)

    def maps(self, theta):
        f, k, cams = unpack(theta)
        out = {}
        for cam in CAMS:
            ax, ay, az = cam_axes(cam, *cams[cam])
            v = self.view[cam]
            cx, cy, cz = v @ ax, v @ ay, v @ az
            th = np.arccos(np.clip(cz, -1, 1))
            r = f * th * (1 + k * th * th)
            n = np.hypot(cx, cy) + 1e-9
            mx = (IMG_W / 2 + r * cx / n).astype(np.float32)
            my = (IMG_H / 2 + r * cy / n).astype(np.float32)
            valid = (th < np.radians(100)) & (r < IMG_W / 2 * 0.97) & (mx > 2) & (my > 2) \
                & (mx < IMG_W - 3) & (my < IMG_H - 3) & ~self.occ[cam]
            out[cam] = (mx, my, valid)
        return out

    def cost(self, theta):
        m = self.maps(theta)
        pairs = [("frontCenter", "sideLeft"), ("frontCenter", "sideRight"),
                 ("rearCenter", "sideLeft"), ("rearCenter", "sideRight")]
        total, n = 0.0, 0
        for imgs in self.sets:
            grads = {}
            for cam in CAMS:
                mx, my, valid = m[cam]
                pano = cv2.remap(imgs[cam], mx, my, cv2.INTER_LINEAR)
                gx = cv2.Sobel(pano, cv2.CV_32F, 1, 0, ksize=3)
                gy = cv2.Sobel(pano, cv2.CV_32F, 0, 1, ksize=3)
                grads[cam] = (np.hypot(gx, gy), valid)
            for a, b in pairs:
                ga, va = grads[a]
                gb, vb = grads[b]
                mask = va & vb
                cnt = mask.sum()
                if cnt < 300:
                    total += 1.0
                    n += 1
                    continue
                w = self.weight[mask]
                xa = ga[mask] - np.average(ga[mask], weights=w)
                xb = gb[mask] - np.average(gb[mask], weights=w)
                ncc = np.sum(w * xa * xb) / np.sqrt(np.sum(w * xa * xa) * np.sum(w * xb * xb) + 1e-9)
                total += 1.0 - ncc
                n += 1
        # Gentle pull towards the starting guess so unconstrained angles don't wander.
        reg = 1e-4 * np.sum(((theta - THETA0) / np.array([50, 0.1] + [20] * 10)) ** 2)
        return total / n + reg

    def panorama(self, theta, set_index, color_sets):
        """Blended colour panorama for a visual check."""
        m = self.maps(theta)
        f, k, cams = unpack(theta)
        acc = np.zeros(self.shape + (3,), np.float32)
        wsum = np.zeros(self.shape, np.float32)
        for cam in CAMS:
            mx, my, valid = m[cam]
            img = color_sets[set_index][cam].astype(np.float32)
            p = cv2.remap(img, mx, my, cv2.INTER_LINEAR)
            ax, ay, az = cam_axes(cam, *cams[cam])
            th = np.arccos(np.clip(self.view[cam] @ az, -1, 1))
            w = np.clip(1 - th / np.radians(100), 0, 1) ** 4 * valid
            acc += p * w[..., None]
            wsum += w
        out = acc / np.maximum(wsum, 1e-6)[..., None]
        return np.flipud(out).clip(0, 255).astype(np.uint8)


def load_sets(frames_dir):
    groups = {}
    for path in glob.glob(os.path.join(frames_dir, "*.png")):
        name = os.path.basename(path)[:-4]
        for cam in CAMS:
            if name.endswith("_" + cam):
                groups.setdefault(name[: -len(cam) - 1], {})[cam] = cv2.imread(path)
    return [g for _, g in sorted(groups.items()) if len(g) == 4]


def main():
    frames_dir, out_dir = sys.argv[1], sys.argv[2]
    os.makedirs(out_dir, exist_ok=True)
    sets = load_sets(frames_dir)
    print(f"{len(sets)} frame sets")

    theta = THETA0.copy()
    if len(sys.argv) > 3:   # start from an earlier result
        prev = json.load(open(sys.argv[3]))
        pc = prev["cameras"]
        theta = np.array([prev["focalPixels"], prev["cubic"], pc["frontCenter"]["pitch"],
                          *[pc[c][k] for c in ["rearCenter", "sideLeft", "sideRight"] for k in ("yaw", "pitch", "roll")]])
    for blur in ((4.0, 2.0, 1.5) if len(sys.argv) > 3 else (6.0, 3.0, 1.5)):
        prob = Problem(sets, blur)
        print(f"blur {blur}: start cost {prob.cost(theta):.4f}", flush=True)
        res = minimize(prob.cost, theta, method="Powell", bounds=BOUNDS,
                       options={"maxiter": 8, "xtol": 1e-3, "ftol": 1e-5})
        theta = res.x
        print(f"blur {blur}: cost {res.fun:.4f}  theta {np.round(theta, 3).tolist()}", flush=True)

    prob = Problem(sets, 1.5)
    f, k, cams = unpack(theta)
    result = {
        "imageWidth": IMG_W, "imageHeight": IMG_H,
        "focalPixels": f, "cubic": k,
        "cameras": {c: {"yaw": cams[c][0], "pitch": cams[c][1], "roll": cams[c][2],
                        "position": CAM_POS[c].tolist()} for c in CAMS},
        "profile": PROFILE, "eye": EYE.tolist(), "bowlRadius": BOWL_RADIUS,
        "bodyMin": BODY_MIN.tolist(), "bodyMax": BODY_MAX.tolist(),
        "cost": {"before": Problem(sets, 1.5).cost(THETA0), "after": prob.cost(theta)},
    }
    with open(os.path.join(out_dir, "calibration.json"), "w") as fh:
        json.dump(result, fh, indent=2)
    print(json.dumps(result["cost"]))
    for i in (0, len(sets) // 2, len(sets) - 1):
        before = prob.panorama(THETA0, i, sets)
        after = prob.panorama(theta, i, sets)
        cv2.imwrite(os.path.join(out_dir, f"pano_{i}.jpg"), np.vstack([before, after]))


if __name__ == "__main__":
    main()
