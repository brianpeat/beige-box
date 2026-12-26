#!/bin/sh
# Build "Beige Box.app" from the Unix builds of Basilisk II and SheepShaver.
# Usage: BeigeBox/make_app.sh [output-dir]   (run from the repo root, after building
# them in BasiliskII/src/Unix and SheepShaver/src/Unix; see BEIGE_BOX.md)
# Made for this Mac's processor; ARCHS="arm64 x86_64" makes the launcher and tools for both.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build}"
BIN="${BIN:-$ROOT/BasiliskII/src/Unix/BasiliskII}"
PPC_BIN="${PPC_BIN:-$ROOT/SheepShaver/src/Unix/SheepShaver}"
APP="$OUT/Beige Box.app"
[ -x "$PPC_BIN" ] || { echo "Build SheepShaver in SheepShaver/src/Unix first" >&2; exit 1; }
[ -x "$BIN" ] || { echo "Build BasiliskII in BasiliskII/src/Unix first" >&2; exit 1; }
ARCHS="${ARCHS:-$(uname -m)}"
MIN=11.0		# The oldest macOS, as in Info.plist
CFLAGS_ARCH="-mmacosx-version-min=$MIN"
for a in $ARCHS; do CFLAGS_ARCH="$CFLAGS_ARCH -arch $a"; done
# swift_build <output> <sources...>: for each processor, then joined
swift_build() {
  out="$1"; shift
  jobs=
  for a in $ARCHS; do swiftc -O -target "$a-apple-macos$MIN" -o "$out.$a" "$@" & jobs="$jobs $!"; done
  for j in $jobs; do wait "$j"; done
  lipo -create "$out".* -output "$out"
  for a in $ARCHS; do rm "$out.$a"; done
}
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BasiliskII"
cp "$PPC_BIN" "$APP/Contents/MacOS/SheepShaver"
clang -Os -Wall $CFLAGS_ARCH -o "$APP/Contents/MacOS/beigebox" "$ROOT/BeigeBox/Starter/main.c" -framework CoreFoundation
cp "$ROOT/BeigeBox/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/BeigeBox/prefs.template" "$APP/Contents/Resources/prefs.template"
cp "$ROOT/BeigeBox/Icon/Assets.car" "$ROOT/BeigeBox/Icon/AppIcon.icns" "$APP/Contents/Resources/"
# LIBS=<folder from release_libs.sh>: carry the libraries, so the app doesn't need Homebrew's
if [ -n "$LIBS" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  cp "$LIBS/lib/libSDL3.dylib" "$LIBS/lib/libSDL2-2.0.0.dylib" "$APP/Contents/Frameworks/"
  cp -R "$LIBS/licenses" "$APP/Contents/Resources/Licenses"
  cp "$ROOT/BasiliskII/COPYING" "$APP/Contents/Resources/Licenses/Beige Box, Basilisk II and SheepShaver (GPL 2).txt"
fi
# Launcher (machines, settings, disk browser)
SET="$APP/Contents/Resources/Beige Box Launcher.app"
mkdir -p "$SET/Contents/MacOS" "$SET/Contents/Resources/hfsutils"
swift_build "$SET/Contents/MacOS/Beige Box Launcher" "$ROOT"/BeigeBox/Launcher/*.swift
clang++ -std=c++17 -O2 $CFLAGS_ARCH -o "$SET/Contents/Resources/beigebox-image" "$ROOT/BeigeBox/ImageTool/main.cpp"
# Not in MacOS: there, macOS takes it for Beige Box itself and gives it a Dock icon
mkdir -p "$APP/Contents/Helpers"
swift_build "$APP/Contents/Helpers/beigebox-proxy" "$ROOT/BeigeBox/Proxy/main.swift"
cp "$ROOT/BeigeBox/Launcher/Info.plist" "$SET/Contents/Info.plist"
cp "$ROOT/BeigeBox/Icon/Assets.car" "$ROOT/BeigeBox/Icon/AppIcon.icns" "$SET/Contents/Resources/"
# hfsutils (GPL, Robert Leslie) lets the disk browser read and write HFS images
HFSU="${HFSUTILS:-$(brew --prefix hfsutils 2>/dev/null)}"
if [ -x "$HFSU/bin/hmount" ]; then
  for t in hmount humount hls hcopy hdel hmkdir hrmdir hrename hformat hvol; do
    cp "$HFSU/bin/$t" "$SET/Contents/Resources/hfsutils/$t"
    chmod u+w "$SET/Contents/Resources/hfsutils/$t"
  done
  cp "$HFSU/COPYING" "$SET/Contents/Resources/hfsutils/COPYING"
else
  echo "warning: hfsutils not found (brew install hfsutils); the disk browser won't work" >&2
fi
# Sign from the inside out. IDENTITY="Developer ID Application: ..." makes a copy that
# Apple can notarize; without it the signature is only good for running it here.
# Both use the hardened runtime. Without it, macOS asks to use the microphone (and the
# app waits) when sound plays through a device that also has inputs.
sign() {
  if [ -n "$IDENTITY" ]; then codesign --force --options runtime --timestamp -s "$IDENTITY" "$@"
  else codesign --force --options runtime --entitlements "$ROOT/BeigeBox/local.entitlements" -s - "$@"; fi
}
find "$SET/Contents/Resources/hfsutils" -type f -perm -u+x | while read -r f; do sign "$f"; done
sign "$SET/Contents/Resources/beigebox-image"
sign "$APP/Contents/MacOS/BasiliskII"
sign "$APP/Contents/MacOS/SheepShaver"
if [ -n "$LIBS" ]; then for f in "$APP"/Contents/Frameworks/*.dylib; do sign "$f"; done; fi
sign "$APP/Contents/Helpers/beigebox-proxy"
sign "$SET"
sign "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
