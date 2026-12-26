# Halo

A viewer for the video a Rivian records to its USB drive — Road Cam saved clips, Gear Guard events and
Incident Cam — for macOS, iPhone and iPad. Everything stays on the device; there is no account and no upload.

Halo is an independent project and is not affiliated with or endorsed by Rivian.

## Features

- Reads the drive (or a copy of it) directly: `RoadCam/`, `GearGuardVideo/{Events,Incidents,Starred}`,
  `IncidentCam/`, `LaunchCam/`, recognised by `riv_video_data.txt`.
- All cameras play in sync, laid out as they sit on the vehicle (front on top, rear below, sides at the sides).
- **360° view**: the four fisheye cameras stitched into one surround view you can drag to look around,
  rendered with Metal using a ground-and-wall "bowl" model and per-vehicle camera calibration.
- Map of every clip, from the GPS point Rivian writes into each MP4 (`udta/©xyz`), plus the car's time zone
  (worked out from the file name's local time vs the MP4's UTC creation time).
- Frame stepping, 0.25×–8× playback, scrubbing across files.

## Layout

| Path | What |
|---|---|
| `Sources/HaloCore` | Drive scanner, file-name and MP4 header parsing. Foundation only. |
| `Sources/HaloRender` | Metal surround-view renderer and vehicle camera profiles (R1S, R1T, R2). |
| `Sources/HaloUI` | SwiftUI screens and synced playback shared by both apps. |
| `Sources/HaloMac` | macOS app entry point. |
| `Apps/iOS` | iPhone / iPad app (XcodeGen spec + entry point). |
| `Sources/ggscan`, `Sources/ggrender` | Command-line drive scanner and offline 360° renderer. |
| `Scripts/calibrate_surround.py` | Solves camera angles and lens model from footage. |

## Building

macOS app:

```sh
swift run HaloMac /path/to/drive          # run from source
Scripts/package-app.sh                 # build/Halo.app
```

iOS app:

```sh
Scripts/generate-ios-project.sh        # creates Apps/iOS/Halo.xcodeproj (downloads XcodeGen into build/tools)
open Apps/iOS/Halo.xcodeproj           # pick your team under Signing, then run on a device
```

Tests: `swift test`. Set `HALO_DEBUG=1` to log playback diagnostics.

## Rivian drive format (as observed)

- File names: `MM_DD_YY_HHMMSS_video_<camera>.mp4` in local time; cameras `frontCenter`, `rearCenter`,
  `sideLeft`, `sideRight` (and `gearGuard` on some vehicles). Gear Guard event clips may end in `_t`.
- 1920×1536 H.264, 30 fps, ~10 Mbit/s, no audio, up to 120 s per file; fisheye lenses (~190°).
- One GPS point per file, ISO 6709, in the MP4 `udta/©xyz` box (e.g. `+37.4119-121.9564/`).
- Gear Guard saves only the camera that triggered.

## Calibration

`Scripts/calibrate_surround.py` fits each camera's yaw / pitch / roll and the shared fisheye lens so that
neighbouring cameras agree where they overlap (`Scripts/refine_surround.py` weights the road near the
vehicle). The built-in R1S profile came from real footage and lane lines; R1T and R2 are estimates
from published dimensions until calibrated with the marker kit.

### Printed-marker calibration (your own vehicle) — Mac app

Everything runs in Halo on a Mac: **Window › Camera Calibration…** (⌥⌘C).

1. Pick the vehicle and **Save Calibration Kit PDF…**. Print at 100% (Actual size) on US Letter. Each
   250 mm QR code spans two sheets: cut sheet A on its dashed line and butt it to sheet B.
2. Follow page 1: tape a box around the vehicle (FRONT / REAR lines at the bumpers, LEFT / RIGHT lines at
   the outside of the tyres), then tape the 16 markers at the printed distances, arrows to the front.
3. Save a clip with the vehicle still and nobody walking around. Open the drive in Halo.
4. In the Calibration window pick the clip, enter the two box measurements and **Find Markers & Solve**.
   The camera tiles show what was found (green) and where the solved cameras put it (red); 360° shows
   before / after. Then **Save as Profile** or **Export .halocal…**.

How it works: QR codes ("HALO:<id>") are read with Apple's Vision framework on top-down pictures of the
ground made through the starting calibration (so codes look square whatever the camera angle), then
again through the solved settings. `MarkerSolver` (HaloRender) fits each camera's angles, position and
its own lens, refines the marker positions and drops misread sightings.

`ggmarker synth <R1S|R1T|R2> <dir> [mm]` renders synthetic camera frames of the kit around a vehicle with
known settings and checks the result; `ggmarker solve <drive> <clip> <vehicle> [lengthCm widthCm mm]` runs
a real clip; `ggmarker kit <vehicle> <out.pdf>` writes the kit. On synthetic frames with 250 mm codes all
three vehicles come back within about 1–1.6° per camera and an R2-style front lens within about 1%;
180–200 mm codes failed for some cameras, which is why the kit uses 250 mm.

### Calibration files (.halocal)

Calibrations are plain JSON (`.halocal`, also readable as `calibration.json`): lens, each camera's angles,
position and optional own lens and touch-up, the body box, and `formatVersion`. The built-in profiles ship
as `Sources/HaloRender/Profiles/*.halocal`; opening a `.halocal` from Finder, Files, AirDrop or Messages
adds it to Halo.
