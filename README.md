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
vehicle). The built-in R1S profile in `HaloRender` came from 40 frame sets of real footage; R1T and R2 use
published dimensions with R1S angles until calibrated.

### Printed-marker calibration (your own vehicle)

One-time Python setup (kept inside `build/`):

```sh
uv venv build/calib-venv && VIRTUAL_ENV=build/calib-venv uv pip install -r Scripts/requirements-calibration.txt
```

1. Make the kit: `build/calib-venv/bin/python Scripts/marker_layout.py build/markers.pdf --vehicle R1S`.
   Print all pages at 100% ("Actual size"); the black squares must measure 180 mm.
2. Follow page 1: tape a box around the vehicle (FRONT / REAR lines at the bumpers, LEFT / RIGHT lines at
   the outside of the tyres), then tape the 16 markers at the printed distances, arrows to the front.
3. Save a Road Cam clip with the vehicle still and nobody walking around. Note its time.
4. Solve:
   ```sh
   build/calib-venv/bin/python Scripts/marker_calibrate.py /Volumes/<drive> <MM_DD_YY_HHMMSS> \
       --vehicle R1S --box-length-cm <front-to-rear> --box-width-cm <left-to-right> --out build/my-calibration
   ```
   Check `build/my-calibration/detections_*.jpg` (green = found, red = fitted) and any warnings.
5. In Halo: 360° view → Adjust → **Load Calibration File…** → `calibration.json`.

`Scripts/test_marker_calibration.py` checks the whole chain on synthetic footage. Over four random setups
with sheets up to 3 cm off their marks, neighbouring cameras placed the same ground point 0.9–2.1 cm apart
(median) after calibration, versus 34–102 cm before.
