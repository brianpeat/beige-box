/*
 *  slot_rom.h - Slot declaration ROM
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

#ifndef SLOT_ROM_H
#define SLOT_ROM_H

extern bool InstallSlotROM(void);
extern void ChecksumSlotROM(void);

// Beige Box: Mac addresses of the screen resizing routines in the slot ROM
extern uint32 SlotROMResizeFilter, SlotROMResizeProc, SlotROMNewDeskProc, SlotROMCopyDeskProc, SlotROMSetDeskProc, SlotROMAlertVolumeProc;
extern uint32 SlotROMLookProcs[];			// Around the drawing routines (see modern_look.cpp)
extern uint32 SlotROMStickyProcs[];		// In front of MenuSelect and PopUpMenuSelect (see sticky_menus.cpp)
extern uint32 SlotROMSystemIconSuiteProc;	// NewIconSuite() in the system heap (see rsrc_patches.cpp)
extern uint32 SlotROMMenuBarProc;		// Gets the menu bar's drawing code (see rom_patches.cpp)
extern uint32 SlotROMMenuChosenProc, SlotROMSystemMenuProc, SlotROMFrontProc, SlotROMWindowVariantProc;	// See host_menus.cpp
extern uint32 SlotROMTrackControl, SlotROMGetMouse, SlotROMTestControlProc;	// For scrolling (see scroll_wheel.cpp)
extern uint32 SlotROMOpenDriveProc, SlotROMFinderProc;						// See guest_drives.cpp
extern uint32 SlotROMLaunchDone, SlotROMTempMaxMemProc, SlotROMTempNewHandleProc, SlotROMTempHandleProc;	// See low_launch.cpp

#endif
