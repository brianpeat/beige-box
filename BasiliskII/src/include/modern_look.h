/*
 *  modern_look.h - Beige Box: an OS X look for the old Mac's windows
 */

#ifndef MODERN_LOOK_H
#define MODERN_LOOK_H

struct M68kRegisters;

extern void ModernLookSet(bool on);									// From any thread
extern bool ModernLookPending(void);								// There's something for the filter to do
extern void ModernLookReset(void);									// The old Mac restarted
extern void ModernLookResource(uint32 type, int16 id, uint8 *p, uint32 size);	// Loaded from disk or ROM
extern void ModernLookGNEFilter(const M68kRegisters *r);			// From our GetNextEvent filter
extern void ModernLookBefore(M68kRegisters *r);						// The window routine ('WDEF') is about to run,
extern void ModernLookWindow(M68kRegisters *r);						// and has run

#endif
