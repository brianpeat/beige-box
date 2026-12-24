/*
 *  via.cpp - VIA timer 1 emulation
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#include "sysdeps.h"

#include <pthread.h>
#include <time.h>

#include "cpu_emulation.h"
#include "main.h"
#include "scc.h"
#include "via.h"

uint32 HWRegsBaseMac = 0;

namespace {

// Registers of the 6522, 512 bytes apart
enum {
	vT1C = 4, vT1CH = 5,		// Timer 1 counter
	vT1L = 6, vT1LH = 7,		// Timer 1 latch
	vACR = 11, vIFR = 13, vIER = 14
};
const uint8 T1 = 0x40;			// Timer 1 in IFR and IER; free-running mode in ACR

const uint64 VIA_CLOCK = 783360;		// Hz
const uint64 MIN_PERIOD_NS = 100000;	// Faster timers would leave no time for the program
const int MAX_LATE = 16;				// Ticks to catch up on after a delay

pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;	// Guards everything below
pthread_cond_t cond = PTHREAD_COND_INITIALIZER;
pthread_t thread;
bool thread_active = false, quit = false;
uint16 latch = 0;
uint8 acr = 0, ier = 0, ifr = 0;
uint64 deadline = 0;			// When the timer reaches zero (0 = stopped)
int ticks = 0;					// Interrupts the Mac hasn't had yet

uint64 now_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
}

uint64 period_ns(void)
{
	uint64 p = (latch + 2) * 1000000000ULL / VIA_CLOCK;
	return p < MIN_PERIOD_NS ? MIN_PERIOD_NS : p;
}

void *timer_func(void *)
{
	pthread_mutex_lock(&lock);
	while (!quit) {
		uint64 now = now_ns();
		if (deadline == 0) {
			pthread_cond_wait(&cond, &lock);
		} else if (now < deadline) {
			CondWaitNs(&cond, &lock, deadline - now);
		} else {
			ifr |= T1;
			if (ier & T1) {
				if (ticks < MAX_LATE)
					ticks++;
				SetInterruptFlag(INTFLAG_VIA);
				TriggerInterrupt();
			}
			if (acr & T1) {
				deadline += period_ns();
				if (deadline + MAX_LATE * period_ns() < now)
					deadline = now + period_ns();	// This computer was asleep
			} else
				deadline = 0;
		}
	}
	pthread_mutex_unlock(&lock);
	return NULL;
}

// Counter value, as far as a program can tell
uint16 counter(void)
{
	uint64 now = now_ns();
	return deadline > now ? (deadline - now) * VIA_CLOCK / 1000000000ULL : 0;
}

// Returns false if the register is plain memory
bool via_read(int reg, uint8 &v)
{
	bool handled = true;
	pthread_mutex_lock(&lock);
	switch (reg) {
		case vT1C: v = counter(); ifr &= ~T1; break;
		case vT1CH: v = counter() >> 8; break;
		case vT1L: v = latch; break;
		case vT1LH: v = latch >> 8; break;
		case vACR: v = acr; break;
		case vIFR: v = ifr | (ifr & ier ? 0x80 : 0); break;
		case vIER: v = ier | 0x80; break;
		default: handled = false;
	}
	pthread_mutex_unlock(&lock);
	return handled;
}

bool via_write(int reg, uint8 v)
{
	bool handled = true;
	pthread_mutex_lock(&lock);
	switch (reg) {
		case vT1C: case vT1L:
			latch = (latch & 0xff00) | v;
			break;
		case vT1CH:						// Starts the timer
			latch = (latch & 0xff) | v << 8;
			ifr &= ~T1;
			ticks = 0;
			deadline = now_ns() + period_ns();
			pthread_cond_signal(&cond);
			break;
		case vT1LH:
			latch = (latch & 0xff) | v << 8;
			ifr &= ~T1;
			break;
		case vACR:
			acr = v;
			break;
		case vIFR:
			ifr &= ~v;
			break;
		case vIER:						// Bit 7: turn the other bits on or off
			if (v & 0x80)
				ier |= v & 0x7f;
			else
				ier &= ~v;
			if (!(ier & T1)) {
				ticks = 0;
				if (acr & T1)
					deadline = 0;		// Nobody is listening to a free-running timer
			} else if ((acr & T1) && deadline == 0 && latch) {
				deadline = now_ns() + period_ns();
				pthread_cond_signal(&cond);
			}
			break;
		default:
			handled = false;
	}
	pthread_mutex_unlock(&lock);
	return handled;
}

} // namespace


/*
 *  Public interface
 */

void VIAInit(uint32 hw_base_mac)
{
	VIAReset();
	quit = false;
	if (!thread_active)
		thread_active = (pthread_create(&thread, NULL, timer_func, NULL) == 0);
	HWRegsBaseMac = hw_base_mac;
}

void VIAExit(void)
{
	HWRegsBaseMac = 0;
	if (!thread_active)
		return;
	pthread_mutex_lock(&lock);
	quit = true;
	pthread_cond_signal(&cond);
	pthread_mutex_unlock(&lock);
	pthread_join(thread, NULL);
	thread_active = false;
}

void VIAReset(void)
{
	pthread_mutex_lock(&lock);
	acr = ier = ifr = 0;
	latch = 0;
	deadline = 0;
	ticks = 0;
	pthread_mutex_unlock(&lock);
}

void VIAInterrupt(void)
{
	for (int i = 0; i < MAX_LATE; i++) {
		pthread_mutex_lock(&lock);
		bool due = ticks > 0;
		if (due) {
			ticks--;
			ifr |= T1;
		}
		pthread_mutex_unlock(&lock);
		if (!due)
			break;
		uint32 routine = ReadMacInt32(0x1aa);		// Lvl1DT, entry for timer 1
		if (routine == 0)
			break;
		M68kRegisters r;
		memset(&r, 0, sizeof(r));
		r.a[1] = ReadMacInt32(0x1d4);				// VIA, as the Mac's own dispatcher passes it
		const int level = Get68kInterruptLevel();	// Some routines (EZVision's) return with a lower one
		Execute68k(routine, &r);
		Set68kInterruptLevel(level);
	}
}

uint32 HWRegsRead(uint32 addr)
{
	uint32 offset = addr - HWRegsBaseMac;
	if (offset < SCC_WINDOW && SCCBaseMac)
		return SCCRead(offset);
	uint8 v;
	if (offset >= VIA_OFFSET && via_read((offset - VIA_OFFSET) >> 9, v))
		return v;
	return *Mac2HostAddr(addr);
}

void HWRegsWrite(uint32 addr, uint32 value)
{
	uint32 offset = addr - HWRegsBaseMac;
	if (offset < SCC_WINDOW && SCCBaseMac)
		SCCWrite(offset, value);
	else if (offset < VIA_OFFSET || !via_write((offset - VIA_OFFSET) >> 9, value))
		*Mac2HostAddr(addr) = value;
}
