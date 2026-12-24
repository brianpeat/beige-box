/*
 *  slot_rom.cpp - Slot declaration ROM
 *
 *  Basilisk II (C) Christian Bauer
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
 *    Inside Macintosh: Devices, chapter 2 "Slot Manager"
 *    Designing Cards and Drivers for the Macintosh Family, Second Edition
 */

#include <stdio.h>
#include <string.h>

#include "sysdeps.h"
#include "cpu_emulation.h"
#include "main.h"
#include "video.h"
#include "emul_op.h"
#include "version.h"
#include "slot_rom.h"
#include "modern_look.h"
#include "sticky_menus.h"


// Temporary buffer for slot ROM
static uint8 srom[4096];

// Index in srom
static uint32 p;

// Length of slot ROM
static int slot_rom_size = 0;

// Beige Box: Mac addresses of the screen resizing routines
uint32 SlotROMResizeFilter = 0, SlotROMResizeProc = 0, SlotROMNewDeskProc = 0, SlotROMCopyDeskProc = 0, SlotROMSetDeskProc = 0, SlotROMAlertVolumeProc = 0;
uint32 SlotROMLookProcs[LOOK_KINDS];
uint32 SlotROMStickyProcs[STICKY_KINDS];
uint32 SlotROMMenuChosenProc = 0, SlotROMSystemMenuProc = 0, SlotROMFrontProc = 0, SlotROMWindowVariantProc = 0;
uint32 SlotROMSystemIconSuiteProc = 0;
uint32 SlotROMMenuBarProc = 0;
uint32 SlotROMTrackControl = 0, SlotROMGetMouse = 0, SlotROMTestControlProc = 0, SlotROMOpenDriveProc = 0, SlotROMFinderProc = 0;
uint32 SlotROMLaunchDone = 0, SlotROMTempMaxMemProc = 0, SlotROMTempNewHandleProc = 0, SlotROMTempHandleProc = 0;


/*
 *  Construct slot declaration ROM and copy it into the Mac ROM (must be called after VideoInit())
 */

static void Offs(uint8 type, uint32 ptr)
{
	uint32 offs = ptr - p;
	srom[p++] = type;
	srom[p++] = offs >> 16;
	srom[p++] = offs >> 8;
	srom[p++] = offs;
}

static void Rsrc(uint8 type, uint32 data)
{
	srom[p++] = type;
	srom[p++] = data >> 16;
	srom[p++] = data >> 8;
	srom[p++] = data;
}

static void EndOfList(void)
{
	srom[p++] = 0xff;
	srom[p++] = 0;
	srom[p++] = 0;
	srom[p++] = 0;
}

static void Long(uint32 data)
{
	srom[p++] = data >> 24;
	srom[p++] = data >> 16;
	srom[p++] = data >> 8;
	srom[p++] = data;
}

static void Word(uint16 data)
{
	srom[p++] = data >> 8;
	srom[p++] = uint8(data);
}

static void String(const char *str)
{
	while ((srom[p++] = *str++) != 0) ;
	if (p & 1)
		srom[p++] = 0;
}

static void PString(const char *str)
{
	srom[p++] = uint8(strlen(str));
	while ((srom[p++] = *str++) != 0) ;
	p--;
	if (p & 1)
		srom[p++] = 0;
}

static uint32 VModeParms(const monitor_desc &m, video_depth depth)
{
	const video_mode &mode = m.get_current_mode();

	uint32 ret = p;
	Long(50);					// Length
	Long(0);					// Base offset
	Word(m.get_bytes_per_row(depth, mode.resolution_id));
	Word(0);					// Bounds
	Word(0);
	Word(mode.y);
	Word(mode.x);
	Word(0);					// Version
	Word(0);					// Pack type
	Long(0);					// Pack size
	Long(0x00480000);			// HRes
	Long(0x00480000);			// VRes
	switch (depth) {
		case VDEPTH_1BIT:
			Word(0);			// Pixel type (indirect)
			Word(1);			// Pixel size
			Word(1);			// CmpCount
			Word(1);			// CmpSize
			break;
		case VDEPTH_2BIT:
			Word(0);			// Pixel type (indirect)
			Word(2);			// Pixel size
			Word(1);			// CmpCount
			Word(2);			// CmpSize
			break;
		case VDEPTH_4BIT:
			Word(0);			// Pixel type (indirect)
			Word(4);			// Pixel size
			Word(1);			// CmpCount
			Word(4);			// CmpSize
			break;
		case VDEPTH_8BIT:
			Word(0);			// Pixel type (indirect)
			Word(8);			// Pixel size
			Word(1);			// CmpCount
			Word(8);			// CmpSize
			break;
		case VDEPTH_16BIT:
			Word(16);			// Pixel type (direct)
			Word(16);			// Pixel size
			Word(3);			// CmpCount
			Word(5);			// CmpSize
			break;
		case VDEPTH_32BIT:
			Word(16);			// Pixel type (direct)
			Word(32);			// Pixel size
			Word(3);			// CmpCount
			Word(8);			// CmpSize
			break;
	}
	Long(0);					// Plane size
	Long(0);					// Reserved
	return ret;
}

static uint32 VModeDesc(uint32 params, bool direct)
{
	uint32 ret = p;
	Offs(0x01, params);			// Video parameters
	Rsrc(0x03, 1);				// Page count
	Rsrc(0x04, direct ? 2 : 0);	// Device type
	EndOfList();
	return ret;
}

static uint32 VMonitor(const monitor_desc &m, uint32 videoType, uint32 videoName, uint32 vidDrvrDir, uint32 gammaDir)
{
	uint32 minorBase, minorLength;
	uint32 vidModeParms1, vidModeParms2, vidModeParms4, vidModeParms8, vidModeParms16, vidModeParms32;
	uint32 vidMode1, vidMode2, vidMode4, vidMode8, vidMode16, vidMode32;
	uint32 ret;

	minorBase = p;
	Long(m.get_mac_frame_base());	// Frame buffer base
	minorLength = p;
	Long(0);					// Frame buffer size (unspecified)

	vidModeParms1 = VModeParms(m, VDEPTH_1BIT);
	vidModeParms2 = VModeParms(m, VDEPTH_2BIT);
	vidModeParms4 = VModeParms(m, VDEPTH_4BIT);
	vidModeParms8 = VModeParms(m, VDEPTH_8BIT);
	vidModeParms16 = VModeParms(m, VDEPTH_16BIT);
	vidModeParms32 = VModeParms(m, VDEPTH_32BIT);

	vidMode1 = VModeDesc(vidModeParms1, false);
	vidMode2 = VModeDesc(vidModeParms2, false);
	vidMode4 = VModeDesc(vidModeParms4, false);
	vidMode8 = VModeDesc(vidModeParms8, false);
	vidMode16 = VModeDesc(vidModeParms16, true);
	vidMode32 = VModeDesc(vidModeParms32, true);

	ret = p;
	Offs(0x01, videoType);				// Video type descriptor
	Offs(0x02, videoName);				// Driver name
	Offs(0x04, vidDrvrDir);				// Driver directory
	Rsrc(0x08, 0x4232);					// Hardware device ID ('B2')
	Offs(0x0a, minorBase);				// Frame buffer base
	Offs(0x0b, minorLength);			// Frame buffer length
	Offs(0x40, gammaDir);				// Gamma directory
	Rsrc(0x7d, 6);						// Video attributes: Default to color, built-in
	if (m.has_depth(VDEPTH_1BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_1BIT)), vidMode1);	// Video mode parameters for 1 bit
	if (m.has_depth(VDEPTH_2BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_2BIT)), vidMode2);	// Video mode parameters for 2 bit
	if (m.has_depth(VDEPTH_4BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_4BIT)), vidMode4);	// Video mode parameters for 4 bit
	if (m.has_depth(VDEPTH_8BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_8BIT)), vidMode8);	// Video mode parameters for 8 bit
	if (m.has_depth(VDEPTH_16BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_16BIT)), vidMode16);	// Video mode parameters for 16 bit
	if (m.has_depth(VDEPTH_32BIT))
		Offs(uint8(m.depth_to_apple_mode(VDEPTH_32BIT)), vidMode32);	// Video mode parameters for 32 bit
	EndOfList();
	return ret;
}

bool InstallSlotROM(void)
{
	uint32 boardType, boardName, vendorID, revLevel, partNum, date;
	uint32 vendorInfo, sRsrcBoard;

	uint32 videoType, videoName, videoDrvr, vidDrvrDir;
	uint32 defaultGamma, gammaDir;

	uint32 cpuType, cpuName, cpuMajor, cpuMinor, sRsrcCPU;

	uint32 etherType, etherName, etherDrvr, etherDrvrDir, sRsrcEther;

	uint32 sRsrcDir;

	vector<monitor_desc *>::const_iterator m, mend = VideoMonitors.end();
	vector<uint32> sRsrcVideo;

	char str[256];
	int i;
	p = 0;

	// Board sResource
	boardType = p;						// Literals
	Word(1); Word(0); Word(0); Word(0);	// Board sResource
	boardName = p;
	String("Basilisk II Slot ROM");
	vendorID = p;
	String("Christian Bauer");
	revLevel = p;
	snprintf(str, sizeof(str), "V%d.%d", VERSION_MAJOR, VERSION_MINOR);
	String(str);
	partNum = p;
	String("BasiliskII");
	date = p;
	String(__DATE__);

	vendorInfo = p;						// Vendor Info
	Offs(0x01, vendorID);				// Vendor ID
	Offs(0x03, revLevel);				// Revision level
	Offs(0x04, partNum);				// Part number
	Offs(0x05, date);					// ROM build date
	EndOfList();

	sRsrcBoard = p;
	Offs(0x01, boardType);				// Board descriptor
	Offs(0x02, boardName);				// Board name
	Rsrc(0x20, 0x4232);					// Board ID ('B2')
	Offs(0x24, vendorInfo);				// Vendor Info
	EndOfList();

	videoType = p;
	Word(3); Word(1); Word(1); Word(0x4232);	// Display Video Apple 'B2'
	videoName = p;
	String("Display_Video_Apple_Basilisk");

	videoDrvr = p;						// Video driver
	Long(0x72);							// Length
	Word(0x4c00); Word(0); Word(0); Word(0);
	Word(0x32);							// Open offset
	Word(0x36);							// Prime offset
	Word(0x3a);							// Control offset
	Word(0x46);							// Status offset
	Word(0x6c);							// Close offset
	PString(".Display_Video_Apple_Basilisk");
	Word(1);							// Driver version
	Word(M68K_EMUL_OP_VIDEO_OPEN);		// Open()
	Word(0x4e75);
	Word(0x70ff);						// Prime()
	Word(0x600e);
	Word(M68K_EMUL_OP_VIDEO_CONTROL);	// Control()
	Word(0x0c68); Word(0x0001); Word(0x001a);
	Word(0x6604);
	Word(0x4e75);
	Word(M68K_EMUL_OP_VIDEO_STATUS);	// Status()
	Word(0x3228); Word(0x0006);			// IOReturn
	Word(0x0801); Word(0x0009);
	Word(0x670c);
	Word(0x4a40);
	Word(0x6f02);
	Word(0x4240);
	Word(0x3140); Word(0x0010);
	Word(0x4e75);
	Word(0x4a40);
	Word(0x6f04);
	Word(0x4240);
	Word(0x4e75);
	Word(0x2f38); Word(0x08fc);
	Word(0x4e75);
	Word(0x70e8);						// Close()
	Word(0x4e75);

	// Beige Box: screen resizing from the host (see VideoGNEFilter() in video.cpp)
	uint32 resizeFilter = p;			// GetNextEvent filter (jGNEFilter)
	Word(0x598f);						// subq.l #4,sp         room for the next filter's address
	Word(M68K_EMUL_OP_BEIGEBOX_GNE);		//                      host fills it in (or 0)
	Word(0x4a97);						// tst.l (sp)
	Word(0x6702);						// beq.s +2
	Word(0x4e75);						// rts                  on to the next filter
	Word(0x588f);						// addq.l #4,sp
	Word(0x4e75);						// rts
	uint32 resizeProc = p;				// a0 = GDHandle, d1 = mode, d2 = depth mode; returns d0 = OSErr
	// Like the Monitors control panel: DMBeginConfigureDisplays, DMSetDisplayMode,
	// DMEndConfigureDisplays (which rebuilds the desktop and redraws the menu bar
	// and windows)
	Word(0x2f02);						// move.l d2,-(sp)      depth mode, passed by address   (sp+4)
	Word(0x42a7);						// clr.l -(sp)          displayState handle             (sp)
	Word(0x2448);						// movea.l a0,a2        keep GDHandle
	Word(0x2601);						// move.l d1,d3         keep mode
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x486f); Word(0x0002);			// pea 2(sp)            &displayState
	Word(0x303c); Word(0x0206);			// move.w #$0206,d0     DMBeginConfigureDisplays
	Word(0xabeb);						// _DisplayDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x6634);						// bne.s done (+52)
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x2f0a);						// move.l a2,-(sp)      theDevice
	Word(0x2f03);						// move.l d3,-(sp)      mode
	Word(0x486f); Word(0x000e);			// pea 14(sp)           &depthMode
	Word(0x42a7);						// clr.l -(sp)          reserved
	Word(0x2f2f); Word(0x0012);			// move.l 18(sp),-(sp)  displayState
	Word(0x303c); Word(0x0a11);			// move.w #$0a11,d0     DMSetDisplayMode
	Word(0xabeb);						// _DisplayDispatch
	Word(0x3f1f);						// move.w (sp)+,-(sp)   (keep result on the stack)
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x2f2f); Word(0x0004);			// move.l 4(sp),-(sp)   displayState
	Word(0x303c); Word(0x0207);			// move.w #$0207,d0     DMEndConfigureDisplays
	Word(0xabeb);						// _DisplayDispatch
	Word(0x548f);						// addq.l #2,sp         drop its result
	// Redraw the menu bar and every window's frame and the desktop
	Word(0xa937);						// _DrawMenuBar
	Word(0x2f38); Word(0x09d6);			// move.l WindowList,-(sp)
	Word(0x2f38); Word(0x09ee);			// move.l GrayRgn,-(sp)
	Word(0xa90d);						// _PaintBehind
	Word(0x301f);						// move.w (sp)+,d0      DMSetDisplayMode's result
	Word(0x508f);						// done: addq.l #8,sp   drop displayState and depth
	Word(0x4e75);						// rts

	// Beige Box: Coherence mode paints the desktop in one color, which the host
	// then shows as see-through
	uint32 deskColor = p;				// RGBColor
	Word(COHERENCE_KEY_RED * 0x101);
	Word(COHERENCE_KEY_GREEN * 0x101);
	Word(COHERENCE_KEY_BLUE * 0x101);
	uint32 newDeskProc = p;				// returns d0 = PixPatHandle, made in the system heap
	Word(0x2f38); Word(0x0118);			// move.l TheZone,-(sp)
	Word(0x21f8); Word(0x02a6); Word(0x0118);	// move.l SysZone,TheZone
	Word(0x42a7);						// clr.l -(sp)
	Word(0xaa07);						// _NewPixPat
	Word(0x245f);						// movea.l (sp)+,a2
	Word(0x2f0a);						// move.l a2,-(sp)
	Word(0x487a); Word(uint16(deskColor - p));	// pea deskColor(pc)
	Word(0xaa0d);						// _MakeRGBPat
	Word(0x21df); Word(0x0118);			// move.l (sp)+,TheZone
	Word(0x200a);						// move.l a2,d0
	Word(0x4e75);						// rts
	uint32 copyDeskProc = p;			// a0 = PixPatHandle; returns d0 = a copy in the system heap
	Word(0x2648);						// movea.l a0,a3
	Word(0x2f38); Word(0x0118);			// move.l TheZone,-(sp)
	Word(0x21f8); Word(0x02a6); Word(0x0118);	// move.l SysZone,TheZone
	Word(0x42a7);						// clr.l -(sp)
	Word(0xaa07);						// _NewPixPat
	Word(0x245f);						// movea.l (sp)+,a2
	Word(0x2f0b);						// move.l a3,-(sp)      source
	Word(0x2f0a);						// move.l a2,-(sp)      destination
	Word(0xaa09);						// _CopyPixPat
	Word(0x21df); Word(0x0118);			// move.l (sp)+,TheZone
	Word(0x200a);						// move.l a2,d0
	Word(0x4e75);						// rts
	uint32 setDeskProc = p;				// a0 = PixPatHandle
	Word(0x2f08);						// move.l a0,-(sp)
	Word(0xaa47);						// _SetDeskCPat (also repaints the desktop)
	Word(0x4e75);						// rts

	// Beige Box: turn the alert volume down if it's at its maximum
	uint32 alertVolumeProc = p;			// d3 = new volume; returns d0 = OSErr, d2 = volume before
	Word(0x598f);						// subq.l #4,sp         volume
	Word(0x204f);						// movea.l sp,a0
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x2f08);						// move.l a0,-(sp)      &volume
	Word(0x203c); Long(0x02240018);		// move.l #$02240018,d0 GetSysBeepVolume
	Word(0xa800);						// _SoundDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x241f);						// move.l (sp)+,d2
	Word(0x4a40);						// tst.w d0
	Word(0x6616);						// bne.s done
	Word(0x0c82); Long(0x01000100);		// cmpi.l #$01000100,d2 (left and right, $0100 = maximum)
	Word(0x650e);						// bcs.s done
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x2f03);						// move.l d3,-(sp)
	Word(0x203c); Long(0x02280018);		// move.l #$02280018,d0 SetSysBeepVolume
	Word(0xa800);						// _SoundDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x4e75);						// done: rts

	// Beige Box: scrolling with the host's wheel or trackpad (see scroll_wheel.cpp)
	uint32 trackControl = p;			// In place of TrackControl() while we click a scroll bar's arrow
	Word(M68K_EMUL_OP_BEIGEBOX_TRACK);	//                      d0 = times to call a0 (0 = go on to it), d1 = part
	Word(0x4a40);						// tst.w d0
	Word(0x6602);						// bne.s +2
	Word(0x4ed0);						// jmp (a0)             the old TrackControl
	Word(0x48e7); Word(0x1830);			// movem.l d3-d4/a2-a3,-(sp)
	Word(0x3600);						// move.w d0,d3
	Word(0x3801);						// move.w d1,d4
	Word(0x2448);						// movea.l a0,a2        actionProc
	Word(0x266f); Word(0x001c);			// movea.l 28(sp),a3    theControl
	Word(0x200a);						// move.l a2,d0
	Word(0x670a);						// beq.s done
	Word(0x2f0b);						// loop: move.l a3,-(sp)
	Word(0x3f04);						// move.w d4,-(sp)
	Word(0x4e92);						// jsr (a2)
	Word(0x5343);						// subq.w #1,d3
	Word(0x66f6);						// bne.s loop
	Word(0x3f44); Word(0x0020);			// done: move.w d4,32(sp)  result
	Word(0x4cdf); Word(0x0c18);			// movem.l (sp)+,d3-d4/a2-a3
	Word(0x205f);						// movea.l (sp)+,a0     return address
	Word(0x4fef); Word(0x000c);			// lea 12(sp),sp        drop the parameters
	Word(0x4ed0);						// jmp (a0)
	uint32 getMouse = p;				// In place of GetMouse(), at the same time
	Word(M68K_EMUL_OP_BEIGEBOX_MOUSE);	//                      d0 = 0: go on to a0
	Word(0x4a40);						// tst.w d0
	Word(0x6602);						// bne.s +2
	Word(0x4ed0);						// jmp (a0)             the old GetMouse
	Word(0x205f);						// movea.l (sp)+,a0     return address
	Word(0x588f);						// addq.l #4,sp         drop the parameter
	Word(0x4ed0);						// jmp (a0)
	uint32 testControlProc = p;			// a2 = ControlHandle, a3 = its window, d3 = point; returns d3 = part code
	Word(0x598f);						// subq.l #4,sp
	Word(0x204f);						// movea.l sp,a0
	Word(0x2f08);						// move.l a0,-(sp)
	Word(0xa874);						// _GetPort
	Word(0x2f0b);						// move.l a3,-(sp)
	Word(0xa873);						// _SetPort
	Word(0x558f);						// subq.l #2,sp         result
	Word(0x2f0a);						// move.l a2,-(sp)
	Word(0x2f03);						// move.l d3,-(sp)
	Word(0xa966);						// _TestControl
	Word(0x361f);						// move.w (sp)+,d3
	Word(0xa873);						// _SetPort             (the one from before)
	Word(0x4e75);						// rts

	// Beige Box: old programs get their memory below 16 MB (see low_launch.cpp)
	uint32 launchDone = p;				// _Launch returns to this
	Word(M68K_EMUL_OP_BEIGEBOX_LAUNCHED);
	Word(0x4e75);						// rts
	uint32 tempMaxMemProc = p;			// Returns d0 = size of the largest free block
	Word(0x42a7);						// clr.l -(sp)          grow
	Word(0x42a7);						// clr.l -(sp)          result
	Word(0x486f); Word(0x0004);			// pea 4(sp)
	Word(0x3f3c); Word(0x0015);			// move.w #$15,-(sp)    TempMaxMem
	Word(0xa88f);						// _OSDispatch
	Word(0x201f);						// move.l (sp)+,d0
	Word(0x588f);						// addq.l #4,sp
	Word(0x4e75);						// rts
	uint32 tempNewHandleProc = p;		// d0 = size; returns a0 = handle
	Word(0x4267);						// clr.w -(sp)          resultCode
	Word(0x42a7);						// clr.l -(sp)          result
	Word(0x2f00);						// move.l d0,-(sp)
	Word(0x486f); Word(0x0008);			// pea 8(sp)
	Word(0x3f3c); Word(0x001d);			// move.w #$1d,-(sp)    TempNewHandle
	Word(0xa88f);						// _OSDispatch
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x4e75);						// rts
	uint32 tempHandleProc = p;			// a0 = handle, d0 = selector of TempHLock or TempDisposeHandle
	Word(0x4267);						// clr.w -(sp)          resultCode
	Word(0x2f08);						// move.l a0,-(sp)
	Word(0x486f); Word(0x0004);			// pea 4(sp)
	Word(0x3f00);						// move.w d0,-(sp)
	Word(0xa88f);						// _OSDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x4e75);						// rts

	// Beige Box: around the routines that draw windows and controls (see modern_look.cpp).
	// Called by a jsr in their first 6 bytes; the original starts 12 bytes in. If the first
	// call leaves something in d0, the original isn't needed. The parameters are
	// variant (word), window or control (long), message (word), param (long)
	uint32 lookProcs[LOOK_KINDS];
	// The one for tool windows has no header; these are the two instructions a jsr and a nop replace
	const uint32 paletteStart = p;
	Word(0x4e56); Word(0xffa4);				// link a6,#-92
	Word(0x48e7); Word(0x1318);				// movem.l d3/d6-d7/a3-a4,-(sp)
	Word(0x4ee8); Word(0x0002);				// jmp 2(a0)
	for (int kind = 0; kind < LOOK_MENU; kind++) {
		lookProcs[kind] = p;
		Word(0x205f);						// movea.l (sp)+,a0
		Word(0x7000 | kind);				// moveq #kind,d0
		Word(M68K_EMUL_OP_BEIGEBOX_WINDOW);
		Word(0x4a40);						// tst.w d0
		Word(0x661e);						// bne.s done
		Word(0x42a7);						// clr.l -(sp)          result
		Word(0x3f2f); Word(0x0012);			// move.w 18(sp),-(sp)  variant
		Word(0x2f2f); Word(0x0010);			// move.l 16(sp),-(sp)  window
		Word(0x3f2f); Word(0x0012);			// move.w 18(sp),-(sp)  message
		Word(0x2f2f); Word(0x0010);			// move.l 16(sp),-(sp)  param
		if (kind == LOOK_PALETTE) {
			Word(0x6100); Word(paletteStart - p);	// bsr.w paletteStart
		} else {
			Word(0x4ea8); Word(0x0006);		// jsr 6(a0)
		}
		Word(0x2f5f); Word(0x0010);			// move.l (sp)+,16(sp)  result
		Word(0x7000 | kind);				// moveq #kind,d0
		Word(M68K_EMUL_OP_BEIGEBOX_WINDOWED);
		Word(0x205f);						// done: movea.l (sp)+,a0  return address
		Word(0x4fef); Word(0x000c);			// lea 12(sp),sp        drop the parameters
		Word(0x4ed0);						// jmp (a0)
	}

	// The same for menus: message (word), menu, rectangle, point, item (longs), no result
	lookProcs[LOOK_MENU] = p;
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x3f2f); Word(0x0014);			// move.w 20(sp),-(sp)
	for (int i = 0; i < 4; i++) {
		Word(0x2f2f); Word(0x0012);		// move.l 18(sp),-(sp)
	}
	Word(0x4ea8); Word(0x0006);			// jsr 6(a0)
	Word(0x7000 | LOOK_MENU);			// moveq #kind,d0
	Word(M68K_EMUL_OP_BEIGEBOX_WINDOWED);
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x4fef); Word(0x0012);			// lea 18(sp),sp
	Word(0x4ed0);						// jmp (a0)

	// The menu bar: selector, message, parameter 1 (words), parameter 2, result (longs)
	lookProcs[LOOK_MENU_BAR] = p;
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x42a7);						// clr.l -(sp)
	for (int i = 0; i < 3; i++) {
		Word(0x3f2f); Word(0x0010);		// move.w 16(sp),-(sp)
	}
	Word(0x2f2f); Word(0x000e);			// move.l 14(sp),-(sp)
	Word(0x4ea8); Word(0x0006);			// jsr 6(a0)
	Word(0x2f5f); Word(0x000e);			// move.l (sp)+,14(sp)
	Word(0x7000 | LOOK_MENU_BAR);		// moveq #kind,d0
	Word(M68K_EMUL_OP_BEIGEBOX_WINDOWED);
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x4fef); Word(0x000a);			// lea 10(sp),sp
	Word(0x4ed0);						// jmp (a0)

	// In front of FrameRoundRect, which draws the ring around a default button. The
	// original's address comes back in a0
	lookProcs[LOOK_RING] = p;
	Word(0x7000 | LOOK_RING);			// moveq #kind,d0
	Word(M68K_EMUL_OP_BEIGEBOX_WINDOW);
	Word(0x4a40);						// tst.w d0
	Word(0x6602);						// bne.s done
	Word(0x4ed0);						// jmp (a0)
	Word(0x205f);						// done: movea.l (sp)+,a0
	Word(0x508f);						// addq.l #8,sp
	Word(0x4ed0);						// jmp (a0)

	// In front of MenuSelect and PopUpMenuSelect (see sticky_menus.cpp)
	uint32 stickyProcs[STICKY_KINDS];
	for (int kind = 0; kind < STICKY_KINDS; kind++) {
		stickyProcs[kind] = p;
		Word(0x7000 | kind);				// moveq #kind,d0
		Word(M68K_EMUL_OP_BEIGEBOX_MENU);
		Word(0x4ed0);						// jmp (a0)
	}

	// When the item was chosen in the host's menu bar (see host_menus.cpp): d0 = result
	uint32 menuChosenProc = p;
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x588f);						// addq.l #4,sp         startPt
	Word(0x2e80);						// move.l d0,(sp)
	Word(0x4ed0);						// jmp (a0)


	// Get the menu bar's drawing code: on the stack are the return address, 'MBDF' and
	// room for the result, a0 points to the menu list. Apple Menu Options puts a number
	// of its own (0xcdcd) in the list and answers to it with a patch of GetResource();
	// a program that puts GetResource() back as it found it when it started (EZVision)
	// removes that patch, and the ROM then jumped to a routine it didn't get.
	uint32 menuBarProc = p;
	Word(0x594f);						// subq.w	#4,sp
	Word(0x2f3c); Long(0x4d424446);		// move.l	#'MBDF',-(sp)
	Word(0x3f28); Word(0x0004);			// move.w	mbResID(a0),-(sp)
	Word(0x31fc); Word(0xffff); Word(0x0b9e);	// move.w	#-1,RomMapInsert
	Word(0xa9a0);						// GetResource()
	Word(0x201f);						// move.l	(sp)+,d0
	Word(0x6614);						// bne.s	1
	Word(0x594f);						// subq.w	#4,sp
	Word(0x2f3c); Long(0x4d424446);		// move.l	#'MBDF',-(sp)
	Word(0x4267);						// clr.w	-(sp)			The normal one
	Word(0x31fc); Word(0xffff); Word(0x0b9e);	// move.w	#-1,RomMapInsert
	Word(0xa9a0);						// GetResource()
	Word(0x201f);						// move.l	(sp)+,d0
	Word(0x205f);						//1 move.l	(sp)+,a0
	Word(0x584f);						// addq.w	#4,sp
	Word(0x2e80);						// move.l	d0,(sp)
	Word(0x4ed0);						// jmp		(a0)
	// NewIconSuite() in the system heap, for the Keyboard menu (see rsrc_patches.cpp).
	// Stack: return address, address for the suite, result
	uint32 systemIconSuiteProc = p;
	Word(0x2f38); Word(0x0118);			// move.l TheZone,-(sp)
	Word(0x21f8); Word(0x02a6); Word(0x0118);	// move.l SysZone,TheZone
	Word(0x558f);						// subq.l #2,sp
	Word(0x2f2f); Word(0x000a);			// move.l 10(sp),-(sp)
	Word(0x303c); Word(0x0207);			// move.w #$207,d0      NewIconSuite
	Word(0xabc9);						// _IconDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x21df); Word(0x0118);			// move.l (sp)+,TheZone
	Word(0x205f);						// movea.l (sp)+,a0
	Word(0x588f);						// addq.l #4,sp
	Word(0x3e80);						// move.w d0,(sp)
	Word(0x4ed0);						// jmp (a0)

	// Let the system carry out d0 = result, from one of its own menus
	uint32 systemMenuProc = p;
	Word(0x2f00);						// move.l d0,-(sp)
	Word(0xa9b5);						// _SystemMenu
	Word(0x4e75);						// rts

	// a2 = 16 bytes for the serial numbers of the running and the front process
	uint32 frontProc = p;
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x4852);						// pea (a2)
	Word(0x3f3c); Word(0x0037);			// move.w #$37,-(sp)    GetCurrentProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x558f);						// subq.l #2,sp
	Word(0x486a); Word(0x0008);			// pea 8(a2)
	Word(0x70ff);						// moveq #-1,d0
	Word(0x2f00);						// move.l d0,-(sp)
	Word(0x3f3c); Word(0x0039);			// move.w #$39,-(sp)    GetFrontProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x588f);						// addq.l #4,sp
	Word(0x4e75);						// rts

	// a2 = window; returns d0 = GetWVariant()
	uint32 windowVariantProc = p;
	Word(0x558f);						// subq.l #2,sp
	Word(0x2f0a);						// move.l a2,-(sp)
	Word(0xa80a);						// _GetWVariant
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x4e75);						// rts

	// Beige Box: bring the Finder to the front. a2 = cleared block with 0: process
	// serial number, 8: ProcessInfoRec; returns d3 = OSErr
	uint32 finderProc = p;
	Word(0x558f);						// loop: subq.l #2,sp   OSErr result
	Word(0x4852);						// pea (a2)
	Word(0x3f3c); Word(0x0038);			// move.w #$38,-(sp)    GetNextProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x6638);						// bne.s done
	Word(0x257c); Long(60); Word(8);	// move.l #60,8(a2)     processInfoLength
	Word(0x42aa); Word(0x000c);			// clr.l 12(a2)         processName
	Word(0x42aa); Word(0x0040);			// clr.l 64(a2)         processAppSpec
	Word(0x558f);						// subq.l #2,sp
	Word(0x4852);						// pea (a2)
	Word(0x486a); Word(0x0008);			// pea 8(a2)
	Word(0x3f3c); Word(0x003a);			// move.w #$3a,-(sp)    GetProcessInformation
	Word(0xa88f);						// _OSDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x66d0);						// bne.s loop
	Word(0x0caa); Long(0x4d414353); Word(0x001c);	// cmpi.l #'MACS',28(a2)  processSignature
	Word(0x66c6);						// bne.s loop
	Word(0x558f);						// subq.l #2,sp
	Word(0x4852);						// pea (a2)
	Word(0x3f3c); Word(0x003b);			// move.w #$3b,-(sp)    SetFrontProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x3600);						// done: move.w d0,d3
	Word(0x4e75);						// rts

	// Beige Box: open a volume in the Finder (see guest_drives.cpp). Called in the
	// Finder. a2 = block with 0: FSSpec, 70: target, 78: event, 86: process serial
	// number, 94: 'MACS', 102: reply (AEDescs are cleared); returns d3 = 0 if it worked
	uint32 openDriveProc = p;
	Word(0x7600);						// moveq #0,d3
	Word(0x558f);						// subq.l #2,sp         OSErr result
	Word(0x2f3c); Long(0x7369676e);		// move.l #'sign',-(sp)
	Word(0x486a); Word(0x005e);			// pea 94(a2)
	Word(0x4878); Word(0x0004);			// pea 4
	Word(0x486a); Word(0x0046);			// pea 70(a2)
	Word(0x303c); Word(0x0825);			// move.w #$0825,d0     AECreateDesc
	Word(0xa816);						// _Pack8
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x8640);						// or.w d0,d3
	Word(0x558f);						// subq.l #2,sp
	Word(0x2f3c); Long(0x61657674);		// move.l #'aevt',-(sp)
	Word(0x2f3c); Long(0x6f646f63);		// move.l #'odoc',-(sp)
	Word(0x486a); Word(0x0046);			// pea 70(a2)
	Word(0x3f3c); Word(0xffff);			// move.w #-1,-(sp)     kAutoGenerateReturnID
	Word(0x42a7);						// clr.l -(sp)          kAnyTransactionID
	Word(0x486a); Word(0x004e);			// pea 78(a2)
	Word(0x303c); Word(0x0b14);			// move.w #$0b14,d0     AECreateAppleEvent
	Word(0xa816);						// _Pack8
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x8640);						// or.w d0,d3
	Word(0x558f);						// subq.l #2,sp
	Word(0x486a); Word(0x004e);			// pea 78(a2)
	Word(0x2f3c); Long(0x2d2d2d2d);		// move.l #'----',-(sp)
	Word(0x2f3c); Long(0x66737320);		// move.l #'fss ',-(sp)
	Word(0x4852);						// pea (a2)
	Word(0x4878); Word(0x0046);			// pea 70
	Word(0x303c); Word(0x0a0f);			// move.w #$0a0f,d0     AEPutParamPtr
	Word(0xa816);						// _Pack8
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x8640);						// or.w d0,d3
	Word(0x558f);						// subq.l #2,sp
	Word(0x486a); Word(0x004e);			// pea 78(a2)
	Word(0x486a); Word(0x0066);			// pea 102(a2)
	Word(0x2f3c); Long(0x00000021);		// move.l #$21,-(sp)    kAENoReply + kAECanInteract
	Word(0x4267);						// clr.w -(sp)          kAENormalPriority
	Word(0x2f3c); Long(0xffffffff);		// move.l #-1,-(sp)     kAEDefaultTimeout
	Word(0x42a7);						// clr.l -(sp)
	Word(0x42a7);						// clr.l -(sp)
	Word(0x303c); Word(0x0d17);			// move.w #$0d17,d0     AESend
	Word(0xa816);						// _Pack8
	Word(0x301f);						// move.w (sp)+,d0
	Word(0x8640);						// or.w d0,d3
	Word(0x558f);						// subq.l #2,sp
	Word(0x486a); Word(0x004e);			// pea 78(a2)
	Word(0x303c); Word(0x0204);			// move.w #$0204,d0     AEDisposeDesc
	Word(0xa816);						// _Pack8
	Word(0x486a); Word(0x0046);			// pea 70(a2)           (same result word)
	Word(0x303c); Word(0x0204);			// move.w #$0204,d0     AEDisposeDesc
	Word(0xa816);						// _Pack8
	Word(0x486a); Word(0x0056);			// pea 86(a2)
	Word(0x3f3c); Word(0x0037);			// move.w #$37,-(sp)    GetCurrentProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x486a); Word(0x0056);			// pea 86(a2)
	Word(0x3f3c); Word(0x003b);			// move.w #$3b,-(sp)    SetFrontProcess
	Word(0xa88f);						// _OSDispatch
	Word(0x548f);						// addq.l #2,sp
	Word(0x4e75);						// rts

	vidDrvrDir = p;						// Driver directory
	Offs(0x02, videoDrvr);				// sMacOS68020
	EndOfList();

	defaultGamma = p;					// Gamma table
	Long(38 + 0x100);					// Length
	Word(0x2000);						// Resource ID
	String("Mac HiRes Std Gamma");
	Word(0);							// Version
	Word(0);							// Type
	Word(0);							// FormulaSize
	Word(1);							// ChanCnt
	Word(0x0100);						// DataCnt
	Word(8);							// ChanWidth
	Long(0x0005090B); Long(0x0E101315); Long(0x17191B1D); Long(0x1E202224);
	Long(0x2527282A); Long(0x2C2D2F30); Long(0x31333436); Long(0x37383A3B);
	Long(0x3C3E3F40); Long(0x42434445); Long(0x4748494A); Long(0x4B4D4E4F);
	Long(0x50515254); Long(0x55565758); Long(0x595A5B5C); Long(0x5E5F6061);
	Long(0x62636465); Long(0x66676869); Long(0x6A6B6C6D); Long(0x6E6F7071);
	Long(0x72737475); Long(0x76777879); Long(0x7A7B7C7D); Long(0x7E7F8081);
	Long(0x81828384); Long(0x85868788); Long(0x898A8B8C); Long(0x8C8D8E8F);
	Long(0x90919293); Long(0x94959596); Long(0x9798999A); Long(0x9B9B9C9D);
	Long(0x9E9FA0A1); Long(0xA1A2A3A4); Long(0xA5A6A6A7); Long(0xA8A9AAAB);
	Long(0xABACADAE); Long(0xAFB0B0B1); Long(0xB2B3B4B4); Long(0xB5B6B7B8);
	Long(0xB8B9BABB); Long(0xBCBCBDBE); Long(0xBFC0C0C1); Long(0xC2C3C3C4);
	Long(0xC5C6C7C7); Long(0xC8C9CACA); Long(0xCBCCCDCD); Long(0xCECFD0D0);
	Long(0xD1D2D3D3); Long(0xD4D5D6D6); Long(0xD7D8D9D9); Long(0xDADBDCDC);
	Long(0xDDDEDFDF); Long(0xE0E1E1E2); Long(0xE3E4E4E5); Long(0xE6E7E7E8);
	Long(0xE9E9EAEB); Long(0xECECEDEE); Long(0xEEEFF0F1); Long(0xF1F2F3F3);
	Long(0xF4F5F5F6); Long(0xF7F8F8F9); Long(0xFAFAFBFC); Long(0xFCFDFEFF);

	gammaDir = p;						// Gamma directory
	Offs(0x80, defaultGamma);
	EndOfList();

	for (m = VideoMonitors.begin(); m != mend; ++m)
		sRsrcVideo.push_back(VMonitor(**m, videoType, videoName, vidDrvrDir, gammaDir));

	// CPU sResource
	cpuType = p;						// Literals
	Word(10); Word(3); Word(0); Word(24);	// CPU 68020
	cpuName = p;
	String("CPU_68020");
	cpuMajor = p;
	Long(0); Long(0x7fffffff);
	cpuMinor = p;
	Long(0xf0800000); Long(0xf0ffffff);

	sRsrcCPU = p;
	Offs(0x01, cpuType);				// Type descriptor
	Offs(0x02, cpuName);				// CPU name
	Offs(0x81, cpuMajor);				// Major RAM space
	Offs(0x82, cpuMinor);				// Minor RAM space
	EndOfList();

	// Ethernet sResource
	etherType = p;						// Literals
	Word(4); Word(1); Word(1); Word(0x4232);	// Network Ethernet Apple 'B2'
	etherName = p;
	String("Network_Ethernet_Apple_BasiliskII");

	etherDrvr = p;						// Video driver
	Long(0x88);							// Length
	Word(0x4400); Word(0); Word(0); Word(0);
	Word(0x4a);							// Open offset
	Word(0x4e);							// Prime offset
	Word(0x52);							// Control offset
	Word(0x4e);							// Status offset
	Word(0x82);							// Close offset
	PString(".ENET");
	Word(0x0111); Word(0x8000);			// Driver version
	Word(0);
	PString("1.1.1  ");
	PString("Basilisk II Ethernet Network Driver");
	Word(M68K_EMUL_OP_ETHER_OPEN);		// Open()
	Word(0x4e75);
	Word(0x70ef);						// Prime()/Status()
	Word(0x600c);
	Word(M68K_EMUL_OP_ETHER_CONTROL);	// Control()
	Word(0x0c68); Word(0x0001); Word(0x001a);
	Word(0x6602);
	Word(0x4e75);
	Word(0x3228); Word(0x0006);			// IOReturn
	Word(0x0801); Word(0x0009);
	Word(0x670c);
	Word(0x4a40);
	Word(0x6f02);
	Word(0x4240);
	Word(0x3140); Word(0x0010);
	Word(0x4e75);
	Word(0x4a40);
	Word(0x6f04);
	Word(0x4240);
	Word(0x4e75);
	Word(0x2f38); Word(0x08fc);
	Word(0x4e75);
	Word(0x70e8);						// Close()
	Word(0x4e75);

	etherDrvrDir = p;					// Driver directory
	Offs(0x02, etherDrvr);				// sMacOS68020
	EndOfList();

	sRsrcEther = p;
	Offs(0x01, etherType);				// Type descriptor
	Offs(0x02, etherName);				// Driver name
	Offs(0x04, etherDrvrDir);			// Driver directory
	Rsrc(0x07, 2);						// Flags: OpenAtStart
	Rsrc(0x08, 0x4232);					// Hardware device ID ('B2')
	EndOfList();

	// sResource directory
	sRsrcDir = p;
	Offs(0x01, sRsrcBoard);
	for (m = VideoMonitors.begin(), i = 0; m != mend; ++m, ++i)
		Offs((*m)->get_slot_id(), sRsrcVideo[i]);
	Offs(0xf0, sRsrcCPU);
	Offs(0xf1, sRsrcEther);
	EndOfList();

	// Format/header block
	Offs(0, sRsrcDir);					// sResource directory
	Long(p + 16);						// Length of declaration data
	Long(0);							// CRC (calculated later)
	Word(0x0101);						// Rev. level, format
	Long(0x5a932bc7);					// Test pattern
	Word(0x000f);						// Byte lanes

	// Copy slot ROM to Mac ROM
	slot_rom_size = p;
	memcpy(ROMBaseHost + ROMSize - slot_rom_size, srom, slot_rom_size);
	SlotROMResizeFilter = ROMBaseMac + ROMSize - slot_rom_size + resizeFilter;
	SlotROMResizeProc = ROMBaseMac + ROMSize - slot_rom_size + resizeProc;
	SlotROMNewDeskProc = ROMBaseMac + ROMSize - slot_rom_size + newDeskProc;
	SlotROMCopyDeskProc = ROMBaseMac + ROMSize - slot_rom_size + copyDeskProc;
	SlotROMSetDeskProc = ROMBaseMac + ROMSize - slot_rom_size + setDeskProc;
	SlotROMAlertVolumeProc = ROMBaseMac + ROMSize - slot_rom_size + alertVolumeProc;
	for (int kind = 0; kind < LOOK_KINDS; kind++)
		SlotROMLookProcs[kind] = ROMBaseMac + ROMSize - slot_rom_size + lookProcs[kind];
	for (int kind = 0; kind < STICKY_KINDS; kind++)
		SlotROMStickyProcs[kind] = ROMBaseMac + ROMSize - slot_rom_size + stickyProcs[kind];
	SlotROMMenuBarProc = ROMBaseMac + ROMSize - slot_rom_size + menuBarProc;
	SlotROMSystemIconSuiteProc = ROMBaseMac + ROMSize - slot_rom_size + systemIconSuiteProc;
	SlotROMMenuChosenProc = ROMBaseMac + ROMSize - slot_rom_size + menuChosenProc;
	SlotROMSystemMenuProc = ROMBaseMac + ROMSize - slot_rom_size + systemMenuProc;
	SlotROMFrontProc = ROMBaseMac + ROMSize - slot_rom_size + frontProc;
	SlotROMWindowVariantProc = ROMBaseMac + ROMSize - slot_rom_size + windowVariantProc;
	SlotROMTrackControl = ROMBaseMac + ROMSize - slot_rom_size + trackControl;
	SlotROMGetMouse = ROMBaseMac + ROMSize - slot_rom_size + getMouse;
	SlotROMOpenDriveProc = ROMBaseMac + ROMSize - slot_rom_size + openDriveProc;
	SlotROMFinderProc = ROMBaseMac + ROMSize - slot_rom_size + finderProc;
	SlotROMTestControlProc = ROMBaseMac + ROMSize - slot_rom_size + testControlProc;
	SlotROMLaunchDone = ROMBaseMac + ROMSize - slot_rom_size + launchDone;
	SlotROMTempMaxMemProc = ROMBaseMac + ROMSize - slot_rom_size + tempMaxMemProc;
	SlotROMTempNewHandleProc = ROMBaseMac + ROMSize - slot_rom_size + tempNewHandleProc;
	SlotROMTempHandleProc = ROMBaseMac + ROMSize - slot_rom_size + tempHandleProc;

	// Calculate checksum
	ChecksumSlotROM();
	return true;
}

/*
 *  Calculate slot ROM checksum (in-place)
 */

void ChecksumSlotROM(void)
{
	// Calculate CRC
	uint8 *p = ROMBaseHost + ROMSize - slot_rom_size;
	p[slot_rom_size - 12] = 0;
	p[slot_rom_size - 11] = 0;
	p[slot_rom_size - 10] = 0;
	p[slot_rom_size - 9] = 0;
	uint32 crc = 0;
	for (int i=0; i<slot_rom_size; i++) {
		crc = (crc << 1) | (crc >> 31);
		crc += p[i];
	}
	p[slot_rom_size - 12] = crc >> 24;
	p[slot_rom_size - 11] = crc >> 16;
	p[slot_rom_size - 10] = crc >> 8;
	p[slot_rom_size - 9] = crc;
}
