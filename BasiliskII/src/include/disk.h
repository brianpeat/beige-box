/*
 *  disk.h - Generic disk driver
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#ifndef DISK_H
#define DISK_H

#include <string>
#include <vector>

const int DiskRefNum = -63;				// RefNum of driver
const uint16 DiskDriverFlags = 0x6f04;	// Driver flags

extern const uint8 DiskIcon[258];		// Icon data (copied to ROM by PatchROM())

extern uint32 DiskIconAddr;				// Icon address (Mac address space, set by PatchROM())

extern void DiskInit(void);
extern void DiskExit(void);

extern void DiskInterrupt(void);

extern bool DiskMountVolume(void *fh);

// The disk image in a drive ("" if there is none)
extern std::string DiskImagePath(int drive_number);

// Insert a disk image while running (mounted within a second); any thread
extern void DiskInsertImage(const char *path, bool read_only);

// Choosing an image that's on the old Mac's desktop already calls this back
struct mounted_disk {
	std::string name;		// Volume name (MacRoman)
	std::string path;		// The image file
	bool can_eject;			// Not the disk the old Mac started from
};
extern void DiskSetAlreadyMountedCallback(void (*callback)(const mounted_disk &disk));
extern std::vector<mounted_disk> DiskMountedDisks(void);	// Any thread

// Eject an image from the host (any thread). If that fails, the callback gets a Mac error
// code (fBsyErr: files are open) or one of these
const int DISK_EJECT_NO_ANSWER = 1;		// No program asked for events
const int DISK_EJECT_STARTUP = 2;		// The old Mac started from it
extern void DiskEjectImage(const char *path);
extern void DiskSetEjectFailedCallback(void (*callback)(const char *path, int error));
extern bool DiskEjectPending(void);
extern void DiskEjectFilter(void);		// Called by our GetNextEvent filter

extern void DiskGuestReset(void);		// The old Mac restarted
extern void DiskSetInsertFailedCallback(void (*callback)(const char *path, bool read_only, const char *reason));

extern int16 DiskOpen(uint32 pb, uint32 dce);
extern int16 DiskPrime(uint32 pb, uint32 dce);
extern int16 DiskControl(uint32 pb, uint32 dce);
extern int16 DiskStatus(uint32 pb, uint32 dce);

#endif
