#!/bin/bash
# Packages Decanter.app into dist/.
#
#   ./build.sh                                     universal app (Apple silicon and Intel), version 0.1.0
#   VERSION=0.2.0 ./build.sh                       the version Finder and the updater see
#   ARCHS=arm64 ./build.sh                         one architecture only, for a quicker build
#   UPDATE_URL=https://…/update.json ./build.sh    the update feed the app checks (Scripts/publish-update.sh)
set -euo pipefail
cd "$(dirname "$0")"

: "${VERSION:=0.1.0}" "${ARCHS:=arm64 x86_64}" "${UPDATE_URL:=}"
read -r -a ARCH_LIST <<< "$ARCHS"
SWIFT_ARCHS=()
for arch in "${ARCH_LIST[@]}"; do SWIFT_ARCHS+=(--arch "$arch"); done

# Steam's window needs Decanter's winmm stand-in under Wine (see WinePatches/steam-cef-fix).
# Fail packaging instead of shipping a build that opens Steam to a black window.
bash Scripts/build-steam-cef-fix.sh

swift build -c release "${SWIFT_ARCHS[@]}"
BIN_DIR="$(swift build -c release "${SWIFT_ARCHS[@]}" --show-bin-path)"

APP="dist/Decanter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Decanter" "$APP/Contents/MacOS/Decanter"
cp "$BIN_DIR/DecanterSpinner" "$APP/Contents/MacOS/decanter-spinner"
cp Resources/AppIcon.icns Resources/decanter-steam-cef-winmm.dll Resources/wow64cpu-*-rosetta.dll "$APP/Contents/Resources/"

# D3DMetal (Apple, Game Porting Toolkit) built into the app, so friends need no .dmg. It comes from
# your own import and never from this repository: Apple's licence allows sharing it non-commercially
# only, with its licence kept. Set D3DMETAL_DIR=none to build without it.
D3DMETAL_DIR="${D3DMETAL_DIR:-$HOME/Library/Application Support/Decanter/d3dmetal/imported}"
if [ -d "$D3DMETAL_DIR/external/D3DMetal.framework" ]; then
  ditto "$D3DMETAL_DIR" "$APP/Contents/Resources/D3DMetal"
  D3DMETAL_NOTE="with D3DMetal built in"
else
  D3DMETAL_NOTE="without D3DMetal"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Decanter</string>
  <key>CFBundleIdentifier</key><string>io.github.decanter</string>
  <key>CFBundleName</key><string>Decanter</string>
  <key>CFBundleDisplayName</key><string>Decanter</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
  <key>DecanterUpdateURL</key><string>${UPDATE_URL}</string>
</dict>
</plist>
PLIST

# Drop debug info: it records this Mac's folder paths, and the app doesn't need it.
strip -S -x "$APP/Contents/MacOS/Decanter" "$APP/Contents/MacOS/decanter-spinner" 2>/dev/null

# Ad-hoc signature: required for Apple Silicon. Not notarized: open it the first time with right-click ▸ Open.
codesign --force --sign - "$APP/Contents/MacOS/decanter-spinner"
codesign --force --sign - "$APP"
echo "Built $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/Decanter"), $D3DMETAL_NOTE)"
