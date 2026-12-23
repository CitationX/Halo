"""
End-to-end check of the printed-marker calibration on synthetic footage.

Renders fisheye images of the ten markers lying on the ground, using a known "true" calibration that
differs from the starting guess, with markers a few cm / degrees off their marks. Then runs detection
and the solver and reports how close the recovered calibration is to the truth.

Usage: python test_marker_calibration.py [out dir]
"""
import math
import os
import sys

import cv2
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import calibrate_surround as cs  # noqa: E402
import marker_calibrate as mc  # noqa: E402
import marker_layout as ml  # noqa: E402

W, H = 1920, 1536
MM_PER_PX = 3.0
GROUND_X = (-5.0, 5.0)
GROUND_Z = (-6.0, 6.0)


def ground_texture(markers, marker_size, rng):
    """Asphalt-grey ground with white sheets and the markers on them (top-down, x right, z up)."""
    w = int((GROUND_X[1] - GROUND_X[0]) * 1000 / MM_PER_PX)
    h = int((GROUND_Z[1] - GROUND_Z[0]) * 1000 / MM_PER_PX)
    tex = (rng.normal(95, 12, (h, w))).clip(0, 255).astype(np.uint8)
    tex = cv2.GaussianBlur(tex, (0, 0), 1.2)
    dic = cv2.aruco.getPredefinedDictionary(ml.ARUCO_DICT)

    def to_px(x, z):
        return ((x - GROUND_X[0]) * 1000 / MM_PER_PX, (GROUND_Z[1] - z) * 1000 / MM_PER_PX)

    for mid, (x, z, yaw) in markers.items():
        # white letter sheet
        sheet = np.array([[-0.108, 0.1395], [0.108, 0.1395], [0.108, -0.1395], [-0.108, -0.1395]])
        c, s = math.cos(yaw), math.sin(yaw)
        sheet = sheet @ np.array([[c, -s], [s, c]]).T + [x, z]
        cv2.fillConvexPoly(tex, np.array([to_px(*p) for p in sheet], np.int32), 245)
        # marker, warped into place
        img = cv2.aruco.generateImageMarker(dic, mid, 600, borderBits=1)
        corners = ml.marker_corners((x, z), marker_size, yaw)
        dst = np.float32([to_px(p[0], p[2]) for p in corners])
        src = np.float32([[0, 0], [599, 0], [599, 599], [0, 599]])
        M = cv2.getPerspectiveTransform(src, dst)
        warped = cv2.warpPerspective(img, M, (w, h), flags=cv2.INTER_AREA, borderValue=255)
        mask = cv2.warpPerspective(np.full((600, 600), 255, np.uint8), M, (w, h)) > 0
        tex[mask] = (warped[mask].astype(np.float32) * 0.85 + 20).astype(np.uint8)
    return tex


def render(cam, truth, tex, rng):
    f, k = truth["focal"], truth["cubic"]
    c = truth["cameras"][cam]
    ax, ay, az = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
    pos = np.array(c["position"])
    u, v = np.meshgrid(np.arange(W) + 0.5, np.arange(H) + 0.5)
    dx, dy = u - W / 2, v - H / 2
    r = np.hypot(dx, dy) + 1e-9
    th = mc.theta_from_radius(r, f, k)
    sx, sy, sz = np.sin(th) * dx / r, np.sin(th) * dy / r, np.cos(th)
    d = sx[..., None] * ax + sy[..., None] * ay + sz[..., None] * az
    down = d[..., 1] < -1e-3
    t = np.where(down, pos[1] / np.maximum(-d[..., 1], 1e-3), 0)
    gx = pos[0] + t * d[..., 0]
    gz = pos[2] + t * d[..., 2]
    mx = ((gx - GROUND_X[0]) * 1000 / MM_PER_PX).astype(np.float32)
    my = ((GROUND_Z[1] - gz) * 1000 / MM_PER_PX).astype(np.float32)
    img = cv2.remap(tex, mx, my, cv2.INTER_LINEAR, borderValue=110)
    img[~down] = 200                                   # sky
    img[(r > W / 2 * 0.98) | (th > math.radians(100))] = 0   # outside the lens circle
    img = (img.astype(np.float32) + rng.normal(0, 3, img.shape)).clip(0, 255).astype(np.uint8)
    return cv2.cvtColor(img, cv2.COLOR_GRAY2BGR)


def ground_from_pixel(px, cam, calib, size=(W, H)):
    """Back-project fisheye pixels (N,2) to the ground (N,2 as x,z) with a calibration."""
    c = calib["cameras"][cam]
    f, k = calib.get("focal", calib.get("focalPixels")), calib.get("cubic")
    ax, ay, az = cs.cam_axes(cam, c["yaw"], c["pitch"], c["roll"])
    pp = c.get("principalPoint", (0, 0))
    dx, dy = px[:, 0] - size[0] / 2 - pp[0], px[:, 1] - size[1] / 2 - pp[1]
    r = np.hypot(dx, dy) + 1e-9
    th = mc.theta_from_radius(r, f, k)
    d = (np.sin(th) * dx / r)[:, None] * ax + (np.sin(th) * dy / r)[:, None] * ay + np.cos(th)[:, None] * az
    pos = np.array(c["position"])
    t = pos[1] / np.maximum(-d[:, 1], 1e-6)
    return np.column_stack([pos[0] + t * d[:, 0], pos[2] + t * d[:, 2]])


def seam_error(calib, truth):
    """How far apart two neighbouring cameras put the same ground point (cm), over their overlap."""
    pairs = [("frontCenter", "sideLeft"), ("frontCenter", "sideRight"),
             ("rearCenter", "sideLeft"), ("rearCenter", "sideRight")]
    xs, zs = np.meshgrid(np.linspace(-4, 4, 81), np.linspace(-5.5, 5.5, 111))
    g = np.column_stack([xs.ravel(), np.zeros(xs.size), zs.ravel()])
    near = (np.abs(g[:, 0]) > 1.1) | (np.abs(g[:, 2]) > 2.7)      # not under the vehicle
    near &= np.hypot(g[:, 0], g[:, 2]) < 4.5
    g = g[near]
    errs = []
    for a, b in pairs:
        est = {}
        ok = np.ones(len(g), bool)
        for cam in (a, b):
            tc = truth["cameras"][cam]
            axes = cs.cam_axes(cam, tc["yaw"], tc["pitch"], tc["roll"])
            px, vis = mc.project(g, np.array(tc["position"]), axes, truth["focal"], truth["cubic"], (W, H))
            r = np.hypot(px[:, 0] - W / 2, px[:, 1] - H / 2)
            ok &= vis & (r < W / 2 * 0.95) & (px[:, 1] > 0) & (px[:, 1] < H)
            est[cam] = ground_from_pixel(px, cam, calib)
        if ok.any():
            errs.append(np.linalg.norm(est[a][ok] - est[b][ok], axis=1))
    e = np.concatenate(errs) * 100
    return float(np.median(e)), float(np.percentile(e, 90))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "build/marker-test"
    os.makedirs(out, exist_ok=True)
    rng = np.random.default_rng(int(sys.argv[2]) if len(sys.argv) > 2 else 7)
    start = mc.start_from_profile("R1S", W)

    # The "true" vehicle: angles off by a few degrees, cameras off by a few cm, lens 3% different.
    truth = {"focal": start["focal"] * 1.03, "cubic": start["cubic"] + 0.01, "cameras": {}}
    for cam in cs.CAMS:
        s = start["cameras"][cam]
        truth["cameras"][cam] = {
            "yaw": s["yaw"] + rng.uniform(-4, 4), "pitch": s["pitch"] + rng.uniform(-4, 4),
            "roll": s["roll"] + rng.uniform(-3, 3),
            "position": (np.array(s["position"]) + rng.uniform(-0.04, 0.04, 3)).tolist(),
        }
    nominal = ml.marker_positions("R1S")
    markers = {m: (x + rng.uniform(-0.03, 0.03), z + rng.uniform(-0.03, 0.03), math.radians(rng.uniform(-3, 3)))
               for m, (x, z) in nominal.items()}

    tex = ground_texture(markers, 0.18, rng)
    frames = {cam: [render(cam, truth, tex, rng)] for cam in cs.CAMS}
    for cam, fr in frames.items():
        cv2.imwrite(os.path.join(out, f"synthetic_{cam}.jpg"), fr[0])

    result = mc.calibrate(frames, "R1S", None, None, 180, out)

    print("\nRecovered vs true (start):")
    print(f"  focal {result['focalPixels']:.1f}  true {truth['focal']:.1f}  (start {start['focal']:.1f})")
    worst = 0.0
    for cam in cs.CAMS:
        rc, tc, sc = result["cameras"][cam], truth["cameras"][cam], start["cameras"][cam]
        errs = [rc[a] - tc[a] for a in ("yaw", "pitch", "roll")]
        start_errs = [sc[a] - tc[a] for a in ("yaw", "pitch", "roll")]
        pos_err = np.linalg.norm(np.array(rc["position"]) - np.array(tc["position"]))
        worst = max(worst, max(abs(e) for e in errs))
        print(f"  {cam:12s} angle error yaw/pitch/roll {np.round(errs, 2).tolist()} deg "
              f"(started {np.round(start_errs, 1).tolist()}), position error {pos_err * 100:.1f} cm")
    start_seam = seam_error(start, truth)
    end_seam = seam_error(result, truth)
    print(f"\nseam mismatch on the ground within 4.5 m, median / 90th percentile:")
    print(f"  before {start_seam[0]:.1f} / {start_seam[1]:.1f} cm   after {end_seam[0]:.1f} / {end_seam[1]:.1f} cm")
    ok = end_seam[1] < 3.0
    print(f"worst absolute angle error {worst:.2f} deg (limited by how precisely the sheets are placed)")
    print("PASS" if ok else "FAIL")


if __name__ == "__main__":
    main()
