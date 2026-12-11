#!/bin/bash
# Builds Resources/wow64cpu-<Wine version>-rosetta.dll: Wine's wow64cpu.dll (the part that switches
# 32-bit Windows programs into 64-bit code) with WinePatches/wow64cpu-rosetta2-workaround.patch,
# which stops 32-bit games crashing under Rosetta 2.
#
#   Scripts/build-wow64cpu.sh                      for the Wine version Decanter installs
#   WINE_VERSION=11.18 Scripts/build-wow64cpu.sh
#
# Takes about 10 minutes and 2 GB in .build/wow64cpu. It downloads the Wine source, llvm-mingw
# (a compiler for Windows programs) and GNU Bison 3 (Wine needs a newer one than macOS has), then
# compiles only the one DLL.
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT="$PWD"

WINE_VERSION="${WINE_VERSION:-11.18}"
LLVM_MINGW="${LLVM_MINGW:-20261020}"
BISON="${BISON:-3.8.2}"
WORK="${WORK:-$PROJECT/.build/wow64cpu}"

fetch() {  # fetch <url>: downloads and unpacks a .tar.xz into the current folder
  curl -fL "$1" -o download.tar.xz
  tar -xJf download.tar.xz
  rm download.tar.xz
}

mkdir -p "$WORK"
cd "$WORK"
COMPILER="$WORK/llvm-mingw-$LLVM_MINGW-ucrt-macos-universal"
[ -d "$COMPILER" ] || fetch "https://github.com/mstorsjo/llvm-mingw/releases/download/$LLVM_MINGW/llvm-mingw-$LLVM_MINGW-ucrt-macos-universal.tar.xz"
if [ ! -x "$WORK/bison/bin/bison" ]; then
  fetch "https://ftp.gnu.org/gnu/bison/bison-$BISON.tar.xz"
  (cd "bison-$BISON" && ./configure --prefix="$WORK/bison" --disable-nls && make -j8 install) > bison.log
fi

SOURCE="$WORK/wine-$WINE_VERSION"
rm -rf "$SOURCE" "$WORK/build"
fetch "https://dl.winehq.org/wine/source/${WINE_VERSION%%.*}.x/wine-$WINE_VERSION.tar.xz"
patch -d "$SOURCE" -p1 < "$PROJECT/WinePatches/wow64cpu-rosetta2-workaround.patch"

# Only the Windows side of one DLL is needed, so every optional library is switched off.
OPTIONAL="x freetype gnutls gstreamer sdl vulkan opencl pcap usb cups sane capi krb5 netapi gphoto
          pulse alsa oss udev dbus inotify unwind ffmpeg"
WITHOUT=()
for library in $OPTIONAL; do WITHOUT+=("--without-$library"); done
mkdir "$WORK/build"
cd "$WORK/build"
PATH="$WORK/bison/bin:$COMPILER/bin:$PATH" "$SOURCE/configure" --enable-archs=i386,x86_64 --disable-tests "${WITHOUT[@]}" > configure.log
PATH="$WORK/bison/bin:$COMPILER/bin:$PATH" make -j8 dlls/wow64cpu/x86_64-windows/wow64cpu.dll > make.log

DLL="$PROJECT/Resources/wow64cpu-$WINE_VERSION-rosetta.dll"
"$COMPILER/bin/llvm-strip" -o "$DLL" dlls/wow64cpu/x86_64-windows/wow64cpu.dll
echo "Built $DLL"
shasum -a 256 "$DLL"
