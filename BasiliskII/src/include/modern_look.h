/*
 *  modern_look.h - Beige Box: an OS X look for the old Mac's windows, controls and menus
 */

#ifndef MODERN_LOOK_H
#define MODERN_LOOK_H

struct M68kRegisters;

// What our code in slot_rom.cpp is wrapped around: 'WDEF' 0 and 124, 'CDEF' 0, 1 and 63,
// 'MDEF' 0, 'MBDF' 0 and FrameRoundRect
enum { LOOK_WINDOW, LOOK_PALETTE, LOOK_BUTTON, LOOK_SCROLL_BAR, LOOK_POPUP, LOOK_MENU, LOOK_MENU_BAR, LOOK_RING, LOOK_KINDS };

extern void ModernLookSet(bool on);									// From any thread
extern bool ModernLookPending(void);								// There's something for the filter to do
extern void ModernLookReset(void);									// The old Mac restarted
extern void ModernLookInstall(void);								// It has started up
extern void ModernLookResource(uint32 type, int16 id, uint8 *p, uint32 size);	// Loaded from disk or ROM
extern void ModernLookGNEFilter(const M68kRegisters *r);			// From our GetNextEvent filter
extern void ModernLookBefore(M68kRegisters *r);						// One of these is about to run (d0 says which),
extern void ModernLookAfter(M68kRegisters *r);						// and has run

#endif
