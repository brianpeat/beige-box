/*
 *  guest_drives.cpp - The drives on the old Mac's desktop, as seen from the host
 *
 *  For Coherence mode, which shows them as icons on the host's desktop and
 *  leaves out the old Mac's own. Reads the list of mounted volumes, finds their
 *  icons on the old Mac's screen, and works out which part of its desktop isn't
 *  covered.
 *
 *  Where to find the uncovered desktop (the visRgn of DeskPort) and the open
 *  menus (MBSaveLoc) was learned from zydeco's "rootless" version of Basilisk II.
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
 */

#include <algorithm>
#include <mutex>

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "extfs.h"
#include "extfs_defs.h"
#include "disk.h"
#include "slot_rom.h"
#include "guest_drives.h"

using std::string;
using std::vector;

// Low memory globals
static const uint32 VCBQHdr = 0x356;
static const uint32 DeskPort = 0x9e2;
static const uint32 MBSaveLoc = 0xb5c;

static const int MAX_VOLUMES = 64;

static vector<guest_drive> drives;
static int drive_changes = 0;

struct drive_icon {
	guest_rect icon, name;
};
static vector<drive_icon> found_icons;
static vector<guest_rect> icon_areas;	// The same, as a list of rectangles
static int icon_changes = 0;

struct open_menu {
	uint16 offset;						// Of its entry in the saved bits
	guest_rect rect;
};
static vector<open_menu> open_menus;	// The menu that's open, and its submenus

static int ticks = 0;

// Follow a pointer in the old Mac's memory (0 if it can't be one)
static uint32 read_pointer(uint32 addr)
{
	const uint32 p = ReadMacInt32(addr);
	return (p & 1) || p >= RAMSize ? 0 : p;
}


/*
 *  The list of drives
 */

static void find_drives(void)
{
	vector<guest_drive> found;
	uint32 vcb = read_pointer(VCBQHdr + qHead);
	for (int i = 0; vcb && i < MAX_VOLUMES; i++, vcb = read_pointer(vcb + qLink)) {
		guest_drive d;
		const int number = (int16)ReadMacInt16(vcb + vcbDrvNum);	// 0 = ejected
		d.shared = number && ExtFSIsVolume(vcb);
		d.volume = (int16)ReadMacInt16(vcb + vcbVRefNum);
		if (d.shared) {
			const char *root = ExtFSRootPath();
			d.path = root ? root : "";
		} else if (number)
			d.path = DiskImagePath(number);
		if (d.path.empty())
			continue;
		const int len = std::min((int)ReadMacInt8(vcb + vcbVN), 27);
		for (int c = 1; c <= len; c++)
			d.name += (char)ReadMacInt8(vcb + vcbVN + c);
		found.push_back(d);
	}
	if (!(found == drives)) {
		drives.swap(found);
		drive_changes++;
	}
}


/*
 *  What covers the desktop
 */

static void clear_rect(const guest_rect &r, vector<uint8> &visible, const guest_rect &hole)
{
	const int left = std::max(hole.x, r.x), right = std::min(hole.x + hole.w, r.x + r.w);
	const int top = std::max(hole.y, r.y), bottom = std::min(hole.y + hole.h, r.y + r.h);
	for (int y = top; y < bottom; y++)
		for (int x = left; x < right; x++)
			visible[(y - r.y) * r.w + x - r.x] = 0;
}

// Menus are drawn over everything without telling the windows below. The Menu
// Manager only says where the newest one is, so remember the ones before it.
// Returns true if a menu closed.
static bool track_menus(void)
{
	bool closed = false;
	const uint32 handle = read_pointer(MBSaveLoc);
	const uint32 saved = handle ? read_pointer(handle) : 0;
	const uint16 offset = saved ? ReadMacInt16(saved) : 0;
	while (!open_menus.empty() && open_menus.back().offset > offset) {
		open_menus.pop_back();
		closed = true;
	}
	if (offset == 0)
		return closed;
	const int top = (int16)ReadMacInt16(saved + offset), left = (int16)ReadMacInt16(saved + offset + 2);
	const int bottom = (int16)ReadMacInt16(saved + offset + 4), right = (int16)ReadMacInt16(saved + offset + 6);
	open_menu m;
	m.offset = offset;
	m.rect.x = left - 1;				// With its frame and shadow
	m.rect.y = top - 1;
	m.rect.w = right - left + 3;
	m.rect.h = bottom - top + 3;
	if (!open_menus.empty() && open_menus.back().offset == offset) {
		if (open_menus.back().rect.x != m.rect.x || open_menus.back().rect.y != m.rect.y)
			closed = true;			// Moved on to the menu next to it
		open_menus.back() = m;
	} else
		open_menus.push_back(m);
	return closed;
}

void GuestDesktopVisible(const guest_rect &r, vector<uint8> &visible)
{
	visible.assign(r.w * r.h, 0);

	const uint32 port = read_pointer(DeskPort);
	const uint32 handle = port ? read_pointer(port + 0x18) : 0;		// visRgn
	const uint32 region = handle ? read_pointer(handle) : 0;
	if (region == 0)
		return;
	const int size = ReadMacInt16(region);
	const int top = (int16)ReadMacInt16(region + 2), left = (int16)ReadMacInt16(region + 4);
	const int bottom = (int16)ReadMacInt16(region + 6), right = (int16)ReadMacInt16(region + 8);

	// A region is its bounds and, unless it's a rectangle, for each line where
	// something changes the columns at which it goes from outside to inside or back
	vector<uint8> flips(r.w + 1, 0);		// Column 0 stands for everything up to r.x
	uint32 p = region + 10;
	const uint32 end = region + size;
	for (int y = top; y < std::min(bottom, r.y + r.h); y++) {
		if (size > 10 && p < end && (int16)ReadMacInt16(p) == y) {
			for (p += 2; p < end; p += 2) {
				const int x = (int16)ReadMacInt16(p);
				if (x == 0x7fff) {
					p += 2;
					break;
				}
				if (x < r.x + r.w)
					flips[std::max(x - r.x, 0)] ^= 1;
			}
		}
		if (y < r.y)
			continue;
		uint8 inside = 0;
		for (int x = 0; x < r.w; x++) {
			inside ^= flips[x];
			visible[(y - r.y) * r.w + x] = size > 10 ? inside : (r.x + x >= left && r.x + x < right);
		}
	}

	if (track_menus())
		icon_changes++;
	for (size_t i = 0; i < open_menus.size(); i++)
		clear_rect(r, visible, open_menus[i].rect);
}


/*
 *  The old Mac's own icons for the drives
 *
 *  The Finder keeps their positions to itself, but they're easy to recognize:
 *  DiskIcon and ExtFSIcon are both a flat box, 32 by 10 pixels, with a black
 *  outline and the corners left out. The outline is the same when the icon is
 *  selected or its window is open. The name is in a box of its own below.
 */

static const int ICON_WIDTH = 32, ICON_HEIGHT = 10;
static const uint32 COLOR_MASK = 0xffffff00;	// A pixel is x, red, green, blue in memory
static const uint32 BLACK = 0;

static inline uint32 pixel(const guest_screen &s, int x, int y)
{
	return ((const uint32 *)(s.pixels + y * s.pitch))[x] & COLOR_MASK;
}

static bool inside(const guest_rect &r, int x, int y)
{
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h;
}

// Is there a drive icon here, as far as can be seen?
static bool is_drive_icon(const guest_screen &s, const guest_rect &r, bool all_of_it)
{
	if (r.x < 0 || r.y < 0 || r.x + r.w > s.w || r.y + r.h > s.h)
		return false;
	vector<uint8> visible;
	GuestDesktopVisible(r, visible);
	for (int y = 0; y < r.h; y++)
		for (int x = 0; x < r.w; x++) {
			const bool side = x == 0 || x == r.w - 1, end = y == 0 || y == r.h - 1;
			if (!side && !end)
				continue;
			if (!visible[y * r.w + x] || inside(s.cursor, r.x + x, r.y + y)) {
				if (all_of_it)
					return false;
				continue;
			}
			const bool black = pixel(s, r.x + x, r.y + y) == BLACK;
			if (black == (side && end))		// Black everywhere but in the corners
				return false;
		}
	return true;
}

// The box with the name: starts within a few lines of the icon, and is solid
static guest_rect name_below(const guest_screen &s, const guest_rect &icon)
{
	const int middle = icon.x + icon.w / 2;
	int top = icon.y + icon.h;
	const int lowest = std::min(top + 6, s.h);
	while (top < lowest && pixel(s, middle, top) == s.desktop)
		top++;
	guest_rect r = {middle, top, 0, 0};
	if (top == lowest)
		return r;
	int left = middle, right = middle, bottom = top;
	while (left > 0 && middle - left < 120 && pixel(s, left - 1, top) != s.desktop)
		left--;
	while (right < s.w && right - middle < 120 && pixel(s, right, top) != s.desktop)
		right++;
	while (bottom < s.h && bottom - top < 20 && pixel(s, left, bottom) != s.desktop)
		bottom++;
	r.x = left;
	r.w = right - left;
	r.h = bottom - top;
	return r;
}

static void find_icons(const guest_screen &s, bool search)
{
	bool changed = false;

	// Are the ones we know still there?
	for (size_t i = found_icons.size(); i-- > 0; )
		if (!is_drive_icon(s, found_icons[i].icon, false)) {
			found_icons.erase(found_icons.begin() + i);
			changed = true;
		}

	// Look for a black line as long as the top of an icon
	for (int y = 0; search && y + ICON_HEIGHT <= s.h; y++) {
		int length = 0;
		for (int x = 0; x < s.w; x++) {
			if (pixel(s, x, y) == BLACK) {
				length++;
				continue;
			}
			if (length == ICON_WIDTH - 2) {
				const guest_rect r = {x - ICON_WIDTH + 1, y, ICON_WIDTH, ICON_HEIGHT};
				bool known = false;
				for (size_t i = 0; i < found_icons.size(); i++)
					known = known || (found_icons[i].icon.x == r.x && found_icons[i].icon.y == r.y);
				if (!known && is_drive_icon(s, r, true)) {
					const drive_icon icon = {r, name_below(s, r)};
					found_icons.push_back(icon);
					changed = true;
				}
			}
			length = 0;
		}
	}

	if (changed) {
		icon_areas.clear();
		for (size_t i = 0; i < found_icons.size(); i++) {
			icon_areas.push_back(found_icons[i].icon);
			icon_areas.push_back(found_icons[i].name);
		}
		icon_changes++;
	}
}


/*
 *  Opening a drive in the old Mac's Finder, with an Apple Event ("open documents")
 *
 *  The Finder sends it to itself: programs that don't know about Apple Events
 *  can't send any, and one of those may be in front. That one only brings the
 *  Finder forward, which otherwise might not get a turn.
 */

static const uint32 CurApName = 0x910;
static const uint32 FinderName = 0x2e0;
static const int OPEN_TIMEOUT = 5 * 60;			// Ticks to wait for the Finder
static const int OPEN_FILE_TIMEOUT = 5 * 60 * 60;	// The same, if the old Mac may still be starting up
static const int FINDER_RETRY = 2 * 60;

static std::mutex open_lock;
static guest_drive open_drive;					// The one to open
static vector<string> open_path;				// Or this file: volume, folders, name (MacRoman)
static int open_ticks = 0;						// Time left (0 = nothing to open)
static bool finder_called = false;				// We've brought the Finder forward for it

void GuestDriveOpen(const guest_drive &drive)
{
	std::lock_guard<std::mutex> lock(open_lock);
	open_drive = drive;
	open_path.clear();
	open_ticks = OPEN_TIMEOUT;
	finder_called = false;
}

void GuestFileOpen(const vector<string> &path)
{
	if (path.size() < 2)
		return;
	std::lock_guard<std::mutex> lock(open_lock);
	open_path = path;
	open_ticks = OPEN_FILE_TIMEOUT;
	finder_called = false;
}

bool GuestDriveOpenPending(void)
{
	std::lock_guard<std::mutex> lock(open_lock);
	return open_ticks > 0;
}

void GuestDriveOpenTick(void)
{
	std::lock_guard<std::mutex> lock(open_lock);
	if (open_ticks > 0)
		open_ticks--;
	if (!open_path.empty() && open_ticks % FINDER_RETRY == 0)
		finder_called = false;		// The Finder may not have been running yet
}

static bool same_name(uint32 a, uint32 b)		// Pascal strings
{
	const int length = ReadMacInt8(a);
	for (int i = 0; i <= length; i++)
		if (ReadMacInt8(a + i) != ReadMacInt8(b + i))
			return false;
	return length > 0;
}

static void write_name(uint32 p, const string &name, size_t most)
{
	const size_t length = std::min(name.size(), most);
	WriteMacInt8(p, length);
	for (size_t i = 0; i < length; i++)
		WriteMacInt8(p + 1 + i, name[i]);
}

// Find a file's folder: its volume and directory ID (0 = no such file). pb is room for a
// parameter block and a name
static uint32 find_folder(const vector<string> &path, uint32 pb, int16 &volume)
{
	uint32 vcb = read_pointer(VCBQHdr + qHead);
	for (int i = 0; vcb && i < MAX_VOLUMES; i++, vcb = read_pointer(vcb + qLink)) {
		const string &name = path[0];
		if (ReadMacInt8(vcb + vcbVN) == name.size()
		 && std::equal(name.begin(), name.end(), (const char *)Mac2HostAddr(vcb + vcbVN + 1)))
			break;
	}
	if (vcb == 0)
		return 0;
	volume = (int16)ReadMacInt16(vcb + vcbVRefNum);
	const uint32 name = pb + 108;
	uint32 folder = 2, inside = 2;				// The volume's own directory
	for (size_t i = 1; i < path.size(); i++) {
		folder = inside;
		Mac_memset(pb, 0, 108);
		write_name(name, path[i], 31);
		WriteMacInt32(pb + 18, name);			// ioNamePtr
		WriteMacInt16(pb + 22, volume);			// ioVRefNum
		WriteMacInt32(pb + 48, folder);			// ioDirID
		M68kRegisters q;
		memset(&q, 0, sizeof(q));
		q.a[0] = pb;
		q.d[0] = 9;
		Execute68kTrap(0xa260, &q);				// PBGetCatInfoSync()
		if ((int16)q.d[0] != 0)
			return 0;
		inside = ReadMacInt32(pb + 48);
	}
	return folder;
}

void GuestDriveOpenFilter(const M68kRegisters *r)
{
	if (!GuestDriveOpenPending())
		return;
	const bool in_finder = same_name(FinderName, CurApName);
	guest_drive d;
	vector<string> path;
	{
		std::lock_guard<std::mutex> lock(open_lock);
		d = open_drive;
		path = open_path;
		if (in_finder)
			open_ticks = 0;
		else if (finder_called)
			return;
		finder_called = true;
	}

	// Room for what SlotROMFinderProc and SlotROMOpenDriveProc need (see there)
	M68kRegisters q;
	q.d[0] = 110 + 108 + 64;
	Execute68kTrap(0xa31e, &q);					// NewPtrClear()
	const uint32 block = q.a[0];
	if (block == 0)
		return;
	if (!in_finder) {
		q = *r;
		q.a[2] = block;
		Execute68k(SlotROMFinderProc, &q);
		q.a[0] = block;
		Execute68kTrap(0xa01f, &q);				// DisposePtr()
		return;
	}
	uint32 folder = 1;							// fsRtParID, where volumes are
	if (!path.empty()) {
		folder = find_folder(path, block + 110, d.volume);
		d.name = path.back();
		if (folder == 0) {
			GuestFileNotFound(d.name);
			q.a[0] = block;
			Execute68kTrap(0xa01f, &q);			// DisposePtr()
			return;
		}
	}
	WriteMacInt16(block, d.volume);				// FSSpec: vRefNum, parID, name
	WriteMacInt32(block + 2, folder);
	write_name(block + 6, d.name, 31);
	WriteMacInt32(block + 94, 0x4d414353);		// 'MACS', the Finder

	q = *r;
	q.a[2] = block;
	Execute68k(SlotROMOpenDriveProc, &q);
	if ((int16)q.d[3] != 0)
		printf("Beige Box: the old Mac's Finder could not open it (%04x)\n", q.d[3] & 0xffff);

	q.a[0] = block;
	Execute68kTrap(0xa01f, &q);					// DisposePtr()
}


/*
 *  Interface
 */

void GuestDrivesUpdate(const guest_screen &screen)
{
	if (track_menus())
		icon_changes++;			// The icons under it are back
	if (ticks % 60 == 0)
		find_drives();
	if (ticks % 10 == 0)
		find_icons(screen, ticks % 30 == 0 && found_icons.size() < drives.size());
	ticks++;
}

void GuestDrivesClear(void)
{
	ticks = 0;
	open_menus.clear();
	if (!drives.empty()) {
		drives.clear();
		drive_changes++;
	}
	if (!found_icons.empty()) {
		found_icons.clear();
		icon_areas.clear();
		icon_changes++;
	}
}

const vector<guest_drive> &GuestDrives(void)
{
	return drives;
}

int GuestDrivesChanges(void)
{
	return drive_changes;
}

const vector<guest_rect> &GuestDriveIcons(void)
{
	return icon_areas;
}

int GuestDriveIconsChanges(void)
{
	return icon_changes;
}
