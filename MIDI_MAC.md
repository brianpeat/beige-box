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
| Shared folder with the host (`extfs`) | Works on System 7.6 and later (needs File System Manager 1.2); open windows update on their own |
| Mounting disk images while running | Works (raw HFS images, partitioned images, .iso/.cdr/.toast, modern .dmg) |
| Drag and drop from the host | Works |
| Screen sizes in the Monitors control panel | 512×384 up to the size of your display |
| Web proxy for old browsers | Works with iCab 2.9.9 (68k) on System 7.6.1 |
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

To change settings later, choose **Midi Mac > Settings…** (Command-comma) or click
the gear in the window's title bar while Midi Mac is running. Changes take effect the next time Midi Mac starts. You can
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

### The title bar and the Disks menu

The emulator window has three buttons at the right of its title bar, also in the
**Disks** menu:

- **Mount Disk Image** (disk with a plus): mounts images on the old Mac's desktop
  while it runs, without adding them to Settings. Up to four at a time. CD images
  (.iso, .cdr, .toast) mount read-only. Modern .dmg images are converted to a plain
  copy in `~/Library/Application Support/Midi Mac/Converted` first. To remove an
  image, drag it to the Trash or choose **Put Away** on the old Mac.
- **Open Shared Folder** (folder): shows the shared folder in the Finder.
- **Settings** (gear).

Disk Copy images (.img, .image, .smi) are not mounted directly: copy them to the
Shared disk and open them with Disk Copy on the old Mac.

### Drag and drop

Drop a disk image on the window to mount it. Drop any other file or folder to copy
it to the Shared disk, keeping its resource fork, type and creator. Hold Option
while dropping to copy a disk image instead of mounting it. Files added to the
shared folder on the host show up in open windows on the old Mac within a few
seconds.

### Web proxy for old browsers

Old browsers can't open today's secure sites, and choke on modern pages. Midi Mac
runs a small proxy (`MidiMac/Proxy/main.swift`) while the emulator runs: it
fetches pages securely with your Mac's networking, strips scripts, style sheets
and modern markup, converts text to Latin-1 and images to plain JPEGs, and turns
`https://` links into `http://` so they come back through the proxy. Downloads
pass through unchanged.

In the old Mac's browser, set the HTTP proxy to **10.0.2.2**, port **8765**, or
use the automatic proxy configuration script **http://10.0.2.2:8765/proxy.pac**.
Then open **http://midimac/** for a start page with search and classic Mac sites.

For iCab 2.9.9: Edit › Preferences › Network › Identity / Proxies, choose
**Automatic proxy configuration** and enter the script address above. The first
time it loads a page, iCab asks to go online: click OK.
Type addresses with `http://`, even for secure sites. Pages that need JavaScript
to show anything won't work.

The browser must be a 68k one. iCab 2.9.9 for 68k is still offered by its
developer at [icab.de](https://www.icab.de/dl.php) ("iCab Pre2.99b English
68k.sit"); Netscape Communicator 4.08 for 68k should also work. Cyberdog,
on the 7.6.1 CD, needs a PowerPC Mac. The old Mac's TCP/IP control panel should
be set to Ethernet, Using DHCP Server. Turn the proxy off in Settings with **Web
proxy for old browsers**. Its HTML rules and character table follow
[Macproxy Classic](https://github.com/rdmark/macproxy_classic) (BSD license).

### Screen sizes

The Monitors control panel (Options…) lists every standard size up to your
display's size, so you can switch without restarting. The size in Settings is the
one used at startup.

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
