#!/bin/sh
# Build "Midi Mac.app" from the Unix Basilisk II build.
# Usage: MidiMac/make_app.sh [output-dir]   (run from the repo root, after building
# BasiliskII in BasiliskII/src/Unix)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build}"
BIN="$ROOT/BasiliskII/src/Unix/BasiliskII"
APP="$OUT/Midi Mac.app"
[ -x "$BIN" ] || { echo "Build BasiliskII in BasiliskII/src/Unix first" >&2; exit 1; }
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BasiliskII"
cp "$ROOT/MidiMac/midimac" "$APP/Contents/MacOS/midimac"
cp "$ROOT/MidiMac/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/MidiMac/prefs.template" "$APP/Contents/Resources/prefs.template"
cp "$ROOT/BasiliskII/src/MacOSX/BasiliskII.icns" "$APP/Contents/Resources/BasiliskII.icns"
codesign --force --deep -s - "$APP"
echo "Built $APP"
