/*
 *  keyspan_usb.h - Keyspan USA-28XG USB serial adapter, without a macOS driver
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef KEYSPAN_USB_H
#define KEYSPAN_USB_H

/*
 *  macOS has no driver for these adapters, so there is no /dev/cu.* for them. Beige Box
 *  talks to the adapter itself and gives each of its two ports a pseudo-terminal, which
 *  the rest of the program uses like any other serial port: line settings are read from
 *  it, and it hangs up if the adapter is unplugged.
 *
 *  Only one program can have the adapter, with both of its ports.
 */

// Names of the ports, as in the prefs file: "keyspan:1" and "keyspan:2"
extern bool KeyspanIsPort(const char *device);
// Is an adapter plugged in?
extern bool KeyspanPresent(void);

// Open a port: returns a non-blocking file descriptor to use and close(), or -1
extern int KeyspanOpen(const char *device);

// For a file descriptor from KeyspanOpen() (they do nothing and return false for others):
// the line settings have changed
extern bool KeyspanSettingsChanged(int fd);
// Switch output lines on or off (TIOCM_DTR, TIOCM_RTS). Only DTR has a pin (HSKo), which is
// CTS at the other end of a crossed cable.
extern bool KeyspanSetLines(int fd, int on, int off);
// State of the lines (TIOCM_*)
extern bool KeyspanGetLines(int fd, int *lines);

// For tests: ports opened from now on hear what they send, inside the adapter
extern bool KeyspanLoopback;

#endif
