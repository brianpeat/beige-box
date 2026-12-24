/*
 *  host_menus.cpp - Beige Box: the old program's menus in the host's menu bar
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
 *  The Menu Manager keeps the menus of the program that's running in a list, with
 *  the text of their items, so copying them is easy. But most programs only enable
 *  and check their items when somebody clicks the menu bar, just before they call
 *  MenuSelect(). So we send the program a click in the menu bar, and when it calls
 *  MenuSelect(), which is ours (see sticky_menus.cpp), its menus are up to date.
 *  We answer that nothing was chosen, or with the item chosen in the host's menu.
 */

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "slot_rom.h"
#include "modern_look.h"
#include "host_menus.h"

#define DEBUG 0
#include "debug.h"

using std::string;
using std::vector;

// Low memory globals
static const uint32 CurApName = 0x910;
static const uint32 WindowList = 0x9d6;
static const uint32 MenuList = 0xa1c;

static const int CLICK_V = 3, CLICK_H = 4;		// Our clicks are at this point of the menu bar
static const int CLICK_TIMEOUT = 90;			// Ticks
static const int LOOK_INTERVAL = 15;

enum { NOTHING, REFRESH, CHOOSE };

static bool wanted = false;
static int pending = NOTHING;		// Asked for, but not clicked yet
static int clicked = NOTHING;		// Waiting for the program to call MenuSelect()
static int clicked_ticks = 0, ticks = 0, looked_at = 0;
static int chosen_id = 0, chosen_item = 0;
static bool modal = false;			// A dialog is in front that wants no clicks elsewhere
static uint32 block = 0;			// 16 bytes for two process serial numbers

static vector<host_menu> menus, submenus;
static string last_seen;
static int changes = 0;


static uint32 read_pointer(uint32 addr)
{
	const uint32 p = ReadMacInt32(addr);
	return (p & 1) || p >= RAMSize ? 0 : p;
}

static string read_string(uint32 p)
{
	string s;
	const int len = ReadMacInt8(p);
	for (int i = 1; i <= len; i++)
		if (ReadMacInt8(p + i))			// Names of desk accessories start with a 0
			s += (char)ReadMacInt8(p + i);
	return s;
}


/*
 *  Copy the menus of the running program
 */

static bool read_menu(uint32 handle, host_menu &m)
{
	const uint32 p = handle && !(handle & 1) && handle < RAMSize ? read_pointer(handle) : 0;
	if (p == 0)
		return false;
	m.id = (int16)ReadMacInt16(p);
	const uint32 flags = ReadMacInt32(p + 10);
	m.enabled = flags & 1;
	// The system's own menu routine starts with a call to our slot ROM (see modern_look.cpp)
	const uint32 proc_handle = read_pointer(p + 6), proc = proc_handle ? read_pointer(proc_handle) : 0;
	m.custom = !(proc && ReadMacInt16(proc) == 0x4eb9 && ReadMacInt32(proc + 2) == SlotROMLookProcs[LOOK_MENU]);
	m.title = read_string(p + 14);
	m.items.clear();
	uint32 q = p + 15 + ReadMacInt8(p + 14);
	for (int i = 1; i < 256 && ReadMacInt8(q); i++) {
		host_menu_item item;
		item.text = read_string(q);
		q += 1 + ReadMacInt8(q);
		q++;									// Icon
		item.key = ReadMacInt8(q++);
		item.mark = ReadMacInt8(q++);
		item.style = ReadMacInt8(q++);
		item.submenu = 0;
		if (item.key == 0x1b) {
			item.submenu = item.mark;
			item.key = item.mark = 0;
		} else if (item.key < 0x20)
			item.key = 0;
		item.separator = item.text[0] == '-';
		item.enabled = m.enabled && !item.separator && (i > 31 || (flags >> i & 1));
		m.items.push_back(item);
	}
	return true;
}

static void describe(string &s, const vector<host_menu> &list)
{
	char n[64];
	for (size_t i = 0; i < list.size(); i++) {
		const host_menu &m = list[i];
		snprintf(n, sizeof(n), "\n%d %d %d ", m.id, m.enabled, m.custom);
		s += n + m.title;
		for (size_t j = 0; j < m.items.size(); j++) {
			const host_menu_item &t = m.items[j];
			snprintf(n, sizeof(n), "\n\t%d %d %d %d %d ", t.enabled, t.mark, t.key, t.style, t.submenu);
			s += n + t.text;
		}
	}
}

static void read_menus(void)
{
	const uint32 handle = read_pointer(MenuList), list = handle ? read_pointer(handle) : 0;
	if (list == 0)
		return;
	vector<host_menu> bar, sub;
	const int last = ReadMacInt16(list);			// Offset of the last menu
	host_menu m;
	for (int at = 6; at <= last && at < 6 * 100; at += 6)
		if (read_menu(ReadMacInt32(list + at), m)) {
			if (m.id == -16489 || (m.title.size() == 5 && m.title[0] == 1 && at == last))
				m.title = read_string(CurApName);	// The list of programs has an icon for a title
			else if (m.id == -16490)
				m.title = "Help";
			bar.push_back(m);
		}
	if (last % 6 == 0) {
		const uint32 hier = list + last + 6;		// Submenus: offset of the last one, a word, then the same
		const int hier_last = ReadMacInt16(hier);
		for (int at = 6; at <= hier_last && at < 6 * 200; at += 6)
			if (read_menu(ReadMacInt32(hier + at), m))
				sub.push_back(m);
	}
	string seen = read_string(CurApName);
	describe(seen, bar);
	describe(seen, sub);
	if (seen == last_seen)
		return;
	last_seen = seen;
	menus.swap(bar);
	submenus.swap(sub);
	changes++;
}

const vector<host_menu> &HostMenus(void)
{
	return menus;
}

const host_menu *HostMenuWithID(int id)
{
	for (size_t i = 0; i < submenus.size(); i++)
		if (submenus[i].id == id)
			return &submenus[i];
	for (size_t i = 0; i < menus.size(); i++)
		if (menus[i].id == id)
			return &menus[i];
	return NULL;
}

int HostMenusChanges(void)
{
	return changes;
}


/*
 *  Requests from the host's side
 */

void HostMenusSet(bool on)
{
	if (wanted && !on) {
		menus.clear();
		submenus.clear();
		last_seen.clear();
		pending = NOTHING;
		changes++;
	}
	wanted = on;
}

void HostMenusReset(void)
{
	HostMenusSet(false);
	clicked = NOTHING;
	block = 0;
	modal = false;
}

void HostMenusRefresh(void)
{
	if (wanted && pending == NOTHING && clicked == NOTHING && !modal)
		pending = REFRESH;
}

void HostMenusChoose(int id, int item)
{
	if (!wanted)
		return;
	chosen_id = id;
	chosen_item = item;
	pending = CHOOSE;
}

void HostMenusTick(void)
{
	ticks++;
	if (clicked != NOTHING && ticks - clicked_ticks > CLICK_TIMEOUT)
		clicked = NOTHING;
	if (pending == NOTHING || clicked != NOTHING)
		return;
	M68kRegisters r;
	memset(&r, 0, sizeof(r));
	r.a[0] = 1;							// mouseDown
	Execute68kTrap(0xa12f, &r);			// PPostEvent()
	if ((int16)r.d[0] == 0 && r.a[0]) {
		WriteMacInt16(r.a[0] + 16, CLICK_V);
		WriteMacInt16(r.a[0] + 18, CLICK_H);
		clicked = pending;
		clicked_ticks = ticks;
	}
	pending = NOTHING;
}


/*
 *  In the old Mac's programs
 */

// Is the program that's running the one in front?
static bool in_front(const M68kRegisters *caller)
{
	M68kRegisters q;
	if (block == 0) {
		memset(&q, 0, sizeof(q));
		q.d[0] = 16;
		Execute68kTrap(0xa71e, &q);		// NewPtrSysClear()
		block = q.a[0];
		if (block == 0)
			return false;
	}
	q = *caller;
	q.a[2] = block;
	Execute68k(SlotROMFrontProc, &q);
	return ReadMacInt32(block) == ReadMacInt32(block + 8) && ReadMacInt32(block + 4) == ReadMacInt32(block + 12);
}

static bool modal_in_front(const M68kRegisters *caller)
{
	uint32 w = read_pointer(WindowList);
	for (int i = 0; w && !ReadMacInt8(w + 110) && i < 200; i++)
		w = read_pointer(w + 144);
	if (w == 0 || ReadMacInt16(w + 108) != 2)		// Not a dialog
		return false;
	M68kRegisters q = *caller;
	q.a[2] = w;
	Execute68k(SlotROMWindowVariantProc, &q);
	const int variant = q.d[0] & 15;
	return variant == 1 || variant == 5;
}

void HostMenusGNEFilter(const M68kRegisters *r)
{
	if (!wanted || ticks - looked_at < LOOK_INTERVAL)
		return;
	if (!in_front(r))
		return;
	looked_at = ticks;
	modal = modal_in_front(r);
	read_menus();
}

bool HostMenusSelect(M68kRegisters *r)
{
	const uint32 where = ReadMacInt32(r->a[7] + 4);
	if (where != (uint32)(CLICK_V << 16 | CLICK_H) || clicked == NOTHING)
		return false;
	const int what = clicked;
	clicked = NOTHING;
	r->d[0] = 0;
	if (what == CHOOSE) {
		const uint32 result = (uint32)(chosen_id & 0xffff) << 16 | (chosen_item & 0xffff);
		if (chosen_id >= 0)
			r->d[0] = result;
		else {
			// One of the system's menus; programs aren't told
			M68kRegisters q = *r;
			q.d[0] = result;
			Execute68k(SlotROMSystemMenuProc, &q);
		}
	} else
		read_menus();
	return true;
}
