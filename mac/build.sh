#!/usr/bin/env bash
# Builds ChessLens for Mac and installs it in /Applications (or ~/Applications if that isn't writable).
#   mac/build.sh          build + install
#   mac/build.sh --open   ... and start it
# The Mac app reuses the iPhone app's chess, notation and link code (mac/Sources/ChessLensMac/Shared links to ios/).
set -euo pipefail
cd "$(dirname "$0")"
MAC=$(pwd)
ROOT=$(cd .. && pwd)
ASSETS=$ROOT/ios/ChessLens/Assets.xcassets

echo "Building…"
swift build -c release --arch arm64 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | grep -v "^\[" | tail -n 30 || true
BIN="$(swift build -c release --arch arm64 --show-bin-path)/ChessLensMac"
[ -x "$BIN" ] || { echo "Build failed"; exit 1; }

# Assembled outside Desktop/Documents: iCloud sync tags files there, which code signing refuses.
APP=${TMPDIR:-/tmp}/chesslens-mac/ChessLens.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/pieces"
cp "$BIN" "$APP/Contents/MacOS/ChessLens"
cp "$ASSETS"/[wb][KQRBNP].imageset/*.svg "$APP/Contents/Resources/pieces/"
cp "$ASSETS/Logo.imageset/Logo.png" "$APP/Contents/Resources/Logo.png"

# App icon: the iPhone icon on a macOS-style rounded square.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
swift "$MAC/tools/make_icon.swift" "$ASSETS/AppIcon.appiconset/AppIcon.png" "$ICONSET/icon_512x512@2x.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}.png" > /dev/null
  [ $s = 512 ] || sips -z $((s * 2)) $((s * 2)) "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

VERSION=$(cd "$ROOT" && git rev-list --count HEAD 2>/dev/null || echo 1)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>org.example.ChessLens.mac</string>
  <key>CFBundleName</key><string>ChessLens</string>
  <key>CFBundleDisplayName</key><string>ChessLens</string>
  <key>CFBundleExecutable</key><string>ChessLens</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.board-games</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocalNetworkUsageDescription</key><string>ChessLens on your iPhone connects to this Mac over your Wi-Fi to show the board and save your games.</string>
  <key>NSBonjourServices</key><array><string>_chesslens._tcp</string></array>
  <key>ChessLensRepo</key><string>$ROOT</string>
</dict>
</plist>
PLIST

xattr -cr "$APP"
# Sign with your Apple Development certificate when there is one: macOS keeps the local-network permission
# across rebuilds only for a stable signature (ad-hoc signing changes every build and silently loses it).
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development[^"]*"' | tr -d '"' || true)
codesign --force --sign "${IDENTITY:--}" "$APP" 2> /tmp/chesslens-codesign.log || { cat /tmp/chesslens-codesign.log; exit 1; }

DEST=/Applications
[ -w "$DEST" ] || { DEST=$HOME/Applications; mkdir -p "$DEST"; }
pkill -x ChessLens 2>/dev/null && sleep 1 || true
rm -rf "$DEST/ChessLens.app"
ditto "$APP" "$DEST/ChessLens.app"
echo "Installed $DEST/ChessLens.app"
[ "${1:-}" = "--open" ] && open "$DEST/ChessLens.app"
exit 0
