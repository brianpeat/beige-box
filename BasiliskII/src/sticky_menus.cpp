/*
 *  sticky_menus.cpp - Beige Box: the old Mac's menus stay open after a click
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

/*
 *  Until Mac OS 8, a menu was only open for as long as the mouse button was down.
 *  MenuSelect() and PopUpMenuSelect() follow the mouse until it comes up. So when
 *  one of them is called for a quick click, the old Mac doesn't hear that the button
 *  came up until the next click ends. Pressing, dragging and letting go works as
 *  it always did.
 */

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "adb.h"
#include "slot_rom.h"
#include "sticky_menus.h"
#include "host_menus.h"

#define DEBUG 0
#include "debug.h"

const uint64 QUICK_CLICK = 400000;		// Microseconds; longer is pressing, not clicking
const uint64 SLOW_PROGRAM = 2000000;	// A click opens a menu within this time, or not at all
const int CLICK_DISTANCE = 6;			// Pixels; farther is dragging
const int CANCEL_TICKS = 12;			// Time for the menu to see that the mouse has left it

static const uint16 traps[STICKY_KINDS] = {0xa93d, 0xa80b};
static uint32 originals[STICKY_KINDS];
static bool installed = false;

static B2_mutex *lock = NULL;			// The host's events and the old Mac are in different threads
static bool enabled = false;
static bool button_down = false;		// The host's button
static bool can_open = false;			// The last click hasn't opened a menu yet
static bool menu_open = false;			// It has, and the old Mac thinks the button is down
static bool staying = false;			// The menu stays open until the next click ends
static bool closing_click = false;		// That click has begun
static int cancel_ticks = 0;			// Closing it without a choice
static uint64 down_at = 0, up_at = 0;
static int mouse_x = 0, mouse_y = 0, down_x = 0, down_y = 0;


static bool was_click(uint64 up)
{
	return up - down_at < QUICK_CLICK && abs(mouse_x - down_x) < CLICK_DISTANCE && abs(mouse_y - down_y) < CLICK_DISTANCE;
}

static void reset(void)
{
	can_open = menu_open = staying = closing_click = false;
	cancel_ticks = 0;
}


void StickyMenusReset(void)
{
	installed = false;
	if (lock == NULL)
		lock = B2_create_mutex();
	B2_lock_mutex(lock);
	reset();
	B2_unlock_mutex(lock);
}


/*
 *  Go in front of MenuSelect() and PopUpMenuSelect() when the first extension loads:
 *  the system has put in its own versions by then, and programs don't have their own
 *  trap tables yet. Only once, as extensions may go in front of us
 */

void StickyMenusResource(uint32 type)
{
	if (installed || lock == NULL || type != FOURCC('I','N','I','T'))
		return;
	installed = true;
	for (int kind = 0; kind < STICKY_KINDS; kind++) {
		M68kRegisters r;
		memset(&r, 0, sizeof(r));
		r.d[0] = traps[kind];
		Execute68kTrap(0xa746, &r);		// GetToolTrapAddress()
		originals[kind] = r.a[0];
		r.a[0] = SlotROMStickyProcs[kind];
		r.d[0] = traps[kind];
		Execute68kTrap(0xa647, &r);		// SetToolTrapAddress()
	}
}

void StickyMenusSet(bool on)
{
	enabled = on;
}

// d0 = which routine; its original's address goes back in a0
void StickyMenusOpening(M68kRegisters *r)
{
	const int kind = r->d[0] & 1;
	if (kind == STICKY_MENU_BAR && HostMenusSelect(r)) {
		r->a[0] = SlotROMMenuChosenProc;	// Chosen in the host's menu bar
		return;
	}
	r->a[0] = originals[kind];
	B2_lock_mutex(lock);
	bool hold = false;
	if (enabled && can_open) {
		if (button_down)
			menu_open = true;
		else if (GetTicks_usec() - up_at < SLOW_PROGRAM && was_click(up_at)) {
			// The program was slower than the click, so press the button again
			menu_open = staying = hold = true;
			closing_click = false;
			ADBMouseDown(0);
		}
	}
	can_open = false;
	B2_unlock_mutex(lock);
	if (hold) {
		ADBInterrupt();					// Now, before the menu looks at the button
		M68kRegisters f;
		memset(&f, 0, sizeof(f));
		f.d[0] = (1 << 1) | (1 << 2);	// mouseDown, mouseUp
		Execute68kTrap(0xa032, &f);		// FlushEvents()
	}
}


/*
 *  The host's mouse
 */

void StickyMenusMouseDown(void)
{
	if (lock == NULL) {
		ADBMouseDown(0);
		return;
	}
	B2_lock_mutex(lock);
	button_down = true;
	if (staying)
		closing_click = true;
	else {
		down_at = GetTicks_usec();
		down_x = mouse_x;
		down_y = mouse_y;
		can_open = true;
		menu_open = false;
		ADBMouseDown(0);
	}
	B2_unlock_mutex(lock);
}

void StickyMenusMouseUp(void)
{
	if (lock == NULL) {
		ADBMouseUp(0);
		return;
	}
	B2_lock_mutex(lock);
	button_down = false;
	up_at = GetTicks_usec();
	if (staying) {
		if (closing_click && cancel_ticks == 0) {
			reset();
			ADBMouseUp(0);
		}
	} else if (menu_open && enabled && was_click(up_at)) {
		staying = true;
		closing_click = false;
	} else {
		menu_open = false;
		ADBMouseUp(0);
	}
	B2_unlock_mutex(lock);
}

bool StickyMenusMouseMoved(int x, int y)
{
	mouse_x = x;
	mouse_y = y;
	return cancel_ticks > 0;
}

bool StickyMenusCancel(void)
{
	if (lock == NULL)
		return false;
	B2_lock_mutex(lock);
	const bool cancel = staying;
	if (cancel && cancel_ticks == 0) {
		// Letting go chooses the item under the mouse, so take it to a corner first
		cancel_ticks = CANCEL_TICKS;
		ADBMouseMoved(0, (int16)ReadMacInt16(0x838) - 1);	// Bottom of CrsrPin
	}
	B2_unlock_mutex(lock);
	return cancel;
}

void StickyMenusTick(void)
{
	if (cancel_ticks == 0)
		return;
	B2_lock_mutex(lock);
	if (cancel_ticks > 0 && --cancel_ticks == 0) {
		reset();
		ADBMouseUp(0);
		ADBMouseMoved(mouse_x, mouse_y);
	}
	B2_unlock_mutex(lock);
}
