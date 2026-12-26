/*
 *  beigebox_ppc.cpp - Beige Box on a Power Mac
 *
 *  Beige Box shares its host side (menus, disk images, shared folder, MIDI, printing)
 *  with Basilisk II. Some of its guest side is in beigebox_guest.cpp. The rest (the
 *  OS X look, menus that stay open, scrolling with the wheel, Coherence's drive icons)
 *  and the emulated serial chip don't exist here; these stand in for them.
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
#include "scroll_wheel.h"

// The serial chip: programs reach the ports through the old Mac's serial driver only
void SCCPortChanged(int) {}

// Coherence's drive icons (the old Mac shows its own) and menus
static const std::vector<guest_drive> no_drives;
const std::vector<guest_drive> &GuestDrives(void) { return no_drives; }
int GuestDrivesChanges(void) { return 0; }
void GuestDriveOpen(const guest_drive &) {}
void GuestDrivesUpdate(const guest_screen &) {}
void GuestDrivesClear(void) {}
int GuestDriveIconsChanges(void) { return 0; }
static const std::vector<guest_rect> no_icons;
const std::vector<guest_rect> &GuestDriveIcons(void) { return no_icons; }
void GuestDesktopVisible(const guest_rect &, std::vector<uint8> &visible) { visible.clear(); }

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
void StickyMenusTick(void) {}
void ScrollPointer(int, int) {}
void ScrollWheel(int, int) {}
