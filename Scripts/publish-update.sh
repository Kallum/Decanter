#!/bin/bash
# Prepares an update of Decanter for the people you share it with. Writes dist/update/:
#   Decanter-<version>.zip   the app (from dist/Decanter.app, so build it first)
#   D3DMetal-<version>.zip   optional: a D3DMetal setup you exported from Decanter
#   update.json              what Decanter reads to find updates
#
# 1. Build with a new version and your update link:
#      VERSION=0.2.0 UPDATE_URL=https://…/update.json ./build.sh
# 2. Run this, saying where the zips will be downloadable from, either a folder on a web server:
#      BASE_URL=https://example.com/decanter Scripts/publish-update.sh
#    or each file's own link (Dropbox: upload the zip first, then copy its link):
#      APP_URL=https://www.dropbox.com/…/Decanter-0.2.0.zip?dl=0 Scripts/publish-update.sh
#    Add a D3DMetal/engine update with D3DMETAL_SETUP=path/to/exported.zip (and D3DMETAL_URL=… if
#    not using BASE_URL), and release notes with NOTES="…".
# 3. Upload update.json in place of the old one, keeping the same link.
#
# D3DMetal is Apple software: share it free only (non-commercially), never for money.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/Decanter.app"
OUT="dist/update"
[ -d "$APP" ] || { echo "Build Decanter first: VERSION=… UPDATE_URL=… ./build.sh" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
FEED="$(/usr/libexec/PlistBuddy -c 'Print :DecanterUpdateURL' "$APP/Contents/Info.plist" 2>/dev/null || true)"
mkdir -p "$OUT"

url_for() {   # url_for <explicit url> <file name>
  if [ -n "$1" ]; then echo "$1"
  elif [ -n "${BASE_URL:-}" ]; then echo "${BASE_URL%/}/$2"
  else echo "Set BASE_URL, or APP_URL / D3DMETAL_URL, to where the zips will be downloadable." >&2; exit 1
  fi
}
json_string() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }

APP_ZIP="Decanter-$VERSION.zip"
# Made once per version, so re-running with the uploaded file's link keeps the same checksum.
[ -f "$OUT/$APP_ZIP" ] || ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$APP_ZIP"
APP_SHA="$(shasum -a 256 "$OUT/$APP_ZIP" | cut -d' ' -f1)"
ENTRIES="\"decanter\": {\"version\": $(json_string "$VERSION"), \"url\": $(json_string "$(url_for "${APP_URL:-}" "$APP_ZIP")"), \"sha256\": \"$APP_SHA\"}"

if [ -n "${D3DMETAL_SETUP:-}" ]; then
  MANIFEST="$(unzip -p "$D3DMETAL_SETUP" "Decanter D3DMetal Setup/decanter-d3dmetal.json")" \
    || { echo "$D3DMETAL_SETUP isn't a D3DMetal setup exported by Decanter." >&2; exit 1; }
  D3D_VERSION="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("d3dmetalVersion") or "unknown")' "$MANIFEST")"
  ENGINE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["engineVersion"])' "$MANIFEST")"
  D3D_ZIP="D3DMetal-$D3D_VERSION-engine-$ENGINE.zip"
  [ -f "$OUT/$D3D_ZIP" ] || cp "$D3DMETAL_SETUP" "$OUT/$D3D_ZIP"
  D3D_SHA="$(shasum -a 256 "$OUT/$D3D_ZIP" | cut -d' ' -f1)"
  ENTRIES="$ENTRIES, \"d3dmetal\": {\"version\": $(json_string "$D3D_VERSION"), \"engine\": $(json_string "$ENGINE"), \"url\": $(json_string "$(url_for "${D3DMETAL_URL:-}" "$D3D_ZIP")"), \"sha256\": \"$D3D_SHA\"}"
fi
[ -n "${NOTES:-}" ] && ENTRIES="$ENTRIES, \"notes\": $(json_string "$NOTES")"

echo "{$ENTRIES}" | python3 -m json.tool > "$OUT/update.json"
echo "Wrote $OUT/:"; ls -lh "$OUT"
cat "$OUT/update.json"
[ -n "$FEED" ] && echo "This build checks: $FEED" || echo "Note: this build has no UPDATE_URL; friends must paste the link in Decanter ▸ Check for Updates…"
