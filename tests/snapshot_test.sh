#!/bin/sh
# Tests the launcher's snapshots, in a temporary home folder
set -e
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'chmod -R u+w "$T"; rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
mkdir "$T/home"
L=BeigeBox/Launcher
swiftc -parse-as-library -o "$T/test" tests/snapshot_test.swift $L/Snapshots.swift $L/Model.swift $L/HFS.swift $L/DiskCopy.swift
TEST_HOME="$T/home" CFFIXED_USER_HOME="$T/home" "$T/test"
