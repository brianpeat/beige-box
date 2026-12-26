/*
 *  beigebox_ppc.cpp - Beige Box on a Power Mac
 *
 *  Beige Box shares its host side (menus, disk images, shared folder, MIDI, printing)
 *  with Basilisk II. The parts that change the old Mac's 68K code (Coherence, the OS X
 *  look, menus that stay open) and the emulated serial chip don't exist here; these
 *  stand in for them.
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#include "sysdeps.h"
#include "adb.h"

#include <string>
#include <vector>

#include "beigebox_ui.h"
#include "guest_drives.h"
#include "guest_printing.h"
#include "host_menus.h"
#include "modern_look.h"
#include "scc.h"
#include "sticky_menus.h"

// The serial chip: programs reach the ports through the old Mac's serial driver only
void SCCPortChanged(int) {}

// Coherence, and its drive icons and menus
void VideoToggleCoherence(void) {}
bool VideoCoherenceWanted(void) { return false; }

static const std::vector<guest_drive> no_drives;
const std::vector<guest_drive> &GuestDrives(void) { return no_drives; }
int GuestDrivesChanges(void) { return 0; }
void GuestDriveOpen(const guest_drive &) {}

static const std::vector<host_menu> no_menus;
const std::vector<host_menu> &HostMenus(void) { return no_menus; }
const host_menu *HostMenuWithID(int) { return NULL; }
int HostMenusChanges(void) { return 0; }
void HostMenusSet(bool) {}
void HostMenusRefresh(void) {}
void HostMenusChoose(int, int) {}
void HostMenusTick(void) {}

// Opening a program from the host needs our event filter
void GuestFileOpen(const std::vector<std::string> &path)
{
	if (!path.empty())
		GuestFileNotFound(path.back());
}

// Printed files have the names the old Mac gave them
bool GuestIsPrinting(std::string &, std::string &) { return false; }

// The old Mac's windows and menus
void ModernLookSet(bool) {}
void StickyMenusSet(bool) {}
void StickyMenusMouseDown(void) { ADBMouseDown(0); }	// The left button comes through here
void StickyMenusMouseUp(void) { ADBMouseUp(0); }
bool StickyMenusMouseMoved(int, int) { return false; }
bool StickyMenusCancel(void) { return false; }
