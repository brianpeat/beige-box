#!/bin/sh
# Build "Beige Box.app" from the Unix Basilisk II build.
# Usage: BeigeBox/make_app.sh [output-dir]   (run from the repo root, after building
# BasiliskII in BasiliskII/src/Unix)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build}"
BIN="$ROOT/BasiliskII/src/Unix/BasiliskII"
APP="$OUT/Beige Box.app"
[ -x "$BIN" ] || { echo "Build BasiliskII in BasiliskII/src/Unix first" >&2; exit 1; }
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BasiliskII"
cp "$ROOT/BeigeBox/beigebox" "$APP/Contents/MacOS/beigebox"
cp "$ROOT/BeigeBox/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/BeigeBox/prefs.template" "$APP/Contents/Resources/prefs.template"
cp "$ROOT/BasiliskII/src/MacOSX/BasiliskII.icns" "$APP/Contents/Resources/BasiliskII.icns"
# Launcher (machines, settings, disk browser)
SET="$APP/Contents/Resources/Beige Box Launcher.app"
mkdir -p "$SET/Contents/MacOS" "$SET/Contents/Resources/hfsutils"
swiftc -O -o "$SET/Contents/MacOS/Beige Box Launcher" "$ROOT"/BeigeBox/Launcher/*.swift
clang++ -std=c++17 -O2 -o "$SET/Contents/Resources/beigebox-image" "$ROOT/BeigeBox/ImageTool/main.cpp"
codesign --force -s - "$SET/Contents/Resources/beigebox-image"
swiftc -O -o "$APP/Contents/MacOS/beigebox-proxy" "$ROOT/BeigeBox/Proxy/main.swift"
cp "$ROOT/BeigeBox/Launcher/Info.plist" "$SET/Contents/Info.plist"
cp "$ROOT/BasiliskII/src/MacOSX/BasiliskII.icns" "$SET/Contents/Resources/BasiliskII.icns"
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
find "$SET/Contents/Resources/hfsutils" -type f -perm -u+x -exec codesign --force -s - {} \;
codesign --force -s - "$SET"
codesign --force -s - "$APP"
echo "Built $APP"
