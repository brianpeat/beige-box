/*
 *  beigebox_guest.cpp - Beige Box inside a Power Mac: alert volume, screen size, Coherence
 *
 *  The same as Basilisk II's video.cpp and slot_rom.cpp do, where it's explained. The
 *  old Mac calls our GetNextEvent filter through its 68K emulator, so 68K code will do.
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "emul_op.h"
#include "prefs.h"
#include "thunks.h"
#include "video.h"
#include "disk.h"

#define DEBUG 0
#include "debug.h"

static const uint32 jGNEFilter = 0x29a;
static const uint32 MainDevice = 0x8a4;
static const uint32 DeskCPat = 0xcd8;

// GetNextEvent filter: the host puts the next filter's address (or 0) on the stack
static const uint16 filter_code[] = {
	0x598f,						// subq.l #4,sp
	M68K_EMUL_OP_BEIGEBOX_GNE,
	0x4a97,						// tst.l (sp)
	0x6702,						// beq.s +2
	0x4e75,						// rts
	0x588f,						// addq.l #4,sp
	0x4e75						// rts
};

// a0 = GDHandle, d1 = mode, d2 = depth mode; returns d0 = OSErr
static const uint16 resize_code[] = {
	0x2f02,						// move.l d2,-(sp)      depth mode, passed by address   (sp+4)
	0x42a7,						// clr.l -(sp)          displayState handle             (sp)
	0x2448,						// movea.l a0,a2
	0x2601,						// move.l d1,d3
	0x558f,						// subq.l #2,sp         OSErr result
	0x486f, 0x0002,				// pea 2(sp)            &displayState
	0x303c, 0x0206,				// move.w #$0206,d0     DMBeginConfigureDisplays
	0xabeb,						// _DisplayDispatch
	0x301f,						// move.w (sp)+,d0
	0x6634,						// bne.s done
	0x558f,						// subq.l #2,sp         OSErr result
	0x2f0a,						// move.l a2,-(sp)      theDevice
	0x2f03,						// move.l d3,-(sp)      mode
	0x486f, 0x000e,				// pea 14(sp)           &depthMode
	0x42a7,						// clr.l -(sp)          reserved
	0x2f2f, 0x0012,				// move.l 18(sp),-(sp)  displayState
	0x303c, 0x0a11,				// move.w #$0a11,d0     DMSetDisplayMode
	0xabeb,						// _DisplayDispatch
	0x3f1f,						// move.w (sp)+,-(sp)
	0x558f,						// subq.l #2,sp         OSErr result
	0x2f2f, 0x0004,				// move.l 4(sp),-(sp)   displayState
	0x303c, 0x0207,				// move.w #$0207,d0     DMEndConfigureDisplays
	0xabeb,						// _DisplayDispatch
	0x548f,						// addq.l #2,sp
	0xa937,						// _DrawMenuBar
	0x2f38, 0x09d6,				// move.l WindowList,-(sp)
	0x2f38, 0x09ee,				// move.l GrayRgn,-(sp)
	0xa90d,						// _PaintBehind
	0x301f,						// move.w (sp)+,d0      DMSetDisplayMode's result
	0x508f,						// done: addq.l #8,sp
	0x4e75						// rts
};

// Returns d0 = PixPatHandle in the key color, made in the system heap
static const uint16 new_desk_code[] = {
	0x2f38, 0x0118,				// move.l TheZone,-(sp)
	0x21f8, 0x02a6, 0x0118,		// move.l SysZone,TheZone
	0x42a7,						// clr.l -(sp)
	0xaa07,						// _NewPixPat
	0x245f,						// movea.l (sp)+,a2
	0x2f0a,						// move.l a2,-(sp)
	0x487a, 0x000c,				// pea color(pc)
	0xaa0d,						// _MakeRGBPat
	0x21df, 0x0118,				// move.l (sp)+,TheZone
	0x200a,						// move.l a2,d0
	0x4e75,						// rts
	COHERENCE_KEY_RED * 0x101, COHERENCE_KEY_GREEN * 0x101, COHERENCE_KEY_BLUE * 0x101
};

// a0 = PixPatHandle; returns d0 = a copy in the system heap
static const uint16 copy_desk_code[] = {
	0x2648,						// movea.l a0,a3
	0x2f38, 0x0118,				// move.l TheZone,-(sp)
	0x21f8, 0x02a6, 0x0118,		// move.l SysZone,TheZone
	0x42a7,						// clr.l -(sp)
	0xaa07,						// _NewPixPat
	0x245f,						// movea.l (sp)+,a2
	0x2f0b,						// move.l a3,-(sp)
	0x2f0a,						// move.l a2,-(sp)
	0xaa09,						// _CopyPixPat
	0x21df, 0x0118,				// move.l (sp)+,TheZone
	0x200a,						// move.l a2,d0
	0x4e75						// rts
};

// a0 = PixPatHandle
static const uint16 set_desk_code[] = {
	0x2f08,						// move.l a0,-(sp)
	0xaa47,						// _SetDeskCPat (also repaints the desktop)
	0x4e75						// rts
};

// d3 = new volume; returns d0 = OSErr, d2 = volume before. Only changes full volume
static const uint16 alert_volume_code[] = {
	0x598f,						// subq.l #4,sp         volume
	0x204f,						// movea.l sp,a0
	0x558f,						// subq.l #2,sp         OSErr result
	0x2f08,						// move.l a0,-(sp)      &volume
	0x203c, 0x0224, 0x0018,		// move.l #$02240018,d0 GetSysBeepVolume
	0xa800,						// _SoundDispatch
	0x301f,						// move.w (sp)+,d0
	0x241f,						// move.l (sp)+,d2
	0x4a40,						// tst.w d0
	0x6616,						// bne.s done
	0x0c82, 0x0100, 0x0100,		// cmpi.l #$01000100,d2
	0x650e,						// bcs.s done
	0x558f,						// subq.l #2,sp         OSErr result
	0x2f03,						// move.l d3,-(sp)
	0x203c, 0x0228, 0x0018,		// move.l #$02280018,d0 SetSysBeepVolume
	0xa800,						// _SoundDispatch
	0x301f,						// move.w (sp)+,d0
	0x4e75						// done: rts
};

static uint32 filter_proc = 0, resize_proc, new_desk_proc, copy_desk_proc, set_desk_proc, alert_volume_proc;

template <size_t N> static uint32 make_proc(const uint16 (&code)[N])
{
	const uint32 p = SheepMem::ReserveProc(sizeof(code));
	for (size_t i = 0; i < N; i++)
		WriteMacInt16(p + i * 2, code[i]);
	return p;
}

static volatile uint32 pending_id = 0;			// Resolution waiting to be switched to (0 = none)
static volatile int pending_depth = -1;			// -1 = keep
static volatile int pending_desktop = DESKTOP_KEEP;
static uint32 next_filter = 0;					// The filter that was there before ours
static bool installed = false;
static int quiet_ticks = 0;						// Ticks since our filter last ran
static int calls = 0;							// Filter calls since the last tick
static bool busy = false;
static uint32 key_pattern = 0;					// What DeskCPat holds while our pattern is in use
static uint32 normal_pattern = 0;				// Copy of the old Mac's own desktop pattern meanwhile
static bool alert_volume_set = false;

void VideoRequestResolution(uint32 resolution_id)
{
	pending_depth = -1;
	pending_id = resolution_id;
}

void VideoRequestMode(uint32 resolution_id, int depth, int desktop)
{
	pending_depth = depth;
	pending_desktop = desktop;
	pending_id = resolution_id;
}

void VideoGuestReset(void)
{
	pending_id = 0;
	pending_desktop = DESKTOP_KEEP;
	installed = false;
	key_pattern = normal_pattern = 0;
	alert_volume_set = false;
	if (filter_proc == 0) {
		resize_proc = make_proc(resize_code);
		new_desk_proc = make_proc(new_desk_code);
		copy_desk_proc = make_proc(copy_desk_code);
		set_desk_proc = make_proc(set_desk_code);
		alert_volume_proc = make_proc(alert_volume_code);
		filter_proc = make_proc(filter_code);
	}
}

static bool alert_volume_pending(void)
{
	const uint8 name_length = ReadMacInt8(0x910);		// CurApName
	return !alert_volume_set && name_length > 0 && name_length < 32 && ReadMacInt16(0x15a) >= 0x0750;
}

static void set_alert_volume(M68kRegisters *r)
{
	alert_volume_set = true;
	const int percent = PrefsFindInt32("alertvolume");
	if (percent < 0 || percent >= 100 || PrefsFindBool("nosound"))
		return;
	M68kRegisters q = *r;
	const uint32 volume = 0x0100 * percent / 100;
	q.d[3] = volume << 16 | volume;
	Execute68k(alert_volume_proc, &q);
	D(bug("alert volume %08x -> %08x, error %d\n", q.d[2], q.d[3], (int16)q.d[0]));
}

static void change_desktop(M68kRegisters *r, int desktop)
{
	uint32 pattern = 0;
	M68kRegisters q = *r;
	if (desktop == DESKTOP_KEY_COLOR) {
		if (normal_pattern && ReadMacInt32(DeskCPat) == key_pattern)
			return;		// Still in place
		q.a[0] = ReadMacInt32(DeskCPat);
		if (q.a[0] == 0)
			return;
		Execute68k(copy_desk_proc, &q);
		normal_pattern = q.d[0];
		q = *r;
		Execute68k(new_desk_proc, &q);
		pattern = q.d[0];
	} else if (desktop == DESKTOP_NORMAL) {
		pattern = normal_pattern;
		normal_pattern = 0;
	}
	if (pattern) {
		q = *r;
		q.a[0] = pattern;
		Execute68k(set_desk_proc, &q);
		if (desktop == DESKTOP_KEY_COLOR)
			key_pattern = ReadMacInt32(DeskCPat);
	}
}

// Called 60 times a second: put our filter in place when there's a change to make
void VideoResizeTick(void)
{
	calls = 0;
	if (filter_proc == 0 || (pending_id == 0 && pending_desktop == DESKTOP_KEEP && !alert_volume_pending() && !DiskEjectPending()))
		return;
	if (installed && ++quiet_ticks < 120)
		return;
	quiet_ticks = 0;
	const uint32 current = ReadMacInt32(jGNEFilter);
	if (current == filter_proc)
		return;
	next_filter = current;
	WriteMacInt32(jGNEFilter, filter_proc);
	installed = true;
}

void VideoGNEFilter(M68kRegisters *r)
{
	quiet_ticks = 0;

	// Safety: if the filter chain ever loops back to us, stop passing calls on
	if (++calls > 10000)
		next_filter = 0;
	WriteMacInt32(r->a[7], next_filter);
	if (busy)
		return;
	busy = true;

	if (alert_volume_pending())
		set_alert_volume(r);
	DiskEjectFilter();

	// Change the desktop first: switching the size then redraws everything
	const int desktop = pending_desktop;
	if (desktop != DESKTOP_KEEP) {
		pending_desktop = DESKTOP_KEEP;
		change_desktop(r, desktop);
	}

	const uint32 id = pending_id, gdh = ReadMacInt32(MainDevice);
	pending_id = 0;
	const VideoInfo &now = VModes[cur_mode];
	const uint32 depth = pending_depth < 0 ? now.viAppleMode : pending_depth;
	if (id != 0 && gdh != 0 && (id != now.viAppleID || depth != now.viAppleMode)) {
		M68kRegisters q = *r;	// Keep the running program's registers (A5 above all)
		q.a[0] = gdh;
		q.d[1] = id;
		q.d[2] = depth;
		Execute68k(resize_proc, &q);
		if ((int16)q.d[0] != 0)
			printf("Beige Box: could not change the screen size (Display Manager error %d)\n", (int16)q.d[0]);
	}
	busy = false;
}
