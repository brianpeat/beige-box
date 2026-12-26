/*
 *  low_launch.cpp - Beige Box: old programs get their memory below 16 MB
 *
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
 *  Programs from the 1980s often throw away the top byte of a memory address, or
 *  keep something of their own in it. That works as long as all of their memory is
 *  below 16 MB. System 7 gives a program its memory at the top of the largest free
 *  block, so on a Mac with more than 16 MB they crash or freeze.
 *
 *  A program says that it's safe with a flag in its 'SIZE' resource. When one without
 *  it is opened, we take all the free memory above 16 MB just before the Process
 *  Manager looks for a place, and give it back right after. If there isn't enough
 *  room below 16 MB, the program goes where it would have gone.
 *
 *  The Finder has its own _Launch, but doesn't always use it, so changing the trap
 *  table isn't enough. We change the first two words of the Process Manager's routine
 *  (in the system heap), which all of them end up in, and put them back while it runs.
 *
 *  Plain disk images in the shared folder look like programs to the old Mac (see
 *  extfs.cpp), so that opening one gets here too: we mount it instead.
 */

#include <vector>

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "emul_op.h"
#include "prefs.h"
#include "slot_rom.h"
#include "extfs.h"
#include "low_launch.h"

#define DEBUG 0
#include "debug.h"

static const uint32 LaunchTrap = 0xe00 + 0x1f2 * 4;		// _Launch's place in the trap table
static const uint32 SysZone = 0x2a6;
static const uint32 OUR_CODE = M68K_EMUL_OP_BEIGEBOX_LAUNCH << 16 | 0x4e75;	// Calls LowLaunch(), then rts
static const uint32 LIMIT = 0x1000000;					// 16 MB
static const uint32 STACK_ROOM = 0x10000;				// What a program needs besides its 'SIZE'
static const uint32 BLOCK_ROOM = 64;					// Header and rounding of a memory block

static uint32 launch_routine = 0;		// The Process Manager's _Launch
static uint32 patched = 0;				// Where our code is in place (0 = nowhere),
static uint32 old_code = 0;				// and what was there
static std::vector<uint32> blocks;		// What we took (handles)


// The old Mac restarted
void LowLaunchReset(void)
{
	launch_routine = patched = 0;
	blocks.clear();
}

// Called 60 times a second. While the old Mac starts up, and in most programs, the trap
// table has the Process Manager's routine; in the Finder it has the Finder's own
void LowLaunchTick(void)
{
	const uint32 zone = ReadMacInt32(SysZone), launch = ReadMacInt32(LaunchTrap);
	if (zone < RAMSize && launch > zone && launch < ReadMacInt32(zone))	// bkLim
		launch_routine = launch;
}

static void remove_patch(void)
{
	if (patched && ReadMacInt32(patched) == OUR_CODE)
		WriteMacInt32(patched, old_code);
	patched = 0;
}

void LowLaunchGNEFilter(void)
{
	if (launch_routine == patched || launch_routine == 0)
		return;
	remove_patch();
	old_code = ReadMacInt32(launch_routine);
	WriteMacInt32(launch_routine, OUR_CODE);
	patched = launch_routine;
}


/*
 *  Temporary memory
 */

static uint32 largest_block(const M68kRegisters *r)
{
	M68kRegisters q = *r;
	Execute68k(SlotROMTempMaxMemProc, &q);
	return q.d[0];
}

static uint32 take(const M68kRegisters *r, uint32 size)
{
	M68kRegisters q = *r;
	q.d[0] = size;
	Execute68k(SlotROMTempNewHandleProc, &q);
	return q.a[0];
}

// The same for a whole free block. The old Mac rounds sizes up, so it may refuse to
// give us a block of exactly the size it told us about
static uint32 take_most(const M68kRegisters *r, uint32 size)
{
	uint32 h = 0;
	for (uint32 less = 0; h == 0 && less <= BLOCK_ROOM && less < size; less += 4)
		h = take(r, size - less);
	return h;
}

static void lock(const M68kRegisters *r, uint32 handle)
{
	M68kRegisters q = *r;
	q.a[0] = handle;
	q.d[0] = 0x1e;		// TempHLock
	Execute68k(SlotROMTempHandleProc, &q);
}

static void give_back(const M68kRegisters *r, uint32 handle)
{
	M68kRegisters q = *r;
	q.a[0] = handle;
	q.d[0] = 0x20;		// TempDisposeHandle
	Execute68k(SlotROMTempHandleProc, &q);
}

static void give_back_all(const M68kRegisters *r)
{
	for (size_t i = 0; i < blocks.size(); i++)
		give_back(r, blocks[i]);
	blocks.clear();
}

// Take the free memory above 16 MB; false if there's no room for the program below it
static bool take_high_memory(const M68kRegisters *r, uint32 need)
{
	for (int i = 0; i < 32; i++) {
		const uint32 size = largest_block(r) & ~3;
		if (size < need)
			return false;
		uint32 h = take_most(r, size);
		if (h == 0)
			return false;
		const uint32 start = ReadMacInt32(h);
		D(bug("LowLaunch: free %08x + %08x, need %x\n", start, size, need));
		if (start + size <= LIMIT) {
			give_back(r, h);		// The program will go here
			return true;
		}
		if (start + need + BLOCK_ROOM > LIMIT) {
			lock(r, h);
			blocks.push_back(h);
			continue;
		}
		// Some of it is below 16 MB: new blocks go at the start, so fill that part
		// for a moment, and take the rest
		give_back(r, h);
		const uint32 low_size = LIMIT - start - BLOCK_ROOM;
		const uint32 low = take(r, low_size);
		if (low == 0)
			return false;
		h = size > low_size + 3 * BLOCK_ROOM ? take_most(r, size - low_size - BLOCK_ROOM) : 0;
		if (h) {
			lock(r, h);
			blocks.push_back(h);
		}
		give_back(r, low);
		if (h == 0 || ReadMacInt32(h) < start + low_size)
			return false;
	}
	return false;
}


/*
 *  Reading the program's 'SIZE' resource
 */

static bool read_at(uint32 pb, uint32 buffer, uint32 position, uint32 count)
{
	WriteMacInt32(pb + 32, buffer);		// ioBuffer
	WriteMacInt32(pb + 36, count);		// ioReqCount
	WriteMacInt16(pb + 44, 1);			// ioPosMode: from the start
	WriteMacInt32(pb + 46, position);	// ioPosOffset
	M68kRegisters q;
	q.a[0] = pb;
	Execute68kTrap(0xa002, &q);			// PBRead()
	return (int16)q.d[0] == 0 && ReadMacInt32(pb + 40) == count;
}

// flags stays 0 if there's no 'SIZE' (then it's a really old program); false if the file can't be read
static bool read_size(uint32 pb, uint32 b, uint16 &flags, uint32 &minimum)
{
	if (!read_at(pb, b, 0, 16))
		return false;
	const uint32 data = ReadMacInt32(b), map = ReadMacInt32(b + 4);
	if (!read_at(pb, b, map + 24, 2))
		return false;
	const uint32 types = map + ReadMacInt16(b);
	if (!read_at(pb, b, types, 2))
		return false;
	const int count = (uint16)(ReadMacInt16(b) + 1);
	for (int i = 0; i < count && i < 500; i++) {
		if (!read_at(pb, b, types + 2 + 8 * i, 8))
			return false;
		if (ReadMacInt32(b) != 0x53495a45)		// 'SIZE'
			continue;
		const int n = (uint16)(ReadMacInt16(b + 4) + 1);
		const uint32 refs = types + ReadMacInt16(b + 6);
		// The Finder keeps the user's choice in 0, the program's own is -1
		int best = 0;
		for (int k = 0; k < n && k < 16; k++) {
			if (!read_at(pb, b, refs + 12 * k, 8))
				return false;
			const int id = (int16)ReadMacInt16(b), rank = id == 0 ? 2 : id == -1 ? 1 : 0;
			const uint32 at = data + (ReadMacInt32(b + 4) & 0xffffff);
			if (rank <= best)
				continue;
			if (!read_at(pb, b, at + 4, 10))
				return false;
			best = rank;
			flags = ReadMacInt16(b);
			minimum = ReadMacInt32(b + 6);
		}
		break;
	}
	return true;
}

// Is it a program that has to be below 16 MB?
static bool needs_low_memory(uint32 spec, uint32 &need)
{
	M68kRegisters q;
	q.d[0] = 256;
	Execute68kTrap(0xa71e, &q);			// NewPtrSysClear()
	const uint32 pb = q.a[0];
	if (pb == 0)
		return false;
	WriteMacInt32(pb + 18, spec + 6);					// ioNamePtr
	WriteMacInt16(pb + 22, ReadMacInt16(spec));			// ioVRefNum
	WriteMacInt8(pb + 27, 1);							// ioPermssn: read
	WriteMacInt32(pb + 48, ReadMacInt32(spec + 2));		// ioDirID
	q.a[0] = pb;
	Execute68kTrap(0xa20a, &q);			// PBHOpenRF()
	bool old = false;
	if ((int16)q.d[0] == 0) {
		uint16 flags = 0;
		uint32 minimum = 512 * 1024;
		old = read_size(pb, pb + 128, flags, minimum) && (flags & 0x0080) == 0;	// is32BitCompatible
		need = minimum + STACK_ROOM;
		q.a[0] = pb;
		Execute68kTrap(0xa001, &q);		// PBClose()
	}
	q.a[0] = pb;
	Execute68kTrap(0xa01f, &q);			// DisposePtr()
	return old;
}


/*
 *  Called at the start of the Process Manager's _Launch (a0 = LaunchParamBlockRec).
 *  It goes on to the address we put on the stack: the same routine, now without our
 *  code. That returns to SlotROMLaunchDone, and then to the program.
 */

void LowLaunch(M68kRegisters *r)
{
	const uint32 pb = r->a[0], spec = ReadMacInt32(pb + 16);
	const bool extended = ReadMacInt16(pb + 6) == 0x4c43;
	if (extended && spec && ExtFSOpenImage(spec)) {
		r->d[0] = (uint32)-128;		// userCanceledErr: the Finder says nothing. Our rts goes back to it
		return;
	}
	const uint32 routine = patched;
	remove_patch();
	give_back_all(r);
	// Only the System 7 kind, from a program that goes on running ("LC", launchContinue):
	// the older kind doesn't come back
	if (extended && (ReadMacInt16(pb + 14) & 0x4000)) {
		uint32 need = 0;
		if (RAMSize > LIMIT && !PrefsFindBool("nolowlaunch") && spec && needs_low_memory(spec, need) && !take_high_memory(r, need))
			give_back_all(r);
		D(bug("LowLaunch: %.*s, took %d blocks\n", ReadMacInt8(spec + 6), (char *)Mac2HostAddr(spec + 7), (int)blocks.size()));
		r->a[7] -= 4;
		WriteMacInt32(r->a[7], SlotROMLaunchDone);
	}
	r->a[7] -= 4;
	WriteMacInt32(r->a[7], routine);
}

void LowLaunchDone(const M68kRegisters *r)
{
	give_back_all(r);
	LowLaunchGNEFilter();		// The Finder may open the next program before it asks for an event
}
