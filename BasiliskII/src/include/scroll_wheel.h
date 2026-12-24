/*
 *  scroll_wheel.h - Beige Box: the host's scroll wheel or trackpad moves the
 *                   old Mac's scroll bars
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef SCROLL_WHEEL_H
#define SCROLL_WHEEL_H

struct M68kRegisters;

extern void ScrollWheel(int down, int right);		// Lines; negative = up, left
extern void ScrollPointer(int x, int y);			// Where to scroll; -1 = under the old Mac's pointer
extern bool ScrollPending(void);
extern void ScrollTick(void);						// 60 times a second
extern void ScrollReset(void);						// The old Mac restarted

extern void ScrollGNEFilter(const M68kRegisters *r);	// From our GetNextEvent filter
extern void ScrollTrackControl(M68kRegisters *r);		// From our TrackControl()
extern void ScrollGetMouse(M68kRegisters *r);			// From our GetMouse()

#endif
