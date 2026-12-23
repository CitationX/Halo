#!/bin/zsh
# Generates Apps/iOS/Halo.xcodeproj from Apps/iOS/project.yml, plus the app icon.
# Downloads XcodeGen into build/tools the first time (nothing is installed system-wide).
set -euo pipefail
cd "$(dirname "$0")/.."

XCODEGEN="build/tools/xcodegen/bin/xcodegen"
if [[ ! -x "$XCODEGEN" ]]; then
  echo "==> Downloading XcodeGen into build/tools"
  mkdir -p build/tools
  curl -sSL -o build/tools/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
  unzip -q -o build/tools/xcodegen.zip -d build/tools
fi

echo "==> App icon"
ICONSET="Apps/iOS/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$ICONSET"
cat > Apps/iOS/Assets.xcassets/Contents.json <<'JSON'
{ "info" : { "author" : "xcode", "version" : 1 } }
JSON
cat > "$ICONSET/Contents.json" <<'JSON'
{
  "images" : [ { "filename" : "AppIcon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
swift Scripts/make-icon.swift "$ICONSET/AppIcon-1024.png" --full-bleed >/dev/null
mkdir -p Apps/iOS/Assets.xcassets/AccentColor.colorset
cat > Apps/iOS/Assets.xcassets/AccentColor.colorset/Contents.json <<'JSON'
{
  "colors" : [ { "idiom" : "universal", "color" : { "color-space" : "srgb",
    "components" : { "red" : "0.961", "green" : "0.651", "blue" : "0.137", "alpha" : "1.000" } } } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON

echo "==> Xcode project"
"$XCODEGEN" generate --spec Apps/iOS/project.yml --quiet
echo "==> Done: open Apps/iOS/Halo.xcodeproj"
