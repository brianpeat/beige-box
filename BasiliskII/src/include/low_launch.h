/*
 *  low_launch.h - Beige Box: old programs get their memory below 16 MB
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

#ifndef LOW_LAUNCH_H
#define LOW_LAUNCH_H

extern void LowLaunchReset(void);						// The old Mac restarted
extern void LowLaunchTick(void);						// 60 times a second
extern void LowLaunchGNEFilter(void);					// From our GetNextEvent filter
extern void LowLaunch(M68kRegisters *r);				// From our _Launch, before
extern void LowLaunchDone(const M68kRegisters *r);		// and after

#endif
