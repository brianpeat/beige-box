# Beige Box

Beige Box is a classic Mac for your modern Mac, with real MIDI. It's a modified
version of [Basilisk II](https://github.com/kanjitalk755/macemu) for macOS, with:

- a launcher for several machines, each with its own settings
- a disk browser for old disk images, even when no machine is running
- a web proxy so old browsers can open today's sites
- drag and drop, a shared folder, and a screen that follows the window's size
- **modem and printer ports that are MIDI ports** on your modern Mac

Classic Mac MIDI software (sequencers, notation programs, librarians) can play and
record through any CoreMIDI app or hardware: a DAW, a soft synth, a USB MIDI
interface, or a keyboard. When Beige Box runs, these ports show up in Audio MIDI
Setup and in every MIDI app:

- **Midi Mac Modem Port** (in and out)
- **Midi Mac Printer Port** (in and out)

Beige Box was called Midi Mac until December 2026. The ports keep that name so
MIDI apps that are already set up stay connected. The first time Beige Box runs,
it moves your machines and settings from the old Midi Mac folder to its own.

It was inspired by Midi vMac, a Mini vMac build that did the same for a Mac Plus.
Basilisk II emulates 68040 Macs, which run System 7.5 to Mac OS 8.1 at any screen
size. With a Power Mac's ROM, Beige Box uses SheepShaver, from the same project, for a
Power Mac that runs System 7.6 to Mac OS 9.0.4.

## What works

Tested on an Apple Silicon Mac running macOS 26, with a Quadra 650 ROM (for Power Macs,
see *Power Macs*):

| | Status |
|---|---|
| Deluxe Music Construction Set 2.5, MIDI out | Works |
| Deluxe Music Construction Set 2.5, MIDI in | Works |
| System 7.6.1 (stock install) | Works |
| System 7.5.x | Works |
| Shared folder with the host (`extfs`) | Works on System 7.6 and later (needs File System Manager 1.2); open windows update on their own |
| Mounting disk images while running | Works (raw HFS images, partitioned images, .iso/.cdr/.toast, Disk Copy .img and .dc42, ShrinkWrap .img, modern .dmg, 400K MFS disks from 1984-86; not .moof or .a2r); up to eight at a time |
| Drag and drop from the host | Works |
| Screen sizes in the Monitors control panel | 512×384 up to the size of your display |
| Resizing the window resizes the old Mac's screen | Works (tested wider and narrower in the Finder) |
| Coherence: the old Mac's windows on your desktop | Works in the Finder, SimpleText and Deluxe Music; experimental |
| Web proxy for old browsers | Works with iCab 2.9.9 (68k) on System 7.6.1 |
| Launcher with several machines | Works |
| Disk browser (HFS images on the host) | Works; read-only copy while a running Mac uses the disk |
| Printing to a PDF or a printer on the host | PDFs work from SimpleText and Deluxe Music on System 7.6.1; not yet tried on a real printer |
| Apps that use the Serial Driver instead of the chip | Bridged too (not widely tested) |
| Real serial devices through a USB serial adapter | Deluxe Music plays an Alesis QSR through an FTDI adapter; input from a synth not yet tried |
| MIDI Manager 2.0.2 | PatchBay and EZVision open with it; put Apple's MIDI Driver loose in the System Folder, not in Extensions |
| OMS, FreeMIDI | Not tested yet |
| Mac OS 8.x | Not tested yet |

### How it works

Most classic MIDI software skips the Mac's serial driver and programs the
Zilog Z8530 serial chip (SCC) directly, so Beige Box emulates that chip
(`BasiliskII/src/scc.cpp`). Bytes are paced at real MIDI speed (31,250 baud, 320
microseconds a byte); some programs hang if the chip reports a byte as sent
instantly. The chip connects to a CoreMIDI bridge
(`BasiliskII/src/MacOSX/midi_coremidi.cpp`) that turns the raw byte stream into
MIDI packets: running status, real-time messages and SysEx are handled.

Music programs also need a steady clock. Deluxe Music uses timer 1 of the Mac's VIA
chip, which Basilisk II doesn't have, so its playback stopped at the first note. Beige
Box emulates that timer (`BasiliskII/src/via.cpp`).

A port can use a USB serial adapter instead (`BasiliskII/src/Unix/serial_link.cpp`; `keyspan_usb.cpp` drives the Keyspan USA-28XG).
Both the chip and the Serial Driver work with it, at the speed and format the Mac
program sets, including MIDI's 31,250 baud.

### Known limits

- **Older programs and more than 16 MB.** Many 1980s Mac programs (Deluxe Music
  among them) are not "32-bit clean": they throw away the top byte of every memory
  address, and freeze when their memory is above 16 MB. On a Mac with more memory
  Beige Box recognizes them by a flag in the program and opens them below that line
  (`BasiliskII/src/low_launch.cpp`); the others use the rest. Tested with Deluxe Music
  2.5, alone and next to iCab, at 32 and 64 MB. A program that wrongly says that it's
  32-bit clean still needs a Mac with 14 MB. Turn it off in Settings with **Keep older
  programs below 16 MB**.
- **MIDI interface clock.** Programs that ask for the interface clock speed can be
  left at 1 MHz; Beige Box always runs at MIDI speed.
- **Printing** needs a printer driver in the old Mac that saves files; see *Printing*.
  Drivers for printers on the modem or printer port don't reach the host's printers.
- **USB serial adapters.** LocalTalk needs speeds and a signal that these adapters can't
  make, so AppleTalk over the ports doesn't work. The chip doesn't report the handshake
  lines to programs that read them directly; the Serial Driver does.
- No JIT on Apple Silicon, so the emulated CPU runs in the interpreter. It is still
  fast enough for MIDI work.

## What you need

Beige Box does not include any Apple software. You need:

- A **Mac ROM file**. A Quadra 650 (or other 68040 Mac) ROM is recommended; for a Power
  Mac, one of those in *Power Macs*.
- A **startup disk image** with System 7.5 to 7.6.1 (or Mac OS 8.1) installed. A Power
  Mac needs System 7.6 to Mac OS 9.0.4.

Both are copyrighted by Apple; use ones you own.

## Building

Install the dependencies with Homebrew:

```
brew install sdl2 mpfr gmp autoconf automake
```

Then build Basilisk II and SheepShaver, and package the app:

```
cd BasiliskII/src/Unix
./autogen.sh
make
cd ../../../SheepShaver/src/Unix
./autogen.sh --enable-sdl-video --enable-sdl-audio --without-gtk --without-esd
make
cd ../../..
BeigeBox/make_app.sh
```

This writes `build/Beige Box.app`, with the launcher (`BeigeBox/Launcher/*.swift`,
built with `swiftc`) inside it. The app links against the Homebrew libraries,
so it runs on Macs that have them installed. The disk browser needs hfsutils
(`brew install hfsutils`); `make_app.sh` copies its tools into the app.

To make an app that runs on any Mac with macOS 11 or later, Apple Silicon or Intel, with the libraries
inside it:

```
sh BeigeBox/release_libs.sh <folder with the source archives> <libraries folder>
sh BeigeBox/release_app.sh <libraries folder> <output folder>
```

The first script lists the archives it needs and checks them.

The icon is in `BeigeBox/Icon`. After changing its drawings, run `BeigeBox/Icon/make_icon.sh`
(needs Xcode 26 or later).

## Using it

Open `Beige Box.app`. It opens the **launcher**: a window with an icon for each
of your machines. A machine is a set of settings: a ROM, disks, memory, screen,
ports and so on. From the launcher you can:

- Start a machine with the **play button** on its card (or double-click the card, or
  press Return). Several can run at once, each in its own window. While it's running,
  the button brings its window to the front.
- Change its settings, including its name, with the **gear** on its card.
- **New Machine** (the tile with the plus, or File > New Machine). An assistant asks for
  a ROM, a startup disk (one with a system on it, or an installer CD image and the size of a
  new hard disk) and a name, then starts the Mac. It opens by itself the first time you use
  Beige Box. **Set Up by Hand…** goes to the settings instead. New hard disks go in
  `~/Library/Application Support/Beige Box/Disks`.
- **Browse Disks**: open the selected machine's disks, any other disk image, or
  make a new blank disk image, in the disk browser (below).
- Right-click a machine to take or go back to snapshots (below), duplicate it, delete it
  (its settings and snapshots go to the Trash; its disk images aren't touched), show it in
  the Finder, or make it start automatically.

**When Beige Box opens** (bottom left) picks between showing the launcher and
starting one machine straight away. Hold Option while opening Beige Box to get the
launcher anyway. While a machine is running, choose **Disks > Show Beige Box
Launcher** to get back to it.

While a machine is running, the launcher has no Dock icon or menu bar of its own, so the Dock
shows one icon for each running Mac. Its window stays open.

To change a running machine's settings, choose **Beige Box > Settings…**
(Command-comma) or click the gear in its title bar. Changes take effect the next
time it starts.

The settings have three tabs:

- **Machine:** the name, disks (each with the name its drive has on the old Mac),
  a CD drive, the shared folder, memory, screen and colors, sound output and delay,
  scroll wheel, and swapping the Option and Command keys. The first disk in the list
  that has a System Folder is the one that starts the Mac.
- **ROM:** a menu of the ROMs you have, with which Macs each was made for, its
  processor, and whether it works here. Below that, what you can change: the
  processor (68020, 68030 or 68040), the FPU, and the model the old Mac says it is.
  There's no speed setting: it runs as fast as your Mac can go.
- **Communication:** the modem and printer ports (MIDI or off, with optional port
  names), internet access, the web proxy, and port forwarding, which lets other
  computers reach a server on the old Mac.

**ROMs** go in `~/Library/Application Support/Beige Box/ROMs` (**Open ROMs Folder**
in the ROM tab); everything there shows up in the menu. **Add ROM…** copies a ROM
there, or uses it where it is. Beige Box can use 512 KB and 1 MB ROMs from the Mac
IIci to the 68040 Macs, and some 4 MB ones of Power Macs (see *Power Macs*). Older
ROMs, and those of the Quadra AV models, are listed but won't start. The recommended
one is the Quadra 650's (checksum F1ACAD13), the only 68K one tested.

**Preferences…** (bottom right of the launcher) holds what applies to every machine:
for now, which sound output they play through. A machine can have its own choice in
its settings. If the chosen output isn't connected, sound goes to your Mac's.

Machines are stored in `~/Library/Application Support/Beige Box/Machines`, one
folder each, holding its `prefs` file and its PRAM (`xpram`: the startup disk
choice and control panel settings). The first time the launcher opens, an older
single `prefs` file becomes the first machine and is kept as `prefs (before
machines)`. The support folder also has a `Shared` folder. Anything you put in a
machine's shared folder appears on the old Mac as a disk called **Shared**.

### Power Macs

The ROM decides what kind of Mac a machine is. With one of these it's a Power Mac, run by
SheepShaver instead of Basilisk II:

| ROM | Checksum |
|---|---|
| Power Macintosh 7300, 7600, 8600, 9600 | 960E4BE9, 960FC647 |
| Power Macintosh 7200, 7500, 8500, 9500 | 9630C68B, 96CD923D |
| Performa 6400 | 6F5724C0 |
| Power Macintosh 6500 | 6E92FE08 |
| The **Mac OS ROM** file from the System Folder of a Mac OS 8.5 to 9.0.4 CD | the one from 8.6 is tested |

Each starts from the Mac OS 7.6.1 and 8.6 CDs (the last one only from 8.6). ROMs of the
6100, 7100 and 8100, the 5200 to 6300, the PowerBooks, the G3 Macs and the Pippin don't work.
Mac OS 9.1 and later, and Mac OS X, don't either.

- Keep a 68K Mac for old music programs. Programs that use the serial chip directly, like
  Deluxe Music, need a 68K Mac: a Power Mac's ports only work through the Serial Driver.
- **Coherence** works, without drive icons on the Mac's desktop and old menus in the Mac's
  menu bar. A desktop *picture* on Mac OS 8.5 and later stays in view: remove it first, in the
  **Appearance** control panel under **Desktop** (patterns are fine). Resizing the window
  resizes the old Mac's screen, too.
- These only work on a 68K Mac: OS X windows, menus that stay open (Mac OS 8 and later do
  that themselves), scrolling by scroll bar, Mac apps for old programs, keeping older
  programs below 16 MB, and opening a disk image by double-clicking it inside the old Mac.
- The shared folder, mounting disk images while it runs, the disk browser and
  snapshots are the same as on a 68K Mac.
- There's no JIT, so PowerPC programs run in the interpreter.

### Snapshots

Before you install or try something, take a snapshot: right-click a machine in the
launcher and choose **Snapshots…** (also in the Machine menu). It keeps the machine's
disks, settings and PRAM as they are. **Go Back…** puts them all back, and first offers to
take a snapshot of how things are now, so you can change your mind. Double-click a
snapshot's name to change it.

- Shut the old Mac down first; a snapshot can't be taken of, or put back on, disks in use.
- On an APFS disk, which is what Macs have used since 2017, a snapshot takes no time and at
  first no space. It grows as the old Mac's disk changes from it: **Space Used** is what
  deleting it would free. If the disk image is on another drive, all of it is copied.
- Read-only disks and the shared folder aren't included.
- Machines can share a disk. Going back then changes it for all of them; Beige Box says so.
- Snapshots are in the machine's folder, under `Snapshots`. They're no backup: they're on
  the same drive as the rest.

### The disk browser

Opens a classic Mac disk image on this Mac, whether or not Beige Box is running
and whatever system is on it, and lists its files and folders with their type and
creator, size and date.

- Drag files out to the Finder, or select them and click **Copy to Mac…**.
  Resource forks, type and creator come along, so old applications and documents
  stay intact on this Mac and can be copied back later.
- Drag files and folders in from the Finder, or click **Add Files…**. Files
  without a Mac type get one from their extension (.sit, .txt, .mid, .jpg…).
- **New Folder**, **Rename…** and **Delete** (there's no Trash on the disk image,
  so deleting is for good).
- Double-click a file, or right-click > **Open on This Mac**, to open a copy with
  this Mac's apps (text, pictures, MIDI files, PDFs).
- **New Blank Disk Image…** makes an empty disk from 800 KB to 2 GB, and can add
  it to the selected machine.

It reads HFS (Mac OS Standard) disks: raw images (.dsk, .hfv, .img), partitioned
images, CD images, and Disk Copy and ShrinkWrap images (read-only). If a running machine is
using a disk, the browser shows a read-only copy of it as it was when you opened
it; shut that machine down to make changes. Mac OS Extended (HFS+) disks aren't
supported. The browser uses hfsutils by Robert Leslie (GPL).

### Mac apps for old programs

Right-click a program in the disk browser and choose **Make Mac App**. It puts an app with
the old program's icon in the Applications folder of your home folder, which you can keep in
the Dock. Opening it starts the machine if it isn't running, and opens the program there. If
several machines have the disk, the app is for the one that's running, or the one that was
selected in the launcher; when another one has the disk open already, it opens there.

The app only holds the icon and the program's place on the disk. If you move or rename the
program, the disk or the machine, make a new one. The program opens through the old Mac's
Finder, so this needs System 7 or later.

### The title bar and the Disks menu

The emulator window has three buttons at the right of its title bar, also in the
**Disks** menu:

- **Mount Disk Image** (disk with a plus): mounts images on the old Mac's desktop
  while it runs, without adding them to Settings. Up to eight at a time. CD images
  (.iso, .cdr, .toast) mount read-only. Modern .dmg images are converted to a plain
  copy in `~/Library/Application Support/Beige Box/Converted` first. To remove an
  image, drag it to the Trash or choose **Put Away** on the old Mac, or choose
  **Eject** in the Disks menu. Images mounted this way are also gone after a restart of
  the old Mac. CD images from Settings can be ejected too (not the disk the old Mac
  started from); they're back after a restart. If the host's Finder was asked
  to open an old image before, macOS keeps the file locked without showing a disk; Beige
  Box then ejects it there and mounts it.
- **Open Shared Folder** (folder): shows the shared folder in the Finder.
- **Settings** (gear).

The Disks menu also has **Show Beige Box Launcher**.

Disk Copy 4.2, Disk Copy 6 and ShrinkWrap 3 images (.img, .image) are converted the
same way and mount read-only (`BeigeBox/ImageTool/main.cpp`). A Disk Copy 6 or
ShrinkWrap image keeps part of its data in its resource fork: if that got lost on the
way (in a .zip or a download, for example), Beige Box says so and the image can't be
used; get it in a .sit or .hqx archive and unpack that on the old Mac. Images in several
parts and the older "KenCode" compression aren't supported: open those with Disk Copy on
the old Mac.

### Drag and drop

Drop a disk image on the window to mount it. Drop any other file or folder to copy
it to the Shared disk, keeping its resource fork, type and creator. Hold Option
while dropping to copy a disk image instead of mounting it. Files added to the
shared folder on the host show up in open windows on the old Mac within a few
seconds.

Inside the old Mac, double-clicking a plain disk image on the Shared disk (.img, .dsk,
.hfv, .image, .iso, .toast, .cdr) mounts it too. They look like programs there, so that
opening one comes to Beige Box instead of Disk Copy, which calls such images damaged.
This doesn't work for images copied to one of the old Mac's own disks.

### Opening disk images from the host's Finder

Double-clicking an old disk image on your modern Mac normally fails: macOS sends it to
DiskImageMounter, which can't read it. Beige Box marks the old Mac images it comes across so
that they open with Beige Box instead (macOS 12 or later). It does that for images in a
running machine's shared folder, and for any you mount in Beige Box or open with it. For
others, right-click the image and choose **Open With > Beige Box Launcher** once.

- If a machine is running, the image appears on its desktop. If several are, Beige Box asks
  which one.
- If none is, the image opens in the disk browser, with a button that starts a machine with it.
- Only that file is marked, not every .img. Modern images, and files that open with another
  app already (such as .dsk with Mini vMac or .toast with Toast), are left alone.

### Force Quit

When a program on the old Mac is stuck, choose **Beige Box > Force Quit in the Old
Mac…**, then click **Force Quit** in the old Mac's box. It presses
Command-Option-Escape there; macOS keeps those keys for itself. Restart the old Mac
soon afterwards.

If the whole old Mac is frozen, choose **Beige Box > Force the Old Mac to Restart…** or
**Force the Old Mac to Shut Down…**. It's like switching off the power: unsaved work is lost.
The launcher has both too, in its **Machine** menu and when you Control-click a running Mac.

### Internet setup guide

**Internet Setup Guide…** shows the steps for getting one old Mac online. It's in the
launcher's **Machine** menu, in a machine's settings under **Communication**, and in the Beige
Box menu while an old Mac runs. It looks at whether the network and the web proxy are on (and
can turn them on) and which control panels the startup disk has; choose the browser to get its
steps. Mail, FTP and other programs don't use the proxy.

MacSurf (Mac OS 8.6 and later) makes its own secure connections and ignores the proxy.
`http://beigebox.local/` opens in it anyway: while the web proxy runs, Beige Box's network
knows that name. If MacSurf doesn't trust a site's certificate, try the site in a browser that
uses the proxy. Give the machine 256 MB of memory or more: with
128 MB, MacSurf can take so much that no page loads and the Finder runs out.

On Mac OS 8.5 and later, Internet Explorer's proxy is in the **Internet** control panel, but
only after **Edit › User Mode… › Advanced**: the Advanced tab, Firewalls, Web Proxy.

### Web proxy for old browsers

Old browsers can't open today's secure sites, and choke on modern pages. Beige Box
runs a small proxy (`BeigeBox/Proxy/main.swift`) while the emulator runs: it
fetches pages securely with your Mac's networking, strips scripts, style sheets
and modern markup, converts text to Latin-1 and images to plain JPEGs, and turns
`https://` links into `http://` so they come back through the proxy. Downloads
pass through unchanged.

In the old Mac's browser, set the HTTP proxy to **10.0.2.2**, port **8765**, or
use the automatic proxy configuration script **http://10.0.2.2:8765/proxy.pac**.
Then open **http://beigebox.local/** for a start page with search and classic Mac sites.

For iCab 2.9.9: Edit › Preferences › Network › Identity / Proxies, choose
**Automatic proxy configuration** and enter the script address above. The first
time it loads a page, iCab asks to go online: click OK.
Type addresses with `http://`, even for secure sites. Pages that need JavaScript
to show anything won't work.

With less than 32 MB of memory, iCab crashes on pages with many pictures, so the proxy
sends at most 24 different ones per page and puts their descriptions in place of the
rest. A Mac with 64 MB gets them all.

The browser must be a 68k one. iCab 2.9.9 for 68k is still offered by its
developer at [icab.de](https://www.icab.de/dl.php) ("iCab Pre2.99b English
68k.sit"); Netscape Communicator 4.08 for 68k should also work. The
Cyberdog on the 7.6.1 CD needs a PowerPC Mac, but there is a 68k version of Cyberdog 2.0
(it needs OpenDoc; not tested yet). The old Mac's TCP/IP control panel should
be set to Ethernet, Using DHCP Server. Turn the proxy off in Settings with **Web
proxy for old browsers**. Its HTML rules and character table follow
[Macproxy Classic](https://github.com/rdmark/macproxy_classic) (BSD license).

### Copy and paste, scrolling, clock, window

- **Copy and paste** works both ways: copy text (with its fonts and styles) or a
  picture on one Mac and paste it on the other.
- **Scrolling:** a wheel or trackpad moves the scroll bars of the active window, up,
  down and sideways, when the pointer is over it. Old programs don't know about
  scroll wheels, so they are told that a scroll bar's arrow was clicked. Works in the
  Finder, SimpleText, Open dialogs, Deluxe Music and iCab. If a program doesn't
  respond, choose arrow keys or Page Up and Page Down under **Scroll wheel** in the
  machine's settings (or turn it off).
- **Clock:** the old Mac's clock follows this Mac's, and at startup it gets this
  Mac's time zone and daylight saving (the Map and Date & Time control panels).
- **Window position** is remembered for each machine, and the window stays put
  when you change the screen size.

### Screen sizes

The Monitors control panel (Options…) lists every standard size up to your
display's size, so you can switch without restarting. The size in Settings is the
one used at startup.

You can also drag the window's edge or corner. When you let go, the window
snaps to the largest standard size that fits, and the old Mac switches to that
size, the same way it would from Monitors. The Finder and open windows adjust.
The switch happens the next time a program on the old Mac checks for events,
which is almost always right away. Sizes: 512×384, 640×480, 800×600, 832×624,
1024×768, 1152×870, 1280×960, 1280×1024, 1440×900, 1600×1200, 1680×1050,
1920×1080 and 1920×1200, up to your display's size.

### Printing

What the old Mac prints can become a PDF, open this Mac's print window, or go straight
to one of its printers. Choose which in the **Printing** menu.

Beige Box makes a folder called **Print** on the Shared disk. The old Mac's printer driver
saves documents there, and Beige Box takes them from it as soon as they're complete. The
PDFs are kept in `Print/Finished`.

**With PrintToPDF** (free, by James W. Walker; not included):

1. Put PrintToPDF in the Extensions folder, restart, and choose it in the Chooser.
2. In any program, choose Print, then **Preferences**, **Output**, **Specified Folder**, and
   set the Print folder.
3. For music and symbol fonts, check them under **Fonts**, so that they're drawn as pictures.
   In Deluxe Music 2.5 these are DMCS GuitarFret, DMCS Screen Font and Sonata.

After that, just print. PrintToPDF uses the standard PDF fonts instead of the old Mac's own.
Pages with fonts that are drawn as pictures are slow: about half a minute for a page of music.

**With Apple's LaserWriter 8** (part of the system):

1. Choose LaserWriter 8 in the Chooser. It turns AppleTalk on; you can make it inactive again
   in the same window, which leaves the printer port to MIDI.
2. When you print, choose **File** as the destination, save in the Print folder, and set
   **Font Inclusion** to **All**.

This makes PostScript, with the old Mac's real fonts. PostScript printers get it as it is.
For PDFs and other printers, the host needs [Ghostscript](https://www.ghostscript.com)
(`brew install ghostscript`), because macOS no longer reads PostScript. Without it, the file
is kept in `Print/Finished`.

It's much faster than PrintToPDF, and fine for text. For music, use PrintToPDF: Deluxe Music
comes with a screen version of the Sonata font only, and without its PostScript version the
notes come out as letters.

Some programs, like Deluxe Music, print each page as a document of its own. Beige Box waits
until they have finished, and joins the pages.

### USB serial adapters

A Mac port can be a real serial port: in the machine's settings, under **Communication**,
choose the adapter for the modem or printer port. **Any USB serial adapter** takes the
first one that is free, so you can choose it before you plug one in. Beige Box uses the
adapter only while a Mac program uses the port, and finds it again if you unplug it and
plug it back in.

- An adapter is listed once, even if two drivers (Apple's and the chip maker's) each made a
  port for it.
- FTDI adapters are the safest choice; your Mac has the driver. Plug it straight into the
  Mac, since some lose data through a dock or hub.
- The **Keyspan USA-28XG** (two round Mac ports) works although macOS has no driver for it:
  Beige Box drives it itself, and lists its ports as **Keyspan USA-28XG, Port 1** and
  **Port 2**. Both ports belong to one running machine at a time. It needs a crossed Mac
  printer cable (pins 1-2, 3-5 and 6-8 swapped), not a straight extension cable. Works with
  an Alesis QSR.
- MIDI programs use 31,250 baud. That suits a synthesizer with a serial port at that
  speed. On an Alesis QS set the rear switch to **PC** and Global page 15 to
  **PC 31.25K**; the cable has to carry RTS and CTS as well as the data lines. The QSR
  rack has no switch: set I/O Mode (Global page 11) to **PC 31.25K**. Its MIDI jacks are off
  meanwhile.
- You can switch a port between MIDI, an adapter and off while the old Mac runs: in the
  **MIDI** menu, or in the settings. It takes effect right away, even for a program that has
  the port open, and is remembered. MIDI connections come back when the port is MIDI again.
- Old programs that ask for the interface clock can be left at 1 MHz.

### Coherence (experimental)

**View > Coherence** hides the old Mac's desktop and lets its windows, menus and
icons float on yours, with its menu bar just below your own. The empty middle of
the menu bar is cut out, leaving the menus on the left and the clock and program
menu on the right. Clicks between the windows, or in that gap, go through to
whatever is behind them. Choose it again to go back to the
normal window, at the size and place it had.

- The old Mac's screen is set to fill the display its window is on, in millions
  of colors. That needs System 7.5 or later (the Display Manager).
- Its windows move in front of or behind your Mac's windows as one group.
- Programs that cover the whole screen with their own backdrop hide your desktop.
- The old Mac's windows and menus cast soft shadows, like your Mac's own.
- For a look closer to today's macOS, see [A modern look](#a-modern-look-optional).
- The old Mac's drives get icons on your desktop, in the bottom left corner until
  you drag them elsewhere. Double-click one to open its window in the old Mac.
  Right-click a disk to look through it in the disk browser (a read-only copy,
  because the old Mac is using it), or the shared folder to open it in your Mac's
  Finder. Files dropped on the shared folder's icon are copied
  into it. To use the old Mac's own drive icons instead, turn off **View > Drive
  Icons on the Desktop in Coherence**, or right-click an icon.
- The old Mac's other desktop icons (the Trash, CD-ROMs, files) stay its own, and
  sit on top of yours if they share a corner.

An experiment, off to begin with: **View > Old Menus in the Mac Menu Bar in Coherence**
puts the menus of the old Mac's front program in your Mac's own menu bar.

How it works: the desktop is painted in one color (RGB 7F 80 81) that is shown as
see-through. The old drive icons are found in the picture by their outline, which
is Basilisk II's own, and left out. Showing a color as see-through was done before
in the "rootless" and chroma key modes of
[zydeco's](https://github.com/zydeco/macemu/tree/rootless) and kanjitalk755's
versions of Basilisk II.

In your old MIDI software, choose the modem or printer port. Then connect that port:

- **To a synthesizer, keyboard or MIDI interface:** in the **MIDI** menu, tick it under
  **Plays To**, **Listens To**, or both (a patch editor or librarian needs both). You can
  tick several, and change them while the old Mac runs. Each machine remembers its own, in
  `midi.plist` in its folder. A device that's unplugged works again when it's back.
- **To a modern MIDI app:** in that app, connect to **Midi Mac Modem Port** or **Midi Mac
  Printer Port**. These also work next to the MIDI menu. If a routing app already passes one
  of them on to the same synthesizer, turn that off, or every note plays twice.

Once the old Mac uses MIDI, the title bar shows an **IN** and an **OUT** light and a
**Panic** button. Panic turns off every note on every channel. Beige Box sends that itself,
so it also works when the old Mac has crashed. It doesn't stop a song that is playing. In
Coherence the lights are in the menu bar; click them to panic. **MIDI > Panic** does
the same. The lights ignore MIDI clock and active sensing, which would keep them on.

### Menus that stay open

Before Mac OS 8, a menu closed as soon as the mouse button came up. In Beige Box, a click
opens a menu and it stays open, as on today's Mac: move to an item and click it, or click
somewhere else or press Escape to close the menu without choosing anything. Pressing,
dragging and letting go still works too. It covers the menu bar and pop-up menus, and needs
nothing installed on the old Mac. **View > Menus Stay Open After a Click** turns it off.

As ever on these systems, other programs on the old Mac wait while a menu is open.

### A modern look (optional)

**View > OS X Windows** gives the old Mac a look closer to today's macOS: round red and
green buttons at the left of a light title bar, rounded corners, blue default buttons,
checkboxes and menu highlights, and slim scroll bars. Choose **Only in Coherence** to keep
the original look in the normal window, or **Always**. It's off at first, needs nothing
installed on the old Mac, and switches at once with windows open. The green button zooms
the window; a window only gets the buttons it had before.

It covers what the system draws: windows, dialogs, tool windows, buttons, checkboxes, radio
buttons, scroll bars, pop-up menus and menus. What a program draws itself stays as it is,
like the arrows in the Memory control panel, and so do text, icons, plain boxes and the
round windows of old desk accessories like the Calculator. Controls and menus need 256
colors or more.

Beige Box draws these in place of the system's own code (WDEF 0 and 124, CDEF 0, 1 and 63,
MDEF 0, MBDF 0), which still decides where things are and what a click does, so programs
notice nothing. Anything a theme program like Kaleidoscope draws is left alone. Tested in
7.6.1 with the Finder, SimpleText, Find File, control panels and Deluxe Music 2.5.

**Kaleidoscope** is another way, with many themes. Kaleidoscope 2.3.1 is a shareware
control panel that redraws the windows, menus and buttons of the old Mac. It isn't
included here, but a theme for it is:
`BeigeBox/Theme/Beige Box Modern.bin`, with round red, yellow and green buttons at the
left of the title bar, rounded corners, light gray windows and blue highlights.

1. Install Kaleidoscope on the old Mac and restart it.
2. Drop the theme file on the old Mac's window, decode it there with StuffIt Expander
   (it's MacBinary), and put the result in `Kaleidoscope Goodies/Kaleidoscope Schemes`
   on the hard disk.
3. Choose it under **Kaleidoscope Schemes** in the Apple menu.

The yellow button rolls the window up. Menus keep a black shadow on the right, which
System 7 draws itself. Tested in 7.6.1 with the Finder, SimpleText and Deluxe Music 2.5.

`python3 BeigeBox/Theme/make_theme.py <output.bin>` makes the theme file (needs Pillow).
Other themes work as well, for example Aqua III and iAqua.

### The alert sound

The old Mac beeps at full volume unless told otherwise, so Beige Box turns only the
alert sound down to 25% when it starts. Set your own level in the **Sound** control
panel, under Alert Sounds; it's kept, unless it's all the way up. For that, use
`alertvolume 100` (see below). This needs System 7.5 or later.

### Editing `prefs` by hand

Each machine's `prefs` file is a Basilisk II prefs file. The settings window keeps any lines it does not manage, so you can add other
Basilisk II settings by hand.

| Line | Meaning |
|---|---|
| `seriala midi` | Modem port is a MIDI port named "Midi Mac Modem Port" |
| `serialb midi` | Printer port is a MIDI port named "Midi Mac Printer Port" |
| `seriala midi:My Name` | Same, with a port name of your choice |
| `seriala usbserial` | Modem port is any USB serial adapter that's plugged in |
| `seriala /dev/cu.usbserial-XXXX` | Modem port is this serial device |
| `seriala keyspan:1` | Modem port is port 1 of a Keyspan USA-28XG |
| `sccemul false` | Turn off serial chip emulation (driver-only bridging) |
| `alertvolume 25` | Volume of the alert sound in percent, if the old Mac has it at its maximum (100 = leave it alone) |
| `soundoutput X-USB` | Name of the sound output to play through (`system` = the same as your Mac, whatever Beige Box's preferences say) |
| `ramsize 14680064` | 14 MB |
| `nolowlaunch true` | Don't open older programs below 16 MB |

The rest of the file uses Basilisk II's usual settings; see `BasiliskII/README`.

## Tests

The MIDI bridge has its own test program:

```
clang++ -std=c++17 -IBasiliskII/src/MacOSX -IBasiliskII/src/Unix tests/midi_bridge_test.cpp \
  BasiliskII/src/MacOSX/midi_coremidi.cpp BasiliskII/src/Unix/midi_monitor.cpp -framework CoreMIDI \
  -framework CoreFoundation -o /tmp/midi_bridge_test && /tmp/midi_bridge_test
```

The serial ports and the VIA timer have one too. It runs the chip and the driver from
the built emulator against a pseudo-terminal that stands in for a USB adapter:

```
sh tests/serial_port_test.sh
```

Snapshots, on made-up machines in a temporary folder:

```
sh tests/snapshot_test.sh

# Printing: joining, saving and converting; nothing goes to a real printer
sh tests/print_job_test.sh
```

## License

GPL v2, like Basilisk II.
