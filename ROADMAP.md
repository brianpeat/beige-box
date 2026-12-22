# Beige Box roadmap

Ideas collected so far, grouped by area. Numbers are for reference, not order.
Next: pick from the list below. Built so far: the web proxy (1), the launcher (2)
and the disk browser (3).

## Internet

1. **Web proxy for old browsers.** A small proxy built into Beige Box so Netscape,
   iCab and other classic browsers can load today's sites: it fetches HTTPS pages
   for them, simplifies the HTML and converts images to formats they understand.
   Main use: browsing and downloading from the vintage Mac software archives
   straight from the old Mac. Open-source proxies like WebOne and Macproxy can
   serve as a model.

## Launcher and disks

2. **Launcher window, Parallels style.** Beige Box opens to a window of icons, one
   per machine (startup disk plus its settings). From there: start one, edit its
   settings, edit the app's settings, or open the disk browser. A setting per
   machine to start it automatically and skip the launcher.
3. **Disk browser.** Open any old disk image on the host, whether or not Beige Box
   is running and whatever system the old Mac runs: list its files, drag files
   out and in (keeping resource forks, type and creator), rename, delete, make
   folders, and create new blank disks. Handles raw HFS images and Disk Copy 4.2
   images.
4. **Open from the Finder.** Double-click a disk image, or drop it on the Dock
   icon, to open it in Beige Box.
5. **One-click disk backup.** An instant copy of a disk (an APFS clone, which
   takes no extra space at first) before risky installs, with a way to roll back.
6. **Real host mounting (parked).** A file system extension (FSKit) so old disks
   mount in the Finder like any other disk. Parked in favor of the disk browser;
   may need a paid Apple developer account for signing.

## MIDI

7. **MIDI activity lights** in the title bar for the modem and printer ports.
8. **Test OMS, MIDI Manager and FreeMIDI** (needs their installers).

## Ports and add-ons

Agreed order for the next steps: 21, 22, then 23 with printing (10).

21. **USB serial adapters** on the modem and printer ports, at MIDI's 31,250 baud
    too, so old software can talk to hardware with a serial port (first test: the
    Alesis QS and its Mac software).
22. **Bridges folder:** small add-on programs that can be connected to a port, so
    others can add their own.
23. **AppleTalk between Beige Boxes** on the same network.

## Printing

9. **Printing to PDF with no code:** install PrintToPDF (already on the Shared
   disk) and save its PDFs to the Shared disk.
10. **Printer driver to PDF:** print through the printer port and get a PDF on the
    host (PostScript converted with Ghostscript).

## Feeling like a Mac app

11. **Copy and paste text** both ways between the old Mac and the host.
12. **Trackpad and mouse wheel scrolling** in old apps.
13. **Clock and time-zone sync** with the host.
14. **Remember the window size and position.**
15. **Low CPU use** when the old Mac is idle or in the background, and pausing
    while the host sleeps.
16. **Full-screen mode offers the same screen sizes** as window mode in Monitors.

## Bigger or later

17. **Bundle a full classic Mac software setup** ("all the main Mac stuff").
19. **Try Mac OS 8** (check whether Deluxe Music runs on it first).
20. **Write classic Mac software.** Retro68 (a modern compiler that builds 68k
    Mac apps on the host) or the old tools (CodeWarrior, THINK C, MPW) inside the
    old Mac. A possible first project: a simple browser built around the web
    proxy. (Cyberdog 2.0 also came in a 68k version.)

## Done

- MIDI in and out through the modem and printer ports (Deluxe Music tested).
- Stock System 7.6.1 startup disk, shared folder, Settings panel.
- Mount disk images while running, title bar buttons and Disks menu.
- Drag and drop from the host, Shared disk refreshing on its own.
- Monitors offers screen sizes up to the display size.
- Web proxy for old browsers, tested with iCab 2.9.9 on System 7.6.1.
- Launcher with several machines, each with its own settings and PRAM, and
  optional auto-start.
- Copy and paste (Basilisk's own), smoother wheel and trackpad scrolling with a
  setting, time zone from the host, window position remembered per machine.
- Resizing the window resizes the old Mac's screen (snaps to the largest
  standard size that fits).
- Coherence prototype: the old Mac's windows float on the host's desktop.
  Possible next step: following display changes.
- Icons on the host's desktop for the old Mac's drives, in Coherence (optional).
- Soft shadows around the old Mac's windows, in Coherence.
- A quieter alert sound (`alertvolume`).
- The wheel or trackpad moves the old Mac's scroll bars, instead of pressing keys.
- A Kaleidoscope theme that looks more like today's macOS.
- Settings in three tabs, with drive names, ROM details, a ROMs folder, port
  forwarding and more of Basilisk's options; app-wide preferences.
- Choice of sound output, for all machines or one.
- Disk browser for HFS images: drag in and out with resource forks, new
  folders, rename, delete, new blank disks, read-only copies of disks in use.
- Old programs that aren't 32-bit clean, such as Deluxe Music, open below 16 MB on a
  Mac with more memory (was 18).
- Disk Copy and ShrinkWrap .img files mount directly.
- Disks mounted while running are let go when the old Mac restarts.
- The web proxy limits pictures on Macs with little memory, so iCab doesn't crash.
