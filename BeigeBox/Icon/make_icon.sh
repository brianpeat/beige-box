#!/bin/sh
# Make Assets.car (macOS 26 and later) and AppIcon.icns (older) from the drawings here.
# Needs Xcode 26 or later; the results are kept in the repository, so building the app doesn't.
set -e
cd "$(dirname "$0")"
WORK="$(mktemp -d /tmp/beigebox-icon.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/car"
xcrun actool AppIcon.icon --compile "$WORK/car" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 11.0 --output-partial-info-plist "$WORK/icon.plist" --errors --warnings
swiftc -O -o "$WORK/draw_icns" draw_icns.swift
"$WORK/draw_icns" AppIcon.icon/Assets/Computer.svg Computer-small.svg "$WORK/AppIcon.iconset"
iconutil -c icns -o AppIcon.icns "$WORK/AppIcon.iconset"
cp "$WORK/car/Assets.car" .
ls -l Assets.car AppIcon.icns
