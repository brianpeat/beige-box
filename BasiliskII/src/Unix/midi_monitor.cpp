/*
 *  midi_monitor.cpp - Watch the MIDI going through a serial port, and silence it
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#include <atomic>
#include <mutex>
#include <string.h>

#include "midi_monitor.h"

namespace {

// Where a stream of MIDI bytes is
struct Stream {
	unsigned char msg[3];		// Message in progress, with its status byte
	int len;					// Bytes of it so far, the status byte included (0 = none)
	unsigned char running;		// Status that data bytes without one belong to
	bool sysex;
};

std::atomic<bool> seen(false);
std::atomic<unsigned> count_out(0), count_in(0);

int message_length(unsigned char status)
{
	if (status < 0xf0)
		return (status & 0xe0) == 0xc0 ? 2 : 3;		// Program change and channel pressure
	return status == 0xf2 ? 3 : (status == 0xf1 || status == 0xf3) ? 2 : 1;
}

} // namespace

struct MIDIMonitor {
	std::mutex lock;
	Stream out, in;
	bool used;
	bool on[16][128];			// Notes that sound
};

MIDIMonitor *MIDIMonitorCreate(void)
{
	MIDIMonitor *m = new MIDIMonitor;
	memset(&m->out, 0, sizeof(m->out));
	memset(&m->in, 0, sizeof(m->in));
	memset(m->on, 0, sizeof(m->on));
	m->used = false;
	return m;
}

void MIDIMonitorDestroy(MIDIMonitor *m)
{
	delete m;
}

// Returns true when the byte completes a message, which is then in s.msg
static bool feed(Stream &s, unsigned char c)
{
	if (c >= 0xf8)
		return false;					// Real-time: may be in the middle of another message
	if (c & 0x80) {
		const bool ended = s.sysex;
		s.sysex = (c == 0xf0);
		s.running = c < 0xf0 ? c : 0;
		s.len = 0;
		if (c == 0xf7 || s.sysex)
			return ended && c == 0xf7;
		s.msg[s.len++] = c;
	} else {
		if (s.sysex)
			return false;
		if (s.len == 0) {
			if (s.running == 0)
				return false;
			s.msg[s.len++] = s.running;
		}
		s.msg[s.len++] = c;
	}
	if (s.len < message_length(s.msg[0]))
		return false;
	s.len = 0;
	return true;
}

void MIDIMonitorOut(MIDIMonitor *m, const unsigned char *data, int len)
{
	if (m == NULL)
		return;
	std::lock_guard<std::mutex> guard(m->lock);
	for (int i = 0; i < len; i++) {
		if (!feed(m->out, data[i]))
			continue;
		m->used = true;
		seen = true;
		count_out++;
		if (data[i] & 0x80)
			continue;					// System exclusive or a message of one byte
		const unsigned char *msg = m->out.msg;
		const int type = msg[0] & 0xf0, channel = msg[0] & 0x0f;
		if (type == 0x90)
			m->on[channel][msg[1]] = msg[2] > 0;
		else if (type == 0x80)
			m->on[channel][msg[1]] = false;
		// All notes off isn't believed: many instruments ignore it
	}
}

void MIDIMonitorIn(MIDIMonitor *m, const unsigned char *data, int len)
{
	if (m == NULL)
		return;
	std::lock_guard<std::mutex> guard(m->lock);
	for (int i = 0; i < len; i++)
		if (feed(m->in, data[i])) {
			seen = true;
			count_in++;
		}
}

bool MIDIMonitorUsed(MIDIMonitor *m)
{
	if (m == NULL)
		return false;
	std::lock_guard<std::mutex> guard(m->lock);
	return m->used;
}

std::string MIDIMonitorSilence(MIDIMonitor *m, bool in_stream)
{
	std::string s;
	if (m == NULL)
		return s;
	std::lock_guard<std::mutex> guard(m->lock);
	const Stream &o = m->out;
	if (in_stream && o.sysex)
		s += '\xf7';
	for (int c = 0; c < 16; c++) {
		for (int n = 0; n < 128; n++)
			if (m->on[c][n]) {
				s += (char)(0x80 | c);
				s += (char)n;
				s += (char)64;
			}
		// Sustain pedal up, all notes off, all sound off
		static const unsigned char controls[] = {64, 123, 120};
		for (unsigned char k : controls) {
			s += (char)(0xb0 | c);
			s += (char)k;
			s += (char)0;
		}
	}
	memset(m->on, 0, sizeof(m->on));
	if (in_stream) {
		// The old Mac doesn't know about all this. Repeat what the rest of its
		// message, or data bytes without a status byte, need to have before them.
		if (o.sysex)
			s += '\xf7';			// The rest of it means nothing now
		else if (o.len > 0)
			s.append((const char *)o.msg, o.len);
		else if (o.running)
			s += (char)o.running;
		else
			s += '\xf7';
	}
	return s;
}

bool MIDISeen(void)
{
	return seen;
}

unsigned MIDICountOut(void)
{
	return count_out;
}

unsigned MIDICountIn(void)
{
	return count_in;
}
