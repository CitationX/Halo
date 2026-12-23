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

echo "==> Signing team"
LOCAL_XCCONFIG="Apps/iOS/Local.xcconfig"
if [[ ! -f "$LOCAL_XCCONFIG" ]]; then
  # Keep a team already chosen in Xcode, if the project exists.
  TEAM=$(grep -m1 -o 'DEVELOPMENT_TEAM = [A-Z0-9]*' Apps/iOS/Halo.xcodeproj/project.pbxproj 2>/dev/null | awk '{print $3}' || true)
  {
    echo "// Local settings, not in git. Set your Apple developer team here (Xcode > Signing & Capabilities shows it)."
    echo "DEVELOPMENT_TEAM = ${TEAM}"
  } > "$LOCAL_XCCONFIG"
fi
grep -q 'DEVELOPMENT_TEAM = [A-Z0-9]' "$LOCAL_XCCONFIG" || echo "    (no team yet: pick one in Xcode under Signing & Capabilities, or set it in $LOCAL_XCCONFIG)"

echo "==> Xcode project"
"$XCODEGEN" generate --spec Apps/iOS/project.yml --quiet
echo "==> Done: open Apps/iOS/Halo.xcodeproj"
