#!/usr/bin/env python3
"""
Builds the sample videos shipped inside Halo (shown with "Try Sample Videos" when no drive is open).

Takes one saved clip from a Rivian drive, keeps a short window around the moment that triggered it,
re-encodes it smaller, blurs the vehicle's own licence plate in the rear camera, and writes it in the
same folder layout and file naming as a real drive, with the GPS point and trigger time preserved.

Usage:
  python3 Scripts/make_sample.py <drive folder> <clip time MM_DD_YY_HHMMSS>
      [--before 12] [--after 14] [--width 1280] [--bitrate 2200k] [--blur-rear-bottom 0.22]
      [--out Sources/HaloUI/Resources/SampleDrive] [--keep] [--privacy]
  --keep     add this clip to the sample drive instead of replacing what's there
  --privacy  first blur people, faces and readable text (signs, plates) on every frame with ggprivacy
             (swift build --product ggprivacy -c release)
Needs ffmpeg and ffprobe.
"""
import argparse
import datetime as dt
import glob
import json
import os
import shutil
import subprocess
import sys

CAMS = ["frontCenter", "rearCenter", "sideLeft", "sideRight"]


def probe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-print_format", "json", "-show_format", path],
                         check=True, capture_output=True, text=True).stdout
    fmt = json.loads(out)["format"]
    tags = fmt.get("tags", {})
    return float(fmt["duration"]), tags.get("creation_time"), tags.get("location")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("drive")
    ap.add_argument("clip")
    ap.add_argument("--before", type=float, default=12, help="seconds kept before the trigger")
    ap.add_argument("--after", type=float, default=14, help="seconds kept after the trigger")
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--bitrate", default="2200k")
    ap.add_argument("--blur-rear-bottom", type=float, default=0.22,
                    help="fraction of the rear camera's height, from the bottom, to blur (licence plate)")
    ap.add_argument("--out", default="Sources/HaloUI/Resources/SampleDrive")
    ap.add_argument("--keep", action="store_true", help="add to the existing sample drive")
    ap.add_argument("--privacy", action="store_true", help="blur people, faces and text first (ggprivacy)")
    a = ap.parse_args()

    files = {}
    for cam in CAMS:
        hits = glob.glob(os.path.join(a.drive, "**", f"{a.clip}_video_{cam}.mp4"), recursive=True)
        if not hits:
            sys.exit(f"missing {cam} for {a.clip}")
        files[cam] = hits[0]

    # Trigger = the MP4's UTC creation time, converted to the car's local time (see HaloCore DriveScanner).
    duration, created, location = probe(files["frontCenter"])
    p = a.clip.split("_")
    start = dt.datetime(2000 + int(p[2]), int(p[0]), int(p[1]), int(p[3][:2]), int(p[3][2:4]), int(p[3][4:6]))
    created_utc = dt.datetime.strptime(created[:19], "%Y-%m-%dT%H:%M:%S")
    gap = (created_utc - start).total_seconds()
    offset = -round(gap / 900) * 900                     # local - UTC, rounded to 15 min
    trigger = (created_utc + dt.timedelta(seconds=offset) - start).total_seconds()
    if not 0 < trigger <= duration + 1:
        sys.exit(f"couldn't find the trigger (got {trigger:.1f}s in a {duration:.1f}s clip)")

    cut = max(0.0, trigger - a.before)
    length = min(duration - cut, a.before + a.after)
    new_start = start + dt.timedelta(seconds=round(cut))
    stamp = new_start.strftime("%m_%d_%y_%H%M%S")
    print(f"trigger at {trigger:.0f}s of {duration:.0f}s; keeping {cut:.0f}-{cut + length:.0f}s as {stamp}; GPS {location}")

    dest = os.path.join(a.out, "RoadCam", "SaveClips")
    if os.path.isdir(a.out) and not a.keep:
        shutil.rmtree(a.out)
    os.makedirs(dest, exist_ok=True)
    tmpdir = os.path.join("build", "sample-privacy")
    os.makedirs(tmpdir, exist_ok=True)
    height = a.width * 4 // 5
    for cam, src in files.items():
        out = os.path.join(dest, f"{stamp}_video_{cam}.mp4")
        graph = f"[0:v]scale={a.width}:{height}:flags=lanczos,format=yuv420p[out]"
        if cam == "rearCenter" and a.blur_rear_bottom > 0:
            band = int(height * a.blur_rear_bottom)
            graph = (f"[0:v]scale={a.width}:{height}:flags=lanczos,format=yuv420p,split[a][b];"
                     f"[b]crop={a.width}:{band}:0:{height - band},boxblur=24:4[blur];"
                     f"[a][blur]overlay=0:{height - band}[out]")
        source, seek = src, round(cut)
        if a.privacy:
            # Blur first, at full resolution, on just the part we keep.
            source = os.path.join(tmpdir, f"{stamp}_{cam}.mov")
            subprocess.run([".build/release/ggprivacy", src, source, f"{round(cut)}", f"{length:.2f}"], check=True)
            seek = 0
        cmd = ["ffmpeg", "-v", "error", "-y", "-ss", f"{seek}", "-i", source, "-t", f"{length:.2f}",
               "-filter_complex", graph, "-map", "[out]", "-an",
               "-c:v", "libx264", "-preset", "slow", "-profile:v", "high",
               "-b:v", a.bitrate, "-maxrate", a.bitrate, "-bufsize", "4M", "-g", "30",
               "-map_metadata", "-1",
               "-metadata", f"creation_time={created}",
               "-f", "mov", out]
        if location:
            cmd[-3:-3] = ["-metadata", f"location={location}"]
        subprocess.run(cmd, check=True)
        print(f"  {os.path.basename(out)}  {os.path.getsize(out) / 1e6:.1f} MB")

    with open(os.path.join(a.out, "riv_video_data.txt"), "w") as fh:
        fh.write("Halo sample drive\n")
    total = sum(os.path.getsize(os.path.join(dest, f)) for f in os.listdir(dest))
    print(f"total {total / 1e6:.1f} MB in {a.out}")


if __name__ == "__main__":
    main()
