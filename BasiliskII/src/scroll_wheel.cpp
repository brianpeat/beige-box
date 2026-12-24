/*
 *  scroll_wheel.cpp - Beige Box: the host's scroll wheel or trackpad moves the
 *                     old Mac's scroll bars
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
 *  Old programs don't know about scroll wheels, but they do know what to do when
 *  somebody clicks a scroll bar's arrow: they call TrackControl(), which calls the
 *  program's own scrolling routine for as long as the mouse button is down. So:
 *
 *   1. When there's something to scroll, our GetNextEvent filter (see video.cpp)
 *      looks for a scroll bar in the active window, under the pointer, and posts
 *      a click on its arrow.
 *   2. When the program gets that click, the filter puts our own TrackControl() and
 *      GetMouse() in place (in the slot ROM), until the program asks for the next
 *      event.
 *   3. That TrackControl() calls the program's scrolling routine as many times as
 *      there are lines to scroll, instead of following the mouse. GetMouse() says
 *      the pointer is on the arrow: Open dialogs go by that, not by the event.
 */

#include <algorithm>
#include <atomic>

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "slot_rom.h"
#include "scroll_wheel.h"

#define DEBUG 0
#include "debug.h"

// Low memory
static const uint32 MBState = 0x172;			// Mouse button (bit 7 clear = down)
static const uint32 Mouse = 0x830;				// Pointer (v, h)
static const uint32 WindowList = 0x9d6;
static const uint32 TrackControlTrap = 0xe00 + 0x168 * 4;	// Their places in the trap table
static const uint32 GetMouseTrap = 0xe00 + 0x172 * 4;

// Part codes
static const int inUpButton = 20, inDownButton = 21;

static const int MAX_WAITING = 40;				// Lines; more is dropped, so scrolling stops when you do
static const int MAX_AT_ONCE = 8;				// Lines per click
static const int CLICK_TIMEOUT = 60;			// Ticks until we give up on a click

struct mac_rect { int top, left, bottom, right; };

static std::atomic<int> waiting_v(0), waiting_h(0);	// Lines to scroll (positive = down, right)

static std::atomic<int> pointer_v(-1), pointer_h(-1);	// The host's pointer, if the old Mac's isn't following it

static struct {
	bool posted;		// Waiting for the program to get it
	int age;			// Ticks since then
	bool vertical;
	uint32 where;		// Point on the arrow (global)
	uint32 control;		// The scroll bar (ControlHandle)
	int part;			// Which arrow
	bool sure;			// We know where the scroll bar is on the screen
	uint32 window;
	int corner_v, corner_h;	// The window's corner (global)
} click;

/*
 *  A scroll bar's place is given in its window's own coordinates, and programs can
 *  move those about (SetOrigin). Some leave them moved after drawing and only put
 *  them right when they look at a click (iCab does, for each frame of a page). When
 *  one tells TrackControl() where it was clicked, we know where it really is.
 */
static struct {
	uint32 window, control;
	mac_rect bar;		// contrlRect
	int v, h;			// Its coordinates' origin, from the window's corner
} known[8];
static int next_known = 0;
static int misses = 0;							// Clicks in a row that didn't reach a scroll bar

static bool our_traps = false;					// Ours are in place
static uint32 next_track_control = 0;			// What was there before
static uint32 next_get_mouse = 0;


/*
 *  Host side
 */

static void add_lines(std::atomic<int> &waiting, int lines)
{
	int before = waiting, after;
	do {
		after = (before < 0) != (lines < 0) ? lines : before + lines;	// Changed direction: forget the rest
		after = std::max(-MAX_WAITING, std::min(MAX_WAITING, after));
	} while (!waiting.compare_exchange_weak(before, after));
}

void ScrollWheel(int down, int right)
{
	if (down)
		add_lines(waiting_v, down);
	if (right)
		add_lines(waiting_h, right);
}

// Scroll what's here, instead of under the old Mac's own pointer (-1 = under that)
void ScrollPointer(int x, int y)
{
	pointer_h = x;
	pointer_v = y;
}

bool ScrollPending(void)
{
	return waiting_v != 0 || waiting_h != 0;
}

// Called 60 times a second
void ScrollTick(void)
{
	if (click.posted && ++click.age > CLICK_TIMEOUT)
		click.posted = false;
}

// The old Mac restarted
void ScrollReset(void)
{
	waiting_v = waiting_h = 0;
	click.posted = false;
	click.control = 0;
	memset(known, 0, sizeof(known));
	misses = 0;
	our_traps = false;
	next_track_control = next_get_mouse = 0;
}


/*
 *  Old Mac's side: finding the scroll bar
 */

static mac_rect read_rect(uint32 p)
{
	const mac_rect r = {(int16)ReadMacInt16(p), (int16)ReadMacInt16(p + 2), (int16)ReadMacInt16(p + 4), (int16)ReadMacInt16(p + 6)};
	return r;
}

static bool in_rect(const mac_rect &r, int v, int h)
{
	return v >= r.top && v < r.bottom && h >= r.left && h < r.right;
}

// Where a window's own coordinates start on the screen
static void window_origin(uint32 window, int &v, int &h)
{
	// portBits.bounds, or the same in a color port's PixMap
	uint32 bounds = window + 8;
	if ((ReadMacInt16(window + 6) & 0xc000) == 0xc000)
		bounds = ReadMacInt32(ReadMacInt32(window + 2)) + 6;
	v = -(int16)ReadMacInt16(bounds);
	h = -(int16)ReadMacInt16(bounds + 2);
}

// Smallest rectangle around a window, with its frame (global)
static mac_rect window_bounds(uint32 window)
{
	const mac_rect none = {0, 0, 0, 0};
	const uint32 region = ReadMacInt32(window + 114);	// strucRgn
	return region && ReadMacInt32(region) ? read_rect(ReadMacInt32(region) + 2) : none;
}

// Would a click here go to this window: is it inside, and not covered by one in front?
static bool reachable(uint32 window, int v, int h)
{
	if (!in_rect(window_bounds(window), v, h))
		return false;
	int n = 0;
	for (uint32 w = ReadMacInt32(WindowList); w && w != window && n < 200; w = ReadMacInt32(w + 144), n++)
		if (ReadMacInt8(w + 110) && in_rect(window_bounds(w), v, h))
			return false;
	return true;
}

// Which part of a control is at this point (local)?
static int test_control(const M68kRegisters *r, uint32 window, uint32 control, int v, int h)
{
	M68kRegisters q = *r;
	q.a[2] = control;
	q.a[3] = window;
	q.d[3] = (uint32)(uint16)v << 16 | (uint16)h;
	Execute68k(SlotROMTestControlProc, &q);
	return (int16)q.d[3];
}

static bool same_rect(const mac_rect &a, const mac_rect &b)
{
	return a.top == b.top && a.left == b.left && a.bottom == b.bottom && a.right == b.right;
}

static int find_known(uint32 control, const mac_rect &bar)
{
	for (int i = 0; i < 8; i++)
		if (known[i].control == control && same_rect(known[i].bar, bar))
			return i;
	return -1;
}

// Set up the click at this point (global), if that would reach the window
static bool aim(uint32 window, int v, int h)
{
	click.where = (uint32)(uint16)v << 16 | (uint16)h;
	return reachable(window, v, h);
}

// Set up the click on the arrow of a control; false if it isn't a scroll bar in use.
// Themes can draw both arrows at either end, so try a few places.
static bool aim_at_arrow(const M68kRegisters *r, uint32 window, const mac_rect &bar, int origin_v, int origin_h)
{
	const int length = click.vertical ? bar.bottom - bar.top : bar.right - bar.left;
	for (int i = 0; i < 8; i++) {
		const int from_end = 6 + i / 2 * 7;
		if (from_end * 2 > length)
			break;
		const bool at_far_end = (click.part == inDownButton) != ((i & 1) != 0);
		const int along = at_far_end ? length - from_end : from_end;
		const int v = click.vertical ? bar.top + along : (bar.top + bar.bottom) / 2;
		const int h = click.vertical ? (bar.left + bar.right) / 2 : bar.left + along;
		if (test_control(r, window, click.control, v, h) == click.part && aim(window, v + origin_v, h + origin_h))
			return true;
	}
	return false;
}

static void get_pointer(int &v, int &h)
{
	v = pointer_v;
	h = pointer_h;
	if (v < 0 || h < 0) {
		v = (int16)ReadMacInt16(Mouse);
		h = (int16)ReadMacInt16(Mouse + 2);
	}
}

// Set up the click for a control
static bool aim_at_control(const M68kRegisters *r, uint32 window, uint32 control, const mac_rect &bar, bool vertical, bool forward)
{
	int origin_v, origin_h;
	window_origin(window, origin_v, origin_h);
	const int moved_v = (int16)ReadMacInt16(window + 16), moved_h = (int16)ReadMacInt16(window + 18);	// portRect
	int mouse_v, mouse_h;
	get_pointer(mouse_v, mouse_h);
	click.vertical = vertical;
	click.window = window;
	click.control = control;
	click.part = forward ? inDownButton : inUpButton;
	click.corner_v = origin_v + moved_v;
	click.corner_h = origin_h + moved_h;

	const int k = find_known(control, bar);
	click.sure = k >= 0 || (moved_v == 0 && moved_h == 0);
	if (k >= 0)
		return aim_at_arrow(r, window, bar, click.corner_v + known[k].v, click.corner_h + known[k].h);
	if (click.sure)
		return aim_at_arrow(r, window, bar, origin_v, origin_h);

	// Not sure where it is. First try the coordinates of another scroll bar in the
	// window. Then those the window has now, and its corner; anywhere on the scroll
	// bar will do, and it's beside (or below) the pointer.
	for (; misses < 5; misses++) {
		if (misses == 0) {
			for (int i = 0; i < 8; i++)
				if (known[i].control && known[i].window == window && aim_at_arrow(r, window, bar, click.corner_v + known[i].v, click.corner_h + known[i].h))
					return true;
			continue;
		}
		const int from_v = misses < 3 ? origin_v : click.corner_v, from_h = misses < 3 ? origin_h : click.corner_h;
		if (misses & 1) {
			if (aim_at_arrow(r, window, bar, from_v, from_h))
				return true;
		} else if (vertical ? aim(window, mouse_v, (bar.left + bar.right) / 2 + from_h) : aim(window, (bar.top + bar.bottom) / 2 + from_v, mouse_h))
			return true;
	}
	misses = 0;
	return false;
}

// Find the scroll bar to use: in the active window, if the pointer is over it, the
// one that belongs to what's under the pointer
static bool find_scroll_bar(const M68kRegisters *r, bool vertical, bool forward)
{
	int mouse_v, mouse_h;
	get_pointer(mouse_v, mouse_h);
	int n = 0;
	for (uint32 w = ReadMacInt32(WindowList); w && n < 200; w = ReadMacInt32(w + 144), n++) {
		if (!ReadMacInt8(w + 110) || !in_rect(window_bounds(w), mouse_v, mouse_h))
			continue;		// Not visible, or elsewhere
		if (!ReadMacInt8(w + 111))
			return false;	// The window under the pointer isn't active: a click would bring it forward

		int origin_v, origin_h;
		window_origin(w, origin_v, origin_h);
		const int corner_v = origin_v + (int16)ReadMacInt16(w + 16), corner_h = origin_h + (int16)ReadMacInt16(w + 18);	// portRect

		// Nearest first: a scroll bar is next to, and as long as, what it scrolls
		uint32 tried[32];
		int tries = 0;
		while (tries < 32) {
			uint32 best = 0;
			mac_rect best_bar = {0, 0, 0, 0};
			int best_distance = 0, m = 0;
			for (uint32 c = ReadMacInt32(w + 140); c && m < 200; c = ReadMacInt32(ReadMacInt32(c)), m++) {
				const uint32 p = ReadMacInt32(c);
				const mac_rect bar = read_rect(p + 8);
				const int height = bar.bottom - bar.top, width = bar.right - bar.left;
				if (!ReadMacInt8(p + 16) || ReadMacInt8(p + 17) >= 254)
					continue;	// Hidden or dimmed
				if (vertical ? height < 32 || width > 24 || height < width : width < 32 || height > 24 || width < height)
					continue;	// Wrong shape
				if ((int16)ReadMacInt16(p + 22) <= (int16)ReadMacInt16(p + 20))
					continue;	// Nothing to scroll
				bool done = false;
				for (int i = 0; i < tries; i++)
					done |= tried[i] == c;
				if (done)
					continue;
				const int k = find_known(c, bar);
				const int bar_v = k >= 0 ? corner_v + known[k].v : origin_v, bar_h = k >= 0 ? corner_h + known[k].h : origin_h;
				const int from = vertical ? bar.top + bar_v : bar.left + bar_h;
				const int to = vertical ? bar.bottom + bar_v : bar.right + bar_h;
				const int along = vertical ? mouse_v : mouse_h;
				const int across = vertical ? bar.right + bar_h - mouse_h : bar.bottom + bar_v - mouse_v;
				int distance = across >= 0 ? across : 5000 - across;	// Scroll bars are at the right or bottom
				if (along < from || along >= to)
					distance += 20000;
				if (best == 0 || distance < best_distance) {
					best = c;
					best_bar = bar;
					best_distance = distance;
				}
			}
			if (best == 0)
				break;
			if (aim_at_control(r, w, best, best_bar, vertical, forward))
				return true;
			tried[tries++] = best;
		}
		return false;
	}
	return false;
}


// Put our TrackControl() and GetMouse() in place, or the old ones back
static void set_traps(bool ours)
{
	if (ours == our_traps)
		return;
	our_traps = ours;
	if (ours) {
		next_track_control = ReadMacInt32(TrackControlTrap);
		next_get_mouse = ReadMacInt32(GetMouseTrap);
		WriteMacInt32(TrackControlTrap, SlotROMTrackControl);
		WriteMacInt32(GetMouseTrap, SlotROMGetMouse);
	} else {
		if (ReadMacInt32(TrackControlTrap) == SlotROMTrackControl)
			WriteMacInt32(TrackControlTrap, next_track_control);
		if (ReadMacInt32(GetMouseTrap) == SlotROMGetMouse)
			WriteMacInt32(GetMouseTrap, next_get_mouse);
	}
}


// The program got the click but didn't call TrackControl()
static void click_missed(void)
{
	std::atomic<int> &waiting = click.vertical ? waiting_v : waiting_h;
	const uint32 p = ReadMacInt32(click.control);
	const int k = p ? find_known(click.control, read_rect(p + 8)) : -1;
	if (k >= 0)
		known[k].control = 0;		// It isn't there any more
	else if (!click.sure)
		misses++;
	else if (waiting != 0)
		waiting += waiting > 0 ? -1 : 1;	// It must have its own way to follow the mouse, and scrolled once
}


/*
 *  Called by our GetNextEvent filter (a1 = the event record)
 */

void ScrollGNEFilter(const M68kRegisters *r)
{
	// The program is asking for its next event, so it's done with our click
	set_traps(false);

	// Here's our click (more than once if the program peeks at it first)
	const uint32 event = r->a[1];
	if (click.control && ReadMacInt16(event) == 1 && ReadMacInt32(event + 10) == click.where) {	// mouseDown
		click.posted = false;
		set_traps(true);
		return;
	}
	if (click.posted)
		return;
	if (click.control)
		click_missed();
	click.control = 0;

	if (!ScrollPending() || (ReadMacInt8(MBState) & 0x80) == 0)
		return;
	const bool vertical = waiting_v != 0;
	std::atomic<int> &waiting = vertical ? waiting_v : waiting_h;
	if (!find_scroll_bar(r, vertical, waiting > 0)) {
		waiting = 0;
		return;
	}
	M68kRegisters q;
	q.a[0] = 1;							// mouseDown
	q.d[0] = 0;
	Execute68kTrap(0xa12f, &q);			// PPostEvent()
	if ((int16)q.d[0] != 0 || q.a[0] == 0) {
		waiting = 0;
		return;
	}
	WriteMacInt32(q.a[0] + 16, click.where);	// evtQWhere
	WriteMacInt16(q.a[0] + 20, 0);				// evtQModifiers
	click.posted = true;
	click.age = 0;
}


/*
 *  Called by our TrackControl(). Stack: return address, actionProc, startPt,
 *  theControl, result.
 *  Returns d0 = how many times to call the scrolling routine (0 = not our click,
 *  go on to the old TrackControl), d1 = part code, a0 = routine to call or go on to
 */

void ScrollTrackControl(M68kRegisters *r)
{
	r->d[0] = 0;
	r->a[0] = next_track_control;
	const uint32 control = ReadMacInt32(r->a[7] + 12);
	if (click.control == 0 || control != click.control)
		return;
	click.control = 0;
	misses = 0;

	// Now we know where the scroll bar really is
	const int start_v = (int16)ReadMacInt16(r->a[7] + 8), start_h = (int16)ReadMacInt16(r->a[7] + 10);
	const mac_rect bar = read_rect(ReadMacInt32(control) + 8);
	if (!click.sure && in_rect(bar, start_v, start_h)) {
		known[next_known].window = click.window;
		known[next_known].control = control;
		known[next_known].bar = bar;
		known[next_known].v = (int16)(click.where >> 16) - start_v - click.corner_v;
		known[next_known].h = (int16)click.where - start_h - click.corner_h;
		next_known = (next_known + 1) & 7;
	}

	std::atomic<int> &waiting = click.vertical ? waiting_v : waiting_h;
	const int left = waiting, sign = left < 0 ? -1 : 1;
	uint32 action = ReadMacInt32(r->a[7] + 4);
	if (action == 0xffffffff)
		action = ReadMacInt32(ReadMacInt32(control) + 32);	// contrlAction
	if (action == 0xffffffff)
		action = 0;
	// Without a routine, the program scrolls once by itself, when we return
	const int lines = action ? std::max(1, std::min(left * sign, MAX_AT_ONCE)) : 1;
	if (left)
		waiting -= std::min(lines, left * sign) * sign;
	r->d[0] = lines;
	r->d[1] = click.part;
	r->a[0] = action;
}


/*
 *  Called by our GetMouse(). Stack: return address, address of the result.
 *  Returns d0 = 0 to go on to the old GetMouse at a0
 */

void ScrollGetMouse(M68kRegisters *r)
{
	r->d[0] = 0;
	r->a[0] = next_get_mouse;
	const uint32 port = ReadMacInt32(ReadMacInt32(r->a[5]));	// QuickDraw's thePort
	if (!our_traps || port == 0)
		return;
	int origin_v, origin_h;
	window_origin(port, origin_v, origin_h);
	const uint32 result = ReadMacInt32(r->a[7] + 4);
	WriteMacInt16(result, (int16)(click.where >> 16) - origin_v);
	WriteMacInt16(result + 2, (int16)click.where - origin_h);
	r->d[0] = 1;
}
