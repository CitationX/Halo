#!/bin/zsh
# Makes App Store screenshots from the simulators, using the bundled sample clip.
# Usage: Scripts/app-store-screenshots.sh
# Output: Docs/AppStore/screenshots/<device>/NN-name.png
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE="com.onbitapps.halo"
APP="build/ios-dd/Build/Products/Debug-iphonesimulator/Halo.app"

echo "==> Building"
mkdir -p build
if ! xcodebuild -project Apps/iOS/Halo.xcodeproj -scheme Halo -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/ios-dd build > build/screenshots-build.log 2>&1; then
  grep -E "error:" build/screenshots-build.log | head -20
  echo "Build failed; see build/screenshots-build.log"
  exit 1
fi

# label|device type|simulator name. Halo uses its own simulators so it never touches ones used for other
# projects (and no other app is in front, which would add a "back to app" link to the status bar).
DEVICES=("iPhone-6.9|iPhone 18 Pro Max|Halo Screenshots iPhone" "iPad-13|iPad Air 13-inch (M4)|Halo Screenshots iPad")

shot() {   # device-udid outdir name args...
  local udid=$1 out=$2 name=$3; shift 3
  xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$udid" "$BUNDLE" "$@" >/dev/null
  sleep 9
  xcrun simctl io "$udid" screenshot "$out/$name.png" >/dev/null 2>&1
  echo "   $name"
}

for entry in "${DEVICES[@]}"; do
  label=${entry%%|*}; rest=${entry#*|}; device=${rest%%|*}; simname=${rest#*|}
  udid=$( { xcrun simctl list devices available | grep -F "$simname (" || true; } | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
  if [[ -z "$udid" ]]; then
    udid=$(xcrun simctl create "$simname" "$device") || { echo "skip $device (can't create simulator)"; continue; }
  fi
  echo "==> $label ($device)"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" >/dev/null
  xcrun simctl status_bar "$udid" override --time "9:41" --batteryState charged --batteryLevel 100 \
    --cellularMode active --cellularBars 4 --wifiBars 3 >/dev/null 2>&1 || true
  xcrun simctl uninstall "$udid" "$BUNDLE" 2>/dev/null || true
  xcrun simctl install "$udid" "$APP"
  out="Docs/AppStore/screenshots/$label"
  mkdir -p "$out"
  common=(-HaloOpenSample YES -HaloOpenFirst YES -HaloHideSidebar YES -player.maximized NO -surround.hintViews 99)
  shot "$udid" "$out" 01-cameras "${common[@]}" -cameraDisplayMode Cameras
  shot "$udid" "$out" 02-360 "${common[@]}" -cameraDisplayMode "360°"
  shot "$udid" "$out" 03-top "${common[@]}" -cameraDisplayMode Top
  shot "$udid" "$out" 04-export "${common[@]}" -cameraDisplayMode Cameras -HaloOpenExport YES
  xcrun simctl terminate "$udid" "$BUNDLE" 2>/dev/null || true
  xcrun simctl uninstall "$udid" "$BUNDLE" 2>/dev/null || true
  xcrun simctl install "$udid" "$APP"
  shot "$udid" "$out" 00-welcome
  xcrun simctl status_bar "$udid" clear >/dev/null 2>&1 || true
  xcrun simctl shutdown "$udid" 2>/dev/null || true
done
echo "==> Done: Docs/AppStore/screenshots"
