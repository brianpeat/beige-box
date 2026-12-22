/*
 *  guest_drives.h - The drives on the old Mac's desktop, as seen from the host
 */

#ifndef GUEST_DRIVES_H
#define GUEST_DRIVES_H

#include <string>
#include <vector>

struct M68kRegisters;

struct guest_drive {
	std::string name;	// Volume name (MacRoman)
	std::string path;	// Disk image, or the shared folder
	bool shared;		// It's the shared folder
	int16 volume;		// Volume reference number

	bool operator==(const guest_drive &d) const
	{
		return name == d.name && path == d.path && shared == d.shared && volume == d.volume;
	}
};

struct guest_rect {
	int x, y, w, h;
};

// The old Mac's screen, in 32-bit color
struct guest_screen {
	const uint8 *pixels;
	int pitch, w, h;
	uint32 desktop;		// Pixel value of the bare desktop
	guest_rect cursor;	// Where the old Mac's cursor is in the way
};

// Look for drives and their icons on the screen, or forget about them. Call this
// 60 times a second; it only does something when it's time to.
extern void GuestDrivesUpdate(const guest_screen &screen);
extern void GuestDrivesClear(void);

// The mounted drives that have a disk image or folder behind them. The counter
// goes up when the list changes.
extern const std::vector<guest_drive> &GuestDrives(void);
extern int GuestDrivesChanges(void);

// Open a drive's window in the old Mac's Finder, and bring the Finder forward. It
// happens the next time the Finder asks for an event (GuestDriveOpenFilter, called
// by our GetNextEvent filter).
extern void GuestDriveOpen(const guest_drive &drive);
// The same for a file or program: volume, folders and name (MacRoman). It waits for the
// Finder if the old Mac is still starting up.
extern void GuestFileOpen(const std::vector<std::string> &path);
extern void GuestFileNotFound(const std::string &name);		// Provided by the host's side
extern bool GuestDriveOpenPending(void);
extern void GuestDriveOpenTick(void);			// 60 times a second
extern void GuestDriveOpenFilter(const M68kRegisters *r);

// The parts of the screen taken up by the icons and names of drives. The counter
// goes up when these areas change or need to be redrawn.
extern const std::vector<guest_rect> &GuestDriveIcons(void);
extern int GuestDriveIconsChanges(void);

// For each pixel of a rectangle: is it desktop (not under a window or an open menu)?
extern void GuestDesktopVisible(const guest_rect &r, std::vector<uint8> &visible);

#endif
