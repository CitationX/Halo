#!/bin/zsh
# Builds a release copy of the app and wraps it in build/Gear Guard Viewer.app.
# Usage: Scripts/package-app.sh
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Halo"
EXEC="HaloMac"
BUNDLE_ID="app.haloviewer.mac"
VERSION="0.1.0"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
OUT="build/${APP_NAME}.app"

echo "==> Building release binary"
swift build -c release --product "$EXEC"
BIN="$(swift build -c release --show-bin-path)/$EXEC"

echo "==> Creating app bundle"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/$EXEC"
# Swift package resources (the sample videos) live in Halo_*.bundle next to the binary.
for b in "$(dirname "$BIN")"/Halo_*.bundle(N); do
  cp -R "$b" "$OUT/Contents/Resources/"
done

echo "==> Making icon"
ICON_WORK="build/icon-work"
rm -rf "$ICON_WORK"
mkdir -p "$ICON_WORK/AppIcon.iconset"
swift Scripts/make-icon.swift "$ICON_WORK/AppIcon-1024.png" >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_WORK/AppIcon-1024.png" --out "$ICON_WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$ICON_WORK/AppIcon-1024.png" --out "$ICON_WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_WORK/AppIcon.iconset" -o "$OUT/Contents/Resources/AppIcon.icns"
rm -rf "$ICON_WORK"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleExecutable</key><string>${EXEC}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key>
  <string>Halo is an independent app and is not affiliated with or endorsed by Rivian.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>com.onbitapps.halo.calibration</string>
    <key>UTTypeDescription</key><string>Halo Calibration</string>
    <key>UTTypeConformsTo</key><array><string>public.json</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>halocal</string></array></dict>
  </dict></array>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Halo Calibration</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>com.onbitapps.halo.calibration</string></array>
  </dict></array>
  <key>NSRemovableVolumesUsageDescription</key>
  <string>Halo reads the video files on your Rivian drive. Nothing leaves this Mac.</string>
  <key>NSDesktopFolderUsageDescription</key>
  <string>Halo reads Rivian video you copied to your Desktop. Nothing leaves this Mac.</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>Halo reads Rivian video you copied to Documents. Nothing leaves this Mac.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Halo reads Rivian video you copied to Downloads. Nothing leaves this Mac.</string>
</dict>
</plist>
PLIST

echo "==> Signing (ad hoc, for this Mac)"
codesign --force --deep --sign - --timestamp=none "$OUT"
codesign --verify --verbose=1 "$OUT"

echo "==> Done: $OUT"
