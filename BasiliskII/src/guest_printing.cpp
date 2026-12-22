/*
 *  guest_printing.cpp - Beige Box: what the old Mac is printing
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
 *  A program that prints has its printer driver's file open (the Printing Manager opens
 *  it in PrOpen), and a dialog in front: the driver's "printing page 1", or its own. Many
 *  programs leave the driver open afterwards, so the dialog matters.
 *
 *  This only reads the old Mac's memory, and trusts nothing it finds there.
 */

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "guest_printing.h"

enum {	// Low memory
	FCBSPtr = 0x34e,
	CurApName = 0x910,
	WindowList = 0x9d6
};

enum {	// File control block
	fcbLength = 94,
	fcbFlNum = 0,
	fcbFType = 50
};

enum {	// WindowRecord
	windowKind = 108,
	windowVisible = 110,
	windowTitle = 134,
	windowNext = 144,
	windowSize = 156,
	dialogKind = 2,
	userKind = 8
};

// Is this all RAM?
static bool in_ram(uint32 p, uint32 length)
{
	return p >= 0x100 && !(p & 1) && p < RAMSize && length <= RAMSize - p;
}

static std::string pascal_string(uint32 p)
{
	std::string s;
	for (int i = 1, n = ReadMacInt8(p); i <= n; i++)
		s += (char)ReadMacInt8(p + i);
	return s;
}

static bool driver_open(void)
{
	const uint32 fcbs = ReadMacInt32(FCBSPtr);
	if (!in_ram(fcbs, 2))
		return false;
	const uint32 length = ReadMacInt16(fcbs);
	if (!in_ram(fcbs, length))
		return false;
	for (uint32 f = 2; f + fcbLength <= length; f += fcbLength) {
		if (ReadMacInt32(fcbs + f + fcbFlNum) == 0)
			continue;
		const uint32 type = ReadMacInt32(fcbs + f + fcbFType);
		if (type == FOURCC('P','R','E','R') || type == FOURCC('P','R','E','S'))
			return true;
	}
	return false;
}

bool GuestIsPrinting(std::string &title, std::string &program)
{
	if (!driver_open())
		return false;
	bool dialog = false, found = false;
	int n = 0;
	for (uint32 w = ReadMacInt32(WindowList); w && n < 200; w = ReadMacInt32(w + windowNext), n++) {
		if (!in_ram(w, windowSize))
			break;
		if (!ReadMacInt8(w + windowVisible))
			continue;
		const int kind = (int16)ReadMacInt16(w + windowKind);
		if (!found && !dialog && kind != dialogKind)
			return false;
		if (kind == dialogKind) {
			dialog = true;
		} else if (kind >= userKind) {
			const uint32 h = ReadMacInt32(w + windowTitle);
			const uint32 s = in_ram(h, 4) ? ReadMacInt32(h) & (TwentyFourBitAddressing ? 0xffffff : 0xffffffff) : 0;
			if (in_ram(s, 256) && ReadMacInt8(s)) {
				title = pascal_string(s);
				found = true;
				break;
			}
		}
	}
	if (dialog && ReadMacInt8(CurApName) < 32)
		program = pascal_string(CurApName);
	return dialog;
}
