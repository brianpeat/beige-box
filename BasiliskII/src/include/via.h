/*
 *  via.h - VIA timer 1 emulation
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef VIA_H
#define VIA_H

#include <pthread.h>
#include <time.h>

/*
 *  Basilisk II replaces what the Mac OS does with the VIA (ticks, ADB, clock),
 *  and points its address at scratch RAM. Older music software (Deluxe Music, for
 *  one) uses the chip's timer 1 to keep time while it plays, so this module
 *  emulates that timer. The other registers are still just memory.
 */

// Chip registers that are emulated live in one block of the scratch RAM, so that
// memory accesses need only one check: the SCC at its start, the VIA at VIA_OFFSET
extern uint32 HWRegsBaseMac;			// 0 = disabled
const uint32 HW_REGS_SIZE = 0x3000;
const uint32 VIA_OFFSET = 0x1000;

extern void VIAInit(uint32 hw_base_mac);
extern void VIAExit(void);
extern void VIAReset(void);
extern void VIAInterrupt(void);			// Call the Mac's timer 1 interrupt routine

// Byte access from the CPU
extern uint32 HWRegsRead(uint32 addr);
extern void HWRegsWrite(uint32 addr, uint32 value);

// Wait for a condition, or at most this long. Unlike pthread_cond_timedwait() alone
// it isn't thrown off when the host's clock is set.
static inline void CondWaitNs(pthread_cond_t *cond, pthread_mutex_t *lock, uint64 ns)
{
	struct timespec ts;
#ifdef __APPLE__
	ts.tv_sec = ns / 1000000000ULL;
	ts.tv_nsec = ns % 1000000000ULL;
	pthread_cond_timedwait_relative_np(cond, lock, &ts);
#else
	clock_gettime(CLOCK_REALTIME, &ts);
	ns += ts.tv_nsec;
	ts.tv_sec += ns / 1000000000ULL;
	ts.tv_nsec = ns % 1000000000ULL;
	pthread_cond_timedwait(cond, lock, &ts);
#endif
}

#endif
