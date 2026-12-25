/*
 *  serial_link.h - Connect an emulated serial port to a real serial device
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef SERIAL_LINK_H
#define SERIAL_LINK_H

#include <sys/types.h>
#include <termios.h>

#include <string>
#include <vector>

/*
 *  A SerialLink owns the host device (usually a USB serial adapter) behind one
 *  Mac port. Two parts of the emulator use it:
 *
 *  - the serial driver (serial_unix.cpp) works on the file descriptor itself
 *  - the emulated serial chip (scc.cpp) sends and receives single bytes, which
 *    a thread of the link passes to and from the device
 *
 *  Programs often open the driver to reserve the port and then use the chip, so
 *  both may be active. Input and line settings go to whichever was used last.
 *
 *  The device is only open while the Mac uses the port, so other host programs
 *  can have it the rest of the time. If it is missing or gets unplugged while
 *  the chip is in use, the link keeps looking for it.
 */

struct SerialLink;

// Links for the two Mac serial ports (0 = modem, 1 = printer), or NULL
extern SerialLink *SerialPortLink[2];

// What a Mac port is connected to (in serial_unix.cpp), as in the prefs file: a device,
// "midi" or "midi:<name>", or NULL if it's off. It can change while a program has it open.
extern const char *SerialDevice(int port);
extern void SerialSetDevice(int port, const char *device);

// The USB serial adapters that are plugged in
struct SerialAdapter {
	std::string path;		// /dev/cu.usbserial-XXXX or keyspan:1 (keyspan_usb.h)
	std::string name;		// FT232R USB UART
};
extern std::vector<SerialAdapter> SerialAdapters(void);

// 'device' is a path, or "usbserial" for any USB serial adapter
extern SerialLink *SerialLinkCreate(const char *device);
extern void SerialLinkDestroy(SerialLink *link);

// Serial driver: open the device (returns a non-blocking file descriptor, or -1)
// and close it again
extern int SerialLinkOpen(SerialLink *link);
extern void SerialLinkClose(SerialLink *link);
// The driver is about to use the port. Returns true if the chip has used it
// since, in which case the driver has to apply its line settings again.
extern bool SerialLinkClaim(SerialLink *link);
// Was the chip the last one to use the port?
extern bool SerialLinkChipActive(SerialLink *link);
// Write to the device (as write() does), or tell what was read from it. 'midi'
// says that the port runs at MIDI's speed, so the bytes are watched.
extern ssize_t SerialLinkWrite(SerialLink *link, int fd, const void *data, size_t len, bool midi);
extern void SerialLinkDidRead(SerialLink *link, const void *data, size_t len, bool midi);
// Turn off all notes (nothing if no MIDI was sent). Works with the port closed, too.
extern void SerialLinkSilence(SerialLink *link);
// Apply line settings with any speed, such as MIDI's 31250 baud
extern bool SerialLinkApply(int fd, struct termios *mode, unsigned baud);
// Control lines (TIOCM_*)
extern void SerialLinkSetLines(int fd, int on, int off);
extern int SerialLinkGetLines(int fd);
// Speed that the Mac meant by a slightly different one (9562 -> 9600)
extern unsigned SerialLinkNearestBaud(unsigned baud);

// Serial chip: line settings, as programmed into its registers
struct SerialLinkConfig {
	bool enabled;			// Receiver or transmitter is on
	unsigned baud;
	int data_bits;			// 5..8
	int parity;				// 0 = none, 1 = odd, 2 = even
	bool two_stop_bits;
};
extern void SerialLinkConfigure(SerialLink *link, const SerialLinkConfig &config);
extern void SerialLinkSend(SerialLink *link, unsigned char byte);
extern bool SerialLinkReceive(SerialLink *link, unsigned char *byte);
extern void SerialLinkFlushReceive(SerialLink *link);
// Called (on the link's thread) when bytes are ready for SerialLinkReceive
extern void SerialLinkSetReceiveNotify(void (*notify)(void));

#endif
