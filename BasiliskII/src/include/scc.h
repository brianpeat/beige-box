/*
 *  scc.h - Zilog 8530 SCC serial chip emulation (for MIDI interfaces)
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef SCC_H
#define SCC_H

/*
 *  Basilisk II normally replaces the Mac serial driver and points the SCC
 *  hardware base address at scratch RAM. Music software of the era (OMS,
 *  MIDI Manager's Apple MIDI Driver, Deluxe Music, ...) bypasses the serial
 *  driver and programs the SCC directly, so this module emulates the chip's
 *  registers at a dedicated address. Bytes written to a channel go to the
 *  MIDI bridge of that port; bytes from the bridge arrive as received data,
 *  with the level 4 interrupt the real hardware would raise.
 *
 *  Channel A is the modem port, channel B the printer port.
 */

// Mac address of the emulated SCC registers (0 = disabled).
// Register layout (Mac II and later): +0 B control, +2 A control,
// +4 B data, +6 A data. The window is SCC_WINDOW bytes.
extern uint32 SCCBaseMac;
const uint32 SCC_WINDOW = 16;

extern void SCCInit(uint32 base_mac);
extern void SCCExit(void);
extern void SCCReset(void);
// The Mac port (0 = modem, 1 = printer) is connected to something else now
extern void SCCPortChanged(int port);

// Register access from the CPU
extern uint32 SCCRead(uint32 offset);
extern void SCCWrite(uint32 offset, uint32 value);

// True if the SCC is requesting an interrupt (level 4)
extern bool SCCInterruptPending(void);

#endif
