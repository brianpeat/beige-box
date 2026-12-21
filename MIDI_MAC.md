# Midi Mac

Midi Mac is a fork of [Basilisk II](https://github.com/kanjitalk755/macemu) for macOS
that turns the emulated Mac's **modem and printer ports into MIDI ports** on your
modern Mac. Classic Mac MIDI software (sequencers, notation programs, librarians)
can then play and record through any CoreMIDI app or hardware: a DAW, a soft
synth, a USB MIDI interface, or a keyboard.

When Midi Mac runs, these ports show up in Audio MIDI Setup and in every MIDI app:

- **Midi Mac Modem Port** (in and out)
- **Midi Mac Printer Port** (in and out)

It was inspired by Midi vMac, a Mini vMac build that did the same for a Mac Plus.
Basilisk II emulates 68040 Macs, so Midi Mac runs System 7.5 to Mac OS 8.1 at
any screen size.

## What works

Tested on an Apple Silicon Mac running macOS 26, with a Quadra 650 ROM:

| | Status |
|---|---|
| Deluxe Music Construction Set 2.5, MIDI out | Works |
| Deluxe Music Construction Set 2.5, MIDI in | Works |
| System 7.6.1 (stock install) | Works |
| System 7.5.x | Works |
| Shared folder with the host (`extfs`) | Works on System 7.6 and later (needs File System Manager 1.2) |
| Apps that use the Serial Driver instead of the chip | Bridged too (not widely tested) |
| OMS, MIDI Manager, FreeMIDI | Not tested yet |
| Mac OS 8.x | Not tested yet |

### How it works

Most classic MIDI software skips the Mac's serial driver and programs the
Zilog Z8530 serial chip (SCC) directly, so Midi Mac emulates that chip
(`BasiliskII/src/scc.cpp`). Bytes are paced at real MIDI speed (31,250 baud, 320
microseconds a byte); some programs hang if the chip reports a byte as sent
instantly. The chip connects to a CoreMIDI bridge
(`BasiliskII/src/MacOSX/midi_coremidi.cpp`) that turns the raw byte stream into
MIDI packets: running status, real-time messages and SysEx are handled.

### Known limits

- **Keep memory under 16 MB for older programs.** Many 1980s Mac programs (Deluxe
  Music among them) are not "32-bit clean": they throw away the top byte of every
  memory address. With 16 MB or more they crash or freeze. The default is 14 MB,
  the most that leaves room for the ROM below the 16 MB line.
- **MIDI interface clock.** Programs that ask for the interface clock speed can be
  left at 1 MHz; Midi Mac always runs at MIDI speed.
- **The printer port is MIDI only.** Printing is not supported yet.
- No JIT on Apple Silicon, so the emulated CPU runs in the interpreter. It is still
  fast enough for MIDI work.

## What you need

Midi Mac does not include any Apple software. You need:

- A **Mac ROM file**. A Quadra 650 (or other 68040 Mac) ROM is recommended.
- A **startup disk image** with System 7.5 to 7.6.1 (or Mac OS 8.1) installed.

Both are copyrighted by Apple; use ones you own.

## Building

Install the dependencies with Homebrew:

```
brew install sdl2 mpfr gmp autoconf automake
```

Then build Basilisk II and package the app:

```
cd BasiliskII/src/Unix
./autogen.sh
make
cd ../../..
MidiMac/make_app.sh
```

This writes `build/Midi Mac.app`, with the Settings panel (`MidiMac/Settings/main.swift`,
built with `swiftc`) inside it. The app links against the Homebrew libraries,
so it runs on Macs that have them installed.

## Using it

Open `Midi Mac.app`. On first run it opens **Midi Mac Settings**: choose your ROM
file, add your startup disk image, and click **Save and Start**.

To change settings later, choose **Midi Mac > Settings…** (Command-comma) while
Midi Mac is running. Changes take effect the next time Midi Mac starts. You can
also open the panel without starting the emulator:

```
"Midi Mac.app/Contents/MacOS/midimac" --settings
```

The Settings panel covers the ROM, disk images (in startup order, each optionally
read-only), the shared folder, memory, screen size and colors, the modem and
printer ports (MIDI or off, with optional port names) and network access.

Settings are stored in `~/Library/Application Support/Midi Mac/prefs`, along with
a `Shared` folder. Anything you put in the shared folder appears on the old Mac as
a disk called **Shared**.

In your MIDI software, choose the modem or printer port. In your modern MIDI apps,
connect to **Midi Mac Modem Port** or **Midi Mac Printer Port**.

### Editing `prefs` by hand

The Settings panel keeps any lines it does not manage, so you can add other
Basilisk II settings by hand.

| Line | Meaning |
|---|---|
| `seriala midi` | Modem port is a MIDI port named "Midi Mac Modem Port" |
| `serialb midi` | Printer port is a MIDI port named "Midi Mac Printer Port" |
| `seriala midi:My Name` | Same, with a port name of your choice |
| `sccemul false` | Turn off serial chip emulation (driver-only bridging) |
| `ramsize 14680064` | 14 MB, the most that is safe for older programs |

The rest of the file uses Basilisk II's usual settings; see `BasiliskII/README`.

## Tests

The MIDI bridge has its own test program:

```
clang++ -std=c++17 -IBasiliskII/src/MacOSX tests/midi_bridge_test.cpp \
  BasiliskII/src/MacOSX/midi_coremidi.cpp -framework CoreMIDI \
  -framework CoreFoundation -o /tmp/midi_bridge_test && /tmp/midi_bridge_test
```

## License

GPL v2, like Basilisk II.
