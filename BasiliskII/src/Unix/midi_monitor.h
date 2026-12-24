/*
 *  midi_monitor.h - Watch the MIDI going through a serial port, and silence it
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef MIDI_MONITOR_H
#define MIDI_MONITOR_H

#include <string>

// One for each port that can carry MIDI: a CoreMIDI bridge or a serial device
struct MIDIMonitor;

extern MIDIMonitor *MIDIMonitorCreate(void);
extern void MIDIMonitorDestroy(MIDIMonitor *m);

// Bytes that left for, or came from, the outside. Any thread, in order.
extern void MIDIMonitorOut(MIDIMonitor *m, const unsigned char *data, int len);
extern void MIDIMonitorIn(MIDIMonitor *m, const unsigned char *data, int len);

// Has the old Mac sent any MIDI through this port?
extern bool MIDIMonitorUsed(MIDIMonitor *m);

// Messages that turn off every note, to be sent right away. With in_stream, they
// go into the old Mac's own stream of bytes: whatever message they interrupt can
// go on after them. Forgets the notes that were on.
extern std::string MIDIMonitorSilence(MIDIMonitor *m, bool in_stream);

// For the lights: has there been MIDI on any port, and how many messages went
// each way (without the clock and active sensing, which would never stop)
extern bool MIDISeen(void);
extern unsigned MIDICountOut(void);
extern unsigned MIDICountIn(void);

// Turn off all notes on every port that has sent MIDI (in serial_unix.cpp)
extern void MIDIPanic(void);

#endif
