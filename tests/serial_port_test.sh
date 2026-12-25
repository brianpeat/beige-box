#!/bin/sh
# Build and run serial_port_test.cpp with the emulator's own objects (run make in
# BasiliskII/src/Unix first)
set -e
cd "$(dirname "$0")/../BasiliskII/src/Unix"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
clang++ -std=c++17 -w -DHAVE_CONFIG_H -DDIRECT_ADDRESSING -D_REENTRANT -I. -I../include -I../CrossPlatform \
	-I../uae_cpu -I../MacOSX ../../../tests/serial_port_test.cpp \
	obj/serial_unix.o obj/serial_link.o obj/keyspan_usb.o obj/midi_monitor.o obj/scc.o obj/via.o obj/midi_coremidi.o obj/sshpty.o obj/strlcpy.o \
	-framework CoreMIDI -framework CoreFoundation -framework IOKit -o "$out/test"
"$out/test"
