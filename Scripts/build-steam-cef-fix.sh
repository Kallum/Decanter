#!/bin/bash
# Builds Resources/decanter-steam-cef-winmm.dll, the winmm stand-in that fixes Steam's black window
# (see WinePatches/steam-cef-fix/winmm-proxy.c). Uses MinGW-w64 or Zig, whichever is available:
#   MINGW_CC=x86_64-w64-mingw32-gcc   (default when installed; brew install mingw-w64)
#   ZIG=/path/to/zig                  (or `zig` on PATH)
# Without either, the committed DLL is kept.
set -euo pipefail
cd "$(dirname "$0")/.."

src=WinePatches/steam-cef-fix
out=Resources/decanter-steam-cef-winmm.dll
mingw="${MINGW_CC:-x86_64-w64-mingw32-gcc}"
zig="${ZIG:-zig}"

if command -v "$mingw" >/dev/null 2>&1; then
  build=("$mingw" -shared -O2 -s)
elif command -v "$zig" >/dev/null 2>&1; then
  build=("$zig" cc -target x86_64-windows-gnu -shared -O2 -s)
else
  if [ -f "$out" ] && strings "$out" | grep -q -E "DECANTER_STEAM_CEF_FIX_V1"; then
    echo "Using the committed Steam window fix (install MinGW-w64 or Zig to rebuild it)."
    exit 0
  fi
  echo "Building Steam's window fix needs MinGW-w64 (brew install mingw-w64) or Zig." >&2
  exit 1
fi

# Build in a scratch folder: the compilers also write import libraries we don't ship.
work="$(mktemp -d "${TMPDIR:-/tmp}/decanter-cef-fix.XXXXXX")"
trap 'rm -rf "$work"' EXIT
(cd "$work" && "${build[@]}" -o winmm.dll "$OLDPWD/$src/winmm-proxy.c" "$OLDPWD/$src/winmm.def" -luser32)
mkdir -p Resources
cp "$work/winmm.dll" "$out"
echo "Built $out"
