"""
Solves the surround-view calibration from a clip of the printed markers (see marker_layout.py).

Steps:
  1. Read a few frames from each camera of one clip (the vehicle and markers must be still).
  2. Find the markers. Fisheye images bend straight edges, so each image is first cut into several
     ordinary (pinhole) views; markers are found there and their corners mapped back to exact
     fisheye pixel positions.
  3. Least-squares fit of each camera's yaw / pitch / roll / position and the shared fisheye lens,
     so the known marker corners on the ground land on the pixels where they were seen.
     Marker positions are also refined, so a sheet a few cm off its mark doesn't skew the result.

Usage:
  python marker_calibrate.py <drive or folder> <clip time MM_DD_YY_HHMMSS> --out <dir>
         [--vehicle R1S] [--box-length-cm 510] [--box-width-cm 200] [--marker-mm 180]
Writes <out>/calibration.json (load it in Halo: 360° view > Adjust > Load Calibration) and
<out>/detections_<camera>.jpg showing what was found (green) and where the fit puts it (red).
"""
import argparse
import glob
import json
import math
import os
import sys

import cv2
import numpy as np
from scipy.optimize import least_squares

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402  (camera model shared with the footage solver)
import marker_layout as ml  # noqa: E402

CAMS = cs.CAMS


# ---------------------------------------------------------------- lens model (full-resolution pixels)

def project(points, cam_pos, axes, f, k, size, pp=(0.0, 0.0)):
    """Vehicle-frame points (N,3) -> fisheye pixels (N,2), plus a mask of points in front of the lens."""
    ax, ay, az = axes
    v = points - cam_pos
    v = v / np.linalg.norm(v, axis=1, keepdims=True)
    cx, cy, cz = v @ ax, v @ ay, v @ az
    th = np.arccos(np.clip(cz, -1, 1))
    r = f * th * (1 + k * th * th)
    n = np.hypot(cx, cy) + 1e-12
    u = size[0] / 2 + pp[0] + r * cx / n
    w = size[1] / 2 + pp[1] + r * cy / n
    return np.column_stack([u, w]), th < math.radians(100)


def theta_from_radius(r, f, k):
    """Inverse of r = f*theta*(1+k*theta^2) (Newton)."""
    th = r / f
    for _ in range(8):
        g = f * th * (1 + k * th * th) - r
        dg = f * (1 + 3 * k * th * th)
        th = th - g / dg
    return th


# ---------------------------------------------------------------- detection

def pinhole_views():
    """Virtual views as (yaw, pitch) in the camera's own frame, degrees; pitch positive = towards image bottom."""
    return [(0, 0), (-55, 0), (55, 0), (0, 45), (-50, 40), (50, 40), (-80, 15), (80, 15), (-85, -5), (85, -5)]


def view_maps(yaw_deg, pitch_deg, f, k, size, out=1600, fov_deg=80):
    """Remap tables from a pinhole view to the fisheye image."""
    fp = out / 2 / math.tan(math.radians(fov_deg) / 2)
    u, v = np.meshgrid(np.arange(out) - out / 2 + 0.5, np.arange(out) - out / 2 + 0.5)
    rays = np.stack([u / fp, v / fp, np.ones_like(u)], axis=-1)
    rays /= np.linalg.norm(rays, axis=-1, keepdims=True)
    yw, pt = math.radians(yaw_deg), math.radians(pitch_deg)
    # pitch about x (down = +y), then yaw about y
    Rx = np.array([[1, 0, 0], [0, math.cos(pt), math.sin(pt)], [0, -math.sin(pt), math.cos(pt)]]).T
    Ry = np.array([[math.cos(yw), 0, math.sin(yw)], [0, 1, 0], [-math.sin(yw), 0, math.cos(yw)]])
    d = rays @ (Ry @ Rx).T
    th = np.arccos(np.clip(d[..., 2], -1, 1))
    r = f * th * (1 + k * th * th)
    n = np.hypot(d[..., 0], d[..., 1]) + 1e-12
    mx = (size[0] / 2 + r * d[..., 0] / n).astype(np.float32)
    my = (size[1] / 2 + r * d[..., 1] / n).astype(np.float32)
    return mx, my


def detect(img, f, k):
    """{marker id: (4,2) fisheye-pixel corners}."""
    size = (img.shape[1], img.shape[0])
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY) if img.ndim == 3 else img
    params = cv2.aruco.DetectorParameters()
    params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
    det = cv2.aruco.ArucoDetector(cv2.aruco.getPredefinedDictionary(ml.ARUCO_DICT), params)
    found = {}
    for yaw, pitch in pinhole_views():
        mx, my = view_maps(yaw, pitch, f, k, size)
        view = cv2.remap(gray, mx, my, cv2.INTER_LINEAR, borderValue=0)
        corners, ids, _ = det.detectMarkers(view)
        if ids is None:
            continue
        for c, mid in zip(corners, ids.flatten()):
            c = c.reshape(4, 2)
            # how far the marker sits from the view's edge: prefer the most central sighting
            margin = min(c.min(), (view.shape[0] - 1) - c.max())
            # map corners back to fisheye pixels through the same tables
            fx = cv2.remap(mx, c[:, 0:1].astype(np.float32), c[:, 1:2].astype(np.float32), cv2.INTER_LINEAR).ravel()
            fy = cv2.remap(my, c[:, 0:1].astype(np.float32), c[:, 1:2].astype(np.float32), cv2.INTER_LINEAR).ravel()
            pts = np.column_stack([fx, fy])
            if int(mid) not in found or margin > found[int(mid)][1]:
                found[int(mid)] = (pts, margin)
    return {mid: pts for mid, (pts, _) in found.items() if mid < len(ml.LAYOUT)}


# ---------------------------------------------------------------- solve

class Model:
    """Parameter vector: f, k | per camera yaw, pitch, roll, dx, dy, dz, ppx, ppy | per marker x, z, yaw."""

    def __init__(self, start, marker_pos):
        self.start = start
        self.cams = CAMS
        self.mids = sorted(marker_pos)
        self.marker_pos = marker_pos

    def x0(self):
        x = [self.start["focal"], self.start["cubic"]]
        for c in self.cams:
            p = self.start["cameras"][c]
            x += [p["yaw"], p["pitch"], p["roll"], 0, 0, 0, 0, 0]
        for m in self.mids:
            x += [*self.marker_pos[m], 0]
        return np.array(x, dtype=float)

    def unpack(self, x):
        f, k = x[0], x[1]
        cams = {}
        for i, c in enumerate(self.cams):
            y, p, r, dx, dy, dz, ppx, ppy = x[2 + 8 * i: 10 + 8 * i]
            pos = np.array(self.start["cameras"][c]["position"]) + [dx, dy, dz]
            cams[c] = dict(yaw=y, pitch=p, roll=r, position=pos, pp=(ppx, ppy))
        base = 2 + 8 * len(self.cams)
        markers = {m: x[base + 3 * j: base + 3 * j + 3] for j, m in enumerate(self.mids)}
        return f, k, cams, markers


def solve(observations, start, marker_pos, marker_size, image_size, sigma_marker=0.05, sigma_pos=0.08):
    """observations: list of (camera, marker id, (4,2) pixels)."""
    model = Model(start, marker_pos)
    x0 = model.x0()

    def residuals(x):
        f, k, cams, markers = model.unpack(x)
        res = []
        for cam, mid, px in observations:
            mx, mz, myaw = markers[mid]
            world = ml.marker_corners((mx, mz), marker_size, myaw)
            c = cams[cam]
            axes = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
            pred, _ = project(world, c["position"], axes, f, k, image_size, c["pp"])
            res.append((pred - px).ravel())          # pixels
        # priors: markers near their marks, cameras near their nominal spots, small principal-point shifts
        for m in model.mids:
            mx, mz, myaw = markers[m]
            px0 = marker_pos[m]
            res.append([(mx - px0[0]) / sigma_marker, (mz - px0[1]) / sigma_marker, myaw / math.radians(8)])
        for i, c in enumerate(model.cams):
            d = x[2 + 8 * i + 3: 2 + 8 * i + 6]
            pp = x[2 + 8 * i + 6: 2 + 8 * i + 8]
            res.append(d / sigma_pos)
            res.append(pp / 30.0)
        return np.concatenate([np.ravel(r) for r in res])

    sol = least_squares(residuals, x0, loss="soft_l1", f_scale=2.0, max_nfev=400)
    f, k, cams, markers = model.unpack(sol.x)
    # reprojection error per camera, from the observation residuals only
    r = residuals(sol.x)[: 8 * len(observations)].reshape(-1, 8)
    per_cam = {}
    for (cam, _, _), row in zip(observations, r):
        per_cam.setdefault(cam, []).extend(np.hypot(row[0::2], row[1::2]).tolist())
    rms = {c: float(np.sqrt(np.mean(np.square(v)))) for c, v in per_cam.items()}
    return f, k, cams, markers, rms


# ---------------------------------------------------------------- I/O

def find_clip(root, stamp):
    files = {}
    for cam in CAMS:
        hits = glob.glob(os.path.join(root, "**", f"{stamp}_video_{cam}*.mp4"), recursive=True)
        if hits:
            files[cam] = sorted(hits, key=len)[0]
    return files


def read_frames(path, count=5, start_s=1.0, step_s=1.5):
    cap = cv2.VideoCapture(path)
    frames = []
    for i in range(count):
        cap.set(cv2.CAP_PROP_POS_MSEC, (start_s + i * step_s) * 1000)
        ok, img = cap.read()
        if ok:
            frames.append(img)
    cap.release()
    return frames


def start_from_profile(vehicle, width):
    """Starting guess: the app's built-in profile for this vehicle, scaled to full resolution."""
    p = cs.PROFILES[vehicle]
    # Angles from the current R1S footage calibration (same as Sources/HaloRender built-in profile).
    angles = {
        "frontCenter": (0.0, 38.921, 0.0), "rearCenter": (-6.300, 34.247, -3.142),
        "sideLeft": (-4.631, 41.310, -6.983), "sideRight": (16.484, 45.275, 8.966),
    }
    return {
        "focal": 321.953 * width / 960, "cubic": 0.012814,
        "cameras": {c: {"yaw": angles[c][0], "pitch": angles[c][1], "roll": angles[c][2], "position": p[c]} for c in CAMS},
    }


def calibrate(frames_by_cam, vehicle, box_length_m, box_width_m, marker_mm, out_dir, log=print):
    any_img = next(iter(frames_by_cam.values()))[0]
    size = (any_img.shape[1], any_img.shape[0])
    start = start_from_profile(vehicle, size[0])
    marker_pos = ml.marker_positions(vehicle, box_length_m, box_width_m / 2 if box_width_m else None)
    marker_size = marker_mm / 1000.0

    observations = []
    seen = {}
    for cam, frames in frames_by_cam.items():
        per_marker = {}
        for img in frames:
            for mid, pts in detect(img, start["focal"], start["cubic"]).items():
                per_marker.setdefault(mid, []).append(pts)
        # median over frames: steadier corners
        for mid, lst in per_marker.items():
            if len(lst) >= max(1, len(frames) // 2):
                observations.append((cam, mid, np.median(np.stack(lst), axis=0)))
        seen[cam] = sorted(m for m, lst in per_marker.items() if len(lst) >= max(1, len(frames) // 2))
        log(f"{cam:12s} sees markers {seen[cam]}")

    shared = {m for m in marker_pos if sum(m in v for v in seen.values()) >= 2}
    log(f"markers seen by two cameras: {sorted(shared)}")
    # Each seam needs at least one marker both cameras see; say which and what to do if not.
    seam_hint = {("frontCenter", "sideLeft"): "1 or 10", ("frontCenter", "sideRight"): "2 or 11",
                 ("rearCenter", "sideLeft"): "7 or 12", ("rearCenter", "sideRight"): "8 or 13"}
    for (a, b), hint in seam_hint.items():
        if not set(seen.get(a, [])) & set(seen.get(b, [])):
            log(f"WARNING: no marker seen by both {a} and {b}; that seam may stay a few cm off. "
                f"Check detections_{a}.jpg and detections_{b}.jpg: marker {hint} should show in both. "
                f"Make sure it lies flat, isn't in glare or deep shadow, and record again.")
    missing = [c for c in CAMS if len(seen.get(c, [])) < 2]
    if missing:
        log(f"WARNING: too few markers for {missing}; those cameras keep their starting angles' influence.")

    f, k, cams, markers, rms = solve(observations, start, marker_pos, marker_size, size)
    for c in CAMS:
        log(f"{c:12s} yaw {cams[c]['yaw']:7.2f}  pitch {cams[c]['pitch']:6.2f}  roll {cams[c]['roll']:6.2f}  "
            f"pos {np.round(cams[c]['position'], 3).tolist()}  rms {rms.get(c, float('nan')):.2f} px")
    log(f"lens f {f:.1f} px @ {size[0]} wide, k {k:.4f}")

    os.makedirs(out_dir, exist_ok=True)
    result = {
        "imageWidth": size[0], "imageHeight": size[1],
        "focalPixels": float(f), "cubic": float(k),
        "cameras": {c: {"yaw": float(cams[c]["yaw"]), "pitch": float(cams[c]["pitch"]), "roll": float(cams[c]["roll"]),
                        "position": [float(v) for v in cams[c]["position"]],
                        "principalPoint": [float(cams[c]["pp"][0]), float(cams[c]["pp"][1])]} for c in CAMS},
        "profile": vehicle, "method": "printed markers",
        "reprojectionRMS": rms,
        "markers": {str(m): [float(v) for v in markers[m]] for m in markers},
        "bodyMin": cs.PROFILES[vehicle]["bodyMin"], "bodyMax": cs.PROFILES[vehicle]["bodyMax"],
    }
    with open(os.path.join(out_dir, "calibration.json"), "w") as fh:
        json.dump(result, fh, indent=2)

    # Diagnostic images: green = detected corners, red = where the fitted model puts them.
    for cam, frames in frames_by_cam.items():
        img = frames[0].copy()
        c = cams[cam]
        axes = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
        for oc, mid, px in observations:
            if oc != cam:
                continue
            world = ml.marker_corners(markers[mid][:2], marker_size, markers[mid][2])
            pred, _ = project(world, c["position"], axes, f, k, size, c["pp"])
            cv2.polylines(img, [px.astype(np.int32)], True, (0, 255, 0), 3)
            cv2.polylines(img, [pred.astype(np.int32)], True, (0, 0, 255), 2)
            cv2.putText(img, str(mid), tuple(px[0].astype(int)), cv2.FONT_HERSHEY_SIMPLEX, 1.4, (0, 255, 255), 3)
        cv2.imwrite(os.path.join(out_dir, f"detections_{cam}.jpg"), img, [cv2.IMWRITE_JPEG_QUALITY, 85])
    return result


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("drive")
    ap.add_argument("clip", help="clip time from the file names, e.g. 12_24_26_101500")
    ap.add_argument("--out", default="build/marker-calibration")
    ap.add_argument("--vehicle", default="R1S", choices=sorted(ml.VEHICLES))
    ap.add_argument("--box-length-cm", type=float, help="FRONT line to REAR line, as measured")
    ap.add_argument("--box-width-cm", type=float, help="LEFT line to RIGHT line, as measured")
    ap.add_argument("--marker-mm", type=float, default=180)
    a = ap.parse_args()

    files = find_clip(a.drive, a.clip)
    if len(files) < 2:
        sys.exit(f"Found {len(files)} camera files for {a.clip} under {a.drive}; need the clip's four cameras.")
    frames = {cam: read_frames(path) for cam, path in files.items()}
    calibrate(frames, a.vehicle,
              a.box_length_cm / 100 if a.box_length_cm else None,
              a.box_width_cm / 100 if a.box_width_cm else None,
              a.marker_mm, a.out)
    print(f"wrote {os.path.join(a.out, 'calibration.json')}")


if __name__ == "__main__":
    main()
