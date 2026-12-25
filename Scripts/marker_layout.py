"""
Printed-marker calibration: where the markers go, and the printable PDF.

The vehicle is boxed in by four tape lines on the ground:
  * FRONT line: across the front, touching the front-most point of the front bumper.
  * REAR line:  across the back, touching the rear-most point of the rear bumper (or hitch, if fitted).
  * LEFT / RIGHT lines: along each side, touching the outer sidewalls of the front and rear tyres.
Each marker is placed at a measured distance from these lines, with its arrow pointing to the front.

Vehicle frame (same as the renderer): x = right, y = up, z = forward, metres, origin on the ground in the
middle of the box. FRONT line is z = +L/2, REAR line z = -L/2, side lines x = +/-S.

Usage: python marker_layout.py <out.pdf> [--vehicle R1S] [--marker-mm 180]
"""
import argparse
import math

import cv2
import numpy as np

ARUCO_DICT = cv2.aruco.DICT_4X4_50

# Box size per vehicle: L = front line to rear line, S = centre to the outside of the tyres.
# Body half width without mirrors (published), for the diagram.
VEHICLE_HALF_WIDTH = {"R1S": 1.0035, "R1T": 1.0035, "R2": 0.952}

VEHICLES = {
    "R1S": {"L": 5.10, "S": 1.00},
    "R1T": {"L": 5.514, "S": 1.00},   # 217.1 in
    "R2": {"L": 4.722, "S": 0.93},   # Rivian spec: 4,722 mm long
}

# id, name, placement text, position as a function of (L, S) -> (x, z)
LAYOUT = [
    (0, "Front centre", "120 cm in front of the FRONT line, on the centre line",
     lambda L, S: (0.0, L / 2 + 1.20)),
    (1, "Front-left corner", "80 cm in front of the FRONT line, 60 cm outside the LEFT line",
     lambda L, S: (-(S + 0.60), L / 2 + 0.80)),
    (2, "Front-right corner", "80 cm in front of the FRONT line, 60 cm outside the RIGHT line",
     lambda L, S: (S + 0.60, L / 2 + 0.80)),
    (3, "Left, front", "100 cm outside the LEFT line, 130 cm back from the FRONT line",
     lambda L, S: (-(S + 1.00), L / 2 - 1.30)),
    (4, "Left, rear", "100 cm outside the LEFT line, 130 cm forward of the REAR line",
     lambda L, S: (-(S + 1.00), -L / 2 + 1.30)),
    (5, "Right, front", "100 cm outside the RIGHT line, 130 cm back from the FRONT line",
     lambda L, S: (S + 1.00, L / 2 - 1.30)),
    (6, "Right, rear", "100 cm outside the RIGHT line, 130 cm forward of the REAR line",
     lambda L, S: (S + 1.00, -L / 2 + 1.30)),
    (7, "Rear-left corner", "80 cm behind the REAR line, 60 cm outside the LEFT line",
     lambda L, S: (-(S + 0.60), -L / 2 - 0.80)),
    (8, "Rear-right corner", "80 cm behind the REAR line, 60 cm outside the RIGHT line",
     lambda L, S: (S + 0.60, -L / 2 - 0.80)),
    (9, "Rear centre", "120 cm behind the REAR line, on the centre line",
     lambda L, S: (0.0, -L / 2 - 1.20)),
    (10, "Front-left outer corner", "160 cm in front of the FRONT line, 130 cm outside the LEFT line",
     lambda L, S: (-(S + 1.30), L / 2 + 1.60)),
    (11, "Front-right outer corner", "160 cm in front of the FRONT line, 130 cm outside the RIGHT line",
     lambda L, S: (S + 1.30, L / 2 + 1.60)),
    (12, "Rear-left outer corner", "160 cm behind the REAR line, 130 cm outside the LEFT line",
     lambda L, S: (-(S + 1.30), -L / 2 - 1.60)),
    (13, "Rear-right outer corner", "160 cm behind the REAR line, 130 cm outside the RIGHT line",
     lambda L, S: (S + 1.30, -L / 2 - 1.60)),
    (14, "Left, far", "200 cm outside the LEFT line, halfway between the FRONT and REAR lines",
     lambda L, S: (-(S + 2.00), 0.0)),
    (15, "Right, far", "200 cm outside the RIGHT line, halfway between the FRONT and REAR lines",
     lambda L, S: (S + 2.00, 0.0)),
]


def marker_positions(vehicle="R1S", length_m=None, side_m=None):
    """{id: (x, z)} in metres for this vehicle (optionally with the user's own box measurements)."""
    v = VEHICLES[vehicle]
    L = length_m if length_m else v["L"]
    S = side_m if side_m else v["S"]
    return {mid: f(L, S) for mid, _, _, f in LAYOUT}


def marker_corners(center, size_m, yaw_rad=0.0):
    """Ground corners in ArUco order (top-left, top-right, bottom-right, bottom-left), sheet top = forward."""
    x, z = center
    h = size_m / 2
    local = np.array([[-h, h], [h, h], [h, -h], [-h, -h]])   # (x right, z forward)
    c, s = math.cos(yaw_rad), math.sin(yaw_rad)
    rot = np.array([[c, -s], [s, c]])
    pts = local @ rot.T + np.array([x, z])
    return np.column_stack([pts[:, 0], np.zeros(4), pts[:, 1]])   # (x, y=0, z)


# ---------------------------------------------------------------- PDF

def _font(size):
    from PIL import ImageFont
    for path in ("/System/Library/Fonts/HelveticaNeue.ttc", "/System/Library/Fonts/Helvetica.ttc"):
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default()


def _centered(draw, y, text, font, width, fill=(0, 0, 0)):
    w = draw.textlength(text, font=font)
    draw.text(((width - w) / 2, y), text, font=font, fill=fill)


def marker_page(mid, name, how, marker_mm, dpi=300):
    from PIL import Image, ImageDraw
    W, H = int(8.5 * dpi), int(11 * dpi)
    page = Image.new("RGB", (W, H), "white")
    d = ImageDraw.Draw(page)
    side = int(round(marker_mm / 25.4 * dpi))
    marker = cv2.aruco.generateImageMarker(cv2.aruco.getPredefinedDictionary(ARUCO_DICT), mid, side, borderBits=1)
    top = int(1.55 * dpi)
    page.paste(Image.fromarray(marker).convert("RGB"), ((W - side) // 2, top))

    # Arrow and heading above the marker
    ax, ay = W // 2, int(0.35 * dpi)
    d.polygon([(ax, ay), (ax - 70, ay + 110), (ax + 70, ay + 110)], fill=(0, 0, 0))
    d.rectangle([ax - 22, ay + 105, ax + 22, ay + 230], fill=(0, 0, 0))
    _centered(d, int(0.25 * dpi), "FRONT OF VEHICLE", _font(48), W // 2 + 520)
    _centered(d, int(1.0 * dpi), f"Marker {mid}  ·  {name}", _font(64), W)

    # Placement and checks below
    y = top + side + int(0.25 * dpi)
    _centered(d, y, how, _font(46), W)
    _centered(d, y + 80, "Measure to the centre of the black square. Arrow points to the front of the vehicle.", _font(34), W, (90, 90, 90))
    _centered(d, y + 135, f"Check: the black square should measure {marker_mm} mm. If not, print at 100% / Actual size.", _font(34), W, (90, 90, 90))
    d.line([(W // 2 - 300, y + 230), (W // 2 + 300, y + 230)], fill=(0, 0, 0), width=4)
    _centered(d, y + 245, "Halo surround-view calibration", _font(30), W, (140, 140, 140))
    return page


def guide_page(vehicle, marker_mm, dpi=300):
    """Page 1: top-down placement diagram and the steps."""
    from PIL import Image, ImageDraw
    W, H = int(8.5 * dpi), int(11 * dpi)
    page = Image.new("RGB", (W, H), "white")
    d = ImageDraw.Draw(page)
    v = VEHICLES[vehicle]
    L, S = v["L"], v["S"]
    pos = marker_positions(vehicle)

    _centered(d, int(0.4 * dpi), f"Halo camera calibration — {vehicle}", _font(80), W)
    _centered(d, int(0.75 * dpi), "Top-down view. Not to scale for the markers.", _font(36), W, (110, 110, 110))

    # Diagram
    scale = 135   # px per metre
    cx, cy = W // 2, int(4.05 * dpi)
    def P(x, z):
        return (cx + x * scale, cy - z * scale)
    # vehicle body, then the tape box on top
    bw = VEHICLE_HALF_WIDTH[vehicle]
    d.rounded_rectangle([P(-bw, L / 2 - 0.02), P(bw, -L / 2 + 0.02)], radius=40, outline=(60, 60, 60), width=6, fill=(235, 235, 235))
    d.rectangle([P(-S, L / 2), P(S, -L / 2)], outline=(230, 140, 20), width=8)
    d.polygon([P(0, L / 2 - 0.4), P(-0.3, L / 2 - 0.9), P(0.3, L / 2 - 0.9)], fill=(60, 60, 60))
    _centered(d, P(0, 0)[1] - 30, "VEHICLE", _font(48), W, (60, 60, 60))
    f = _font(30)
    d.text((P(S, L / 2)[0] + 12, P(S, L / 2)[1] - 44), "FRONT line", font=f, fill=(200, 110, 10))
    d.text((P(S, -L / 2)[0] + 12, P(S, -L / 2)[1] + 6), "REAR line", font=f, fill=(200, 110, 10))
    d.text((P(-S, 0)[0] - 150, P(-S, 0)[1]), "LEFT\nline", font=f, fill=(200, 110, 10))
    d.text((P(S, 0)[0] + 14, P(S, 0)[1]), "RIGHT\nline", font=f, fill=(200, 110, 10))
    for mid, name, _, _ in LAYOUT:
        x, z = pos[mid]
        px, pz = P(x, z)
        r = 0.18 * scale
        d.rectangle([px - r / 2, pz - r / 2, px + r / 2, pz + r / 2], fill=(0, 0, 0))
        d.text((px + r / 2 + 10, pz - 20), str(mid), font=_font(40), fill=(0, 0, 0))

    # Steps
    steps = [
        "1. Park on flat, level ground with about 2.5 m of space all around the vehicle. Daylight or bright light.",
        "2. Mark the box with painter's tape: FRONT and REAR lines square across the vehicle, touching the",
        "    bumper (use a box against the bumper to find the spot on the ground). LEFT and RIGHT lines touching",
        "    the outside of the front and rear tyres. Straight wheels.",
        "3. Tape each marker flat, arrow pointing to the FRONT, at the distance printed on its page:",
    ]
    for mid, name, how, _ in LAYOUT:
        steps.append(f"      {mid}. {name}: {how}")
    steps += [
        "4. Measure the box: FRONT line to REAR line, and LEFT line to RIGHT line. Write them down.",
        "5. With nobody walking around, save a Road Cam clip (keep the vehicle still for 10 seconds).",
        "6. Copy the drive, then run: Scripts/marker_calibrate.py <drive> <clip time> with your measurements.",
        f"   Markers must print at {marker_mm} mm. Measure one and pass --marker-mm if it differs.",
    ]
    y = int(7.0 * dpi)
    for line in steps:
        d.text((int(0.6 * dpi), y), line, font=_font(30), fill=(20, 20, 20))
        y += 44
    return page


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--vehicle", default="R1S", choices=sorted(VEHICLES))
    ap.add_argument("--marker-mm", type=int, default=180)
    a = ap.parse_args()
    pages = [guide_page(a.vehicle, a.marker_mm)] + [marker_page(mid, name, how, a.marker_mm) for mid, name, how, _ in LAYOUT]
    pages[0].save(a.out, save_all=True, append_images=pages[1:], resolution=300.0)
    print(f"wrote {a.out} ({len(pages)} pages)")


if __name__ == "__main__":
    main()
