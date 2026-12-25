/*
 *  midi_coremidi.h - Bridge an emulated serial port to CoreMIDI virtual ports
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#ifndef MIDI_COREMIDI_H
#define MIDI_COREMIDI_H

#include <string>
#include <vector>

/*
 *  A MIDIBridge owns one CoreMIDI virtual source and one virtual destination,
 *  both named after the emulated port (e.g. "Midi Mac Modem Port").
 *
 *  - Bytes the emulated Mac writes to the serial port are parsed into
 *    complete MIDI messages and published on the virtual source, so host
 *    apps see them as a MIDI input.
 *  - MIDI sent by host apps to the virtual destination is turned back into
 *    a raw byte stream that the emulated Mac reads from the serial port.
 *
 *  The endpoints exist for the whole emulator session, so connections made in
 *  host apps survive the Mac side opening and closing the port.  While the Mac
 *  has the port open, the bridge is "attached": the emulator side talks to it
 *  through a socket file descriptor, so the existing poll()-based serial I/O
 *  threads work unchanged.
 */

struct MIDIBridge;

// Create the virtual endpoints. 'name' is the full endpoint name.
// Returns NULL if CoreMIDI is unavailable.
extern MIDIBridge *MIDIBridgeCreate(const char *name);

// Destroy the endpoints (detaches first if needed).
extern void MIDIBridgeDestroy(MIDIBridge *bridge);

// Start a session: returns the emulator-side file descriptor (read = MIDI from
// host, write = MIDI to host), or -1 on error. The caller owns and closes it.
extern int MIDIBridgeAttach(MIDIBridge *bridge);

// End a session (after the caller has closed its file descriptor).
extern void MIDIBridgeDetach(MIDIBridge *bridge);

// Direct byte access, used by the emulated SCC serial chip.
// Bytes sent here are parsed and published on the virtual source.
extern void MIDIBridgeSend(MIDIBridge *bridge, const unsigned char *data, int len);
// Turn off all notes in the host apps that listen (nothing if no MIDI was sent).
extern void MIDIBridgeSilence(MIDIBridge *bridge);
// Fetch one byte that host apps sent to the virtual destination.
// Only bytes that arrive while no file descriptor session is attached are queued.
extern bool MIDIBridgeReceive(MIDIBridge *bridge, unsigned char *byte);
// Discard queued received bytes.
extern void MIDIBridgeFlushReceive(MIDIBridge *bridge);
// Called (on a CoreMIDI thread) whenever bytes are queued for MIDIBridgeReceive.
extern void MIDIBridgeSetReceiveNotify(void (*notify)(void));

/*
 *  Connections straight to the host's other MIDI ports (interfaces, keyboards, other
 *  apps), so that no other app has to route the virtual ports. They work next to those.
 *  A connection stays when the device is unplugged, and works again when it's back.
 */

enum {
	MIDI_PLAYS_TO,				// The Mac's MIDI goes to this host port
	MIDI_LISTENS_TO				// The Mac gets this host port's MIDI
};

struct MIDIHostPort {
	int id;						// CoreMIDI's unique ID
	std::string name;			// As shown in other MIDI apps (UTF-8)
	bool present;				// false: it's connected, but unplugged now
	bool connected;
};

// The host's ports, without Beige Box's own, then the connected ones that aren't there
extern std::vector<MIDIHostPort> MIDIBridgeHostPorts(MIDIBridge *bridge, int direction);
// The port is found by its ID, or by its name if there's none with that ID
extern void MIDIBridgeConnect(MIDIBridge *bridge, int direction, int id, const char *name, bool on);
extern const char *MIDIBridgeName(MIDIBridge *bridge);

// Bridges for the two Mac serial ports (0 = modem, 1 = printer), or NULL.
extern MIDIBridge *MIDIPortBridge[2];

// Byte-stream to MIDI message parser, exposed for testing.
// Calls emit(msg, len, ctx) once per complete message; SysEx may arrive in
// several chunks (the first starts with 0xF0, the last ends with 0xF7).
struct MIDIStreamParser {
	unsigned char msg[3];		// Current non-SysEx message
	int msg_len;				// Bytes in msg
	int msg_need;				// Total bytes needed for msg (0 = no status)
	unsigned char running;		// Running status (channel messages only)
	bool in_sysex;
	unsigned char sysex[256];	// SysEx chunk buffer
	int sysex_len;
};

typedef void (*MIDIEmitFunc)(const unsigned char *msg, int len, void *ctx);

extern void MIDIStreamParserReset(MIDIStreamParser *p);
extern void MIDIStreamParserFeed(MIDIStreamParser *p, const unsigned char *data, int len,
                                 MIDIEmitFunc emit, void *ctx);

#endif
