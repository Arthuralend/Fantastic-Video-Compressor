#!/usr/bin/env bash
# Builds "Fantastic Video Compressor.app" (no external tools needed: encoding uses AVFoundation / VideoToolbox).
# Requires: Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Fantastic Video Compressor.app"
ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS || { ARCHS=""; swift build -c release; }
BIN="$(swift build -c release $ARCHS --show-bin-path)/FantasticVideoCompressor"

rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FantasticVideoCompressor"

# --- icon ---
ICONSET="build/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Fantastic Video Compressor</string>
  <key>CFBundleDisplayName</key><string>Fantastic Video Compressor</string>
  <key>CFBundleIdentifier</key><string>com.arthuralend.FantasticVideoCompressor</string>
  <key>CFBundleExecutable</key><string>FantasticVideoCompressor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Videos and folders</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array>
      <string>public.mpeg-4</string><string>com.apple.quicktime-movie</string><string>public.folder</string>
    </array>
  </dict></array>
</dict></plist>
PLIST

codesign --force --deep --sign - "$APP" 2>/dev/null || true
echo "Built: $APP"
