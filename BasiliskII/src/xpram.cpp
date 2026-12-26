/*
 *  xpram.cpp - XPRAM handling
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
 *  SEE ALSO
 *    Inside Macintosh: Operating System Utilities, chapter 7 "Parameter RAM Utilities"
 */

#include <string.h>

#include "sysdeps.h"

#include <time.h>
#include "xpram.h"


// Extended parameter RAM
uint8 XPRAM[XPRAM_SIZE];


/*
 *  Initialize XPRAM
 */

void XPRAMInit(const char *vmdir)
{
	// Clear XPRAM
	memset(XPRAM, 0, XPRAM_SIZE);

	// Load XPRAM from settings file
	LoadXPRAM(vmdir);

#if defined(__APPLE__)
	// Beige Box: give the old Mac this Mac's time zone (the Map and Date & Time
	// control panels' location). The clock itself already follows local time.
	// XPRAM 0xec: daylight saving flag (bit 7), then the offset from GMT in
	// seconds as a signed 24-bit number. Latitude and longitude are kept.
	time_t now = time(NULL);
	struct tm local;
	if (localtime_r(&now, &local)) {
		int32 delta = (int32)local.tm_gmtoff;
#if POWERPC_ROM
		uint8 *location = XPRAM + 0x1300 + 0xec;	// It's a part of the NVRAM there
#else
		uint8 *location = XPRAM + 0xec;
#endif
		location[0] = local.tm_isdst > 0 ? 0x80 : 0x00;
		location[1] = (delta >> 16) & 0xff;
		location[2] = (delta >> 8) & 0xff;
		location[3] = delta & 0xff;
	}
#endif
}


/*
 *  Deinitialize XPRAM
 */

void XPRAMExit(void)
{
	// Save XPRAM to settings file
	SaveXPRAM();
}
