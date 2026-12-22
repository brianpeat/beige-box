/*
 *  sticky_menus.h - Beige Box: the old Mac's menus stay open after a click
 *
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

#ifndef STICKY_MENUS_H
#define STICKY_MENUS_H

struct M68kRegisters;

enum { STICKY_MENU_BAR, STICKY_POPUP, STICKY_KINDS };

extern void StickyMenusReset(void);					// The old Mac restarted
extern void StickyMenusResource(uint32 type);		// The old Mac loads a resource
extern void StickyMenusSet(bool on);
extern void StickyMenusOpening(M68kRegisters *r);	// From our MenuSelect() and PopUpMenuSelect()
extern void StickyMenusTick(void);					// 60 times a second

// The host's mouse, on its way to the old Mac
extern void StickyMenusMouseDown(void);
extern void StickyMenusMouseUp(void);
extern bool StickyMenusMouseMoved(int x, int y);	// true = keep it from the old Mac

// Close a menu that stays open, without choosing anything; false if there's none
extern bool StickyMenusCancel(void);

#endif
