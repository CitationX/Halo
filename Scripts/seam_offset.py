"""
Measures how far apart two cameras draw the same lane line at a rear corner seam, on a top-down grid:
the side camera just ahead of the seam vs the rear camera just behind it. Returns the median sideways
offset in metres over all frames where both see a clear line (positive = the side camera draws it
further from the truck than the rear camera).

Usage (as a module): offset(sets, calib, side) with side "sideLeft" or "sideRight".
"""
import numpy as np
import cv2

import calibrate_surround as cs

STEP = 0.02
OUT = np.arange(0.25, 3.0, STEP)       # distance out from the body side (m)


def _project(pts, cam, c, f, k):
    pos = np.array(c["position"], float)
    v = pts - pos
    v /= np.linalg.norm(v, axis=-1, keepdims=True)
    ax, ay, az = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
    cx, cy, cz = v @ ax, v @ ay, v @ az
    th = np.arccos(np.clip(cz, -1, 1))
    r = f * th * (1 + k * th * th)
    n = np.hypot(cx, cy) + 1e-9
    return ((cs.IMG_W / 2 + r * cx / n).astype(np.float32), (cs.IMG_H / 2 + r * cy / n).astype(np.float32),
            (th < np.radians(100)) & (r < cs.IMG_W / 2 * 0.97))


def _profile(gray, maps):
    mx, my, valid = maps
    g = cv2.remap(gray, mx, my, cv2.INTER_LINEAR)
    g = np.where(valid, g, np.nan)
    p = np.nanmean(g, axis=0)
    # High-pass: paint stands out from the asphalt around it.
    p = p - cv2.GaussianBlur(np.nan_to_num(p, nan=np.nanmean(p)).reshape(1, -1).astype(np.float32), (0, 0), 12).ravel()
    return np.nan_to_num(p)


def offset(sets, calib, side, seam_z=None, band=0.6):
    f, k = calib["focalPixels"], calib["cubic"]
    sign = -1.0 if side == "sideLeft" else 1.0
    edge = calib.get("bodyMin", cs.BODY_MIN.tolist())[0] if side == "sideLeft" else calib.get("bodyMax", cs.BODY_MAX.tolist())[0]
    rear_z = calib.get("bodyMin", cs.BODY_MIN.tolist())[2] if seam_z is None else seam_z
    xs = edge + sign * OUT
    zs_side = np.arange(rear_z + 0.1, rear_z + 0.1 + band, STEP)
    zs_rear = np.arange(rear_z - 0.1 - band, rear_z - 0.1, STEP)
    def grid(zs):
        gx, gz = np.meshgrid(xs, zs)
        return np.stack([gx, np.zeros_like(gx), gz], axis=-1)
    ms = _project(grid(zs_side), side, calib["cameras"][side], f, k)
    mr = _project(grid(zs_rear), "rearCenter", calib["cameras"]["rearCenter"], f, k)
    shifts = []
    lim = int(0.8 / STEP)
    for s in sets:
        a = _profile(cv2.cvtColor(s[side], cv2.COLOR_BGR2GRAY).astype(np.float32), ms)
        b = _profile(cv2.cvtColor(s["rearCenter"], cv2.COLOR_BGR2GRAY).astype(np.float32), mr)
        if a.std() < 1.5 or b.std() < 1.5:
            continue
        best, best_c = 0, -1.0
        for sh in range(-lim, lim + 1):
            aa = a[max(0, sh): len(a) + min(0, sh)]
            bb = b[max(0, -sh): len(b) + min(0, -sh)]
            c = np.corrcoef(aa, bb)[0, 1]
            if c > best_c:
                best, best_c = sh, c
        if best_c > 0.6:
            shifts.append(best * STEP)    # side camera further out than the other -> positive
    return (float(np.median(shifts)) if shifts else float("nan")), len(shifts)


def offset_front(sets, calib, side, band=0.6):
    """Same as offset(), at the front corner seam: side camera just behind it vs the front camera ahead."""
    f, k = calib["focalPixels"], calib["cubic"]
    sign = -1.0 if side == "sideLeft" else 1.0
    edge = calib.get("bodyMin", cs.BODY_MIN.tolist())[0] if side == "sideLeft" else calib.get("bodyMax", cs.BODY_MAX.tolist())[0]
    front_z = calib.get("bodyMax", cs.BODY_MAX.tolist())[2]
    xs = edge + sign * OUT
    def grid(zs):
        gx, gz = np.meshgrid(xs, zs)
        return np.stack([gx, np.zeros_like(gx), gz], axis=-1)
    ms = _project(grid(np.arange(front_z - 0.1 - band, front_z - 0.1, STEP)), side, calib["cameras"][side], f, k)
    mf = _project(grid(np.arange(front_z + 0.1, front_z + 0.1 + band, STEP)), "frontCenter", calib["cameras"]["frontCenter"], f, k)
    shifts, lim = [], int(0.8 / STEP)
    for s in sets:
        a = _profile(cv2.cvtColor(s[side], cv2.COLOR_BGR2GRAY).astype(np.float32), ms)
        b = _profile(cv2.cvtColor(s["frontCenter"], cv2.COLOR_BGR2GRAY).astype(np.float32), mf)
        if a.std() < 1.5 or b.std() < 1.5:
            continue
        best, best_c = 0, -1.0
        for sh in range(-lim, lim + 1):
            aa = a[max(0, sh): len(a) + min(0, sh)]
            bb = b[max(0, -sh): len(b) + min(0, -sh)]
            c = np.corrcoef(aa, bb)[0, 1]
            if c > best_c:
                best, best_c = sh, c
        if best_c > 0.6:
            shifts.append(best * STEP)
    return (float(np.median(shifts)) if shifts else float("nan")), len(shifts)
