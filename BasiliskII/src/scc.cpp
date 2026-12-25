/*
 *  scc.cpp - Zilog 8530 SCC serial chip emulation (for MIDI interfaces)
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This models the parts of the Z8530 that asynchronous serial software uses:
 *  the register pointer, write/read registers, receive and transmit data,
 *  interrupt enables, interrupt pending bits, and the status-modified vector
 *  read from channel B's RR2 that the Mac ROM uses to dispatch through
 *  Lvl2DT. Synchronous (SDLC/LocalTalk) modes are not modeled.
 *
 *  Bytes go to the port's MIDI bridge or to a real serial device (SerialLink),
 *  which also gets the speed and format that the registers ask for.
 *
 *  Transmit timing is: a byte is handed over at once, but the transmit buffer
 *  stays busy for one byte time (320 us for MIDI at 31250 baud) before it
 *  reports empty and raises its interrupt. Real software depends on
 *  that delay; an instant "buffer empty" interrupt races with code that
 *  updates its own state right after writing a byte, and can hang it.
 */

#include "sysdeps.h"

#include <stdlib.h>
#include <pthread.h>
#include <time.h>
#include <errno.h>

#include "cpu_emulation.h"
#include "main.h"
#include "scc.h"
#include "via.h"

#ifdef HAVE_FRAMEWORK_COREMIDI
#include "midi_coremidi.h"
#endif
#include "serial_link.h"

#define DEBUG 0
#include "debug.h"


uint32 SCCBaseMac = 0;

namespace {

enum { CHAN_A = 0, CHAN_B = 1 };

struct Channel {
	uint8 wr[16];			// Write registers (WR2 and WR9 are shared, kept in chan A)
	uint8 rx_data;			// Character in the receive buffer
	bool rx_avail;			// Receive character available
	bool rx_first_armed;	// "Rx int on first character" armed
	bool tx_ip;				// Transmit buffer empty interrupt pending
	bool tx_busy;			// Transmit buffer/shift register still sending
	uint64 tx_done_ns;		// When the byte in transmission finishes
	uint64 rx_next_ns;		// Earliest time the next received byte may arrive
	bool ext_ip;			// External/status interrupt pending
	uint64 byte_time_ns;	// Time to transmit or receive one character
	int port;				// Mac serial port (0 = modem, 1 = printer)
};

Channel chan[2];

const uint64 MIDI_BYTE_TIME_NS = 320000;	// 10 bits at 31250 baud

uint64 now_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
}

// Wakeup thread: raises a CPU interrupt check when a transmission finishes
pthread_t timer_thread;
bool timer_thread_active = false;
pthread_mutex_t timer_lock = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t timer_cond = PTHREAD_COND_INITIALIZER;
uint64 timer_deadline = 0;		// 0 = nothing scheduled
bool timer_quit = false;

void *timer_func(void *)
{
	pthread_mutex_lock(&timer_lock);
	while (!timer_quit) {
		if (timer_deadline == 0) {
			pthread_cond_wait(&timer_cond, &timer_lock);
			continue;
		}
		uint64 now = now_ns();
		if (now >= timer_deadline) {
			timer_deadline = 0;
			pthread_mutex_unlock(&timer_lock);
			TriggerInterrupt();
			pthread_mutex_lock(&timer_lock);
			continue;
		}
		CondWaitNs(&timer_cond, &timer_lock, timer_deadline - now);
	}
	pthread_mutex_unlock(&timer_lock);
	return NULL;
}

void schedule_wakeup(uint64 when)
{
	pthread_mutex_lock(&timer_lock);
	if (timer_deadline == 0 || when < timer_deadline) {
		timer_deadline = when;
		pthread_cond_signal(&timer_cond);
	}
	pthread_mutex_unlock(&timer_lock);
}

// Finish a transmission whose byte time has passed
void update_tx(Channel &c)
{
	if (c.tx_busy && now_ns() >= c.tx_done_ns) {
		c.tx_busy = false;
		c.tx_ip = true;		// Buffer became empty
	}
}
int reg_pointer = 0;		// Register pointer (shared by both channels, like Mini vMac)
bool log_access = false;
int log_count = 0;

inline uint8 shared_wr(int r) { return chan[CHAN_A].wr[r]; }
inline bool master_int_enable() { return (shared_wr(9) & 0x08) != 0; }
inline bool rx_enabled(const Channel &c) { return (c.wr[3] & 0x01) != 0; }
inline int rx_int_mode(const Channel &c) { return (c.wr[1] >> 3) & 3; }

#ifdef HAVE_FRAMEWORK_COREMIDI
inline MIDIBridge *bridge_for(const Channel &c) { return MIDIPortBridge[c.port]; }
#endif

bool port_connected(const Channel &c)
{
#ifdef HAVE_FRAMEWORK_COREMIDI
	if (bridge_for(c))
		return true;
#endif
	return SerialPortLink[c.port] != NULL;
}

void port_send(const Channel &c, uint8 v)
{
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeSend(bridge_for(c), &v, 1);
#endif
	SerialLinkSend(SerialPortLink[c.port], v);
}

bool port_receive(const Channel &c, unsigned char *v)
{
#ifdef HAVE_FRAMEWORK_COREMIDI
	if (MIDIBridgeReceive(bridge_for(c), v))
		return true;
#endif
	return SerialLinkReceive(SerialPortLink[c.port], v);
}

void port_flush_receive(const Channel &c)
{
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeFlushReceive(bridge_for(c));
#endif
	SerialLinkFlushReceive(SerialPortLink[c.port]);
}

// Speed that the clock registers ask for
unsigned baud_rate(const Channel &c)
{
	const unsigned CLOCK = 3672000;		// Hz, for the chip and its rate generator
	const unsigned MIDI = 31250;
	static const unsigned divisors[4] = {1, 16, 32, 64};
	unsigned divisor = divisors[c.wr[4] >> 6];
	unsigned baud;
	switch ((c.wr[11] >> 5) & 3) {		// Receive clock source
		case 0:							// RTxC pin: the fixed clock
			baud = CLOCK / divisor;
			break;
		case 2:							// Baud rate generator
			baud = CLOCK / (2 * divisor * ((c.wr[13] << 8 | c.wr[12]) + 2));
			break;
		default:						// TRxC pin: a MIDI interface supplies the clock
			return MIDI;
	}
	// Not possible with a serial line, so the clocks aren't set up yet
	return baud > 250000 || baud < 50 ? MIDI : SerialLinkNearestBaud(baud);
}

// Pass the line settings on to a real serial device
void update_line(Channel &c)
{
	SerialLink *link = SerialPortLink[c.port];
	if (link == NULL)
		return;
	static const int sizes[4] = {5, 7, 6, 8};
	SerialLinkConfig s;
	int stop = (c.wr[4] >> 2) & 3;		// 0 = synchronous mode (LocalTalk)
	s.enabled = stop != 0 && ((c.wr[3] & 0x01) || (c.wr[5] & 0x08));
	s.baud = baud_rate(c);
	s.data_bits = sizes[(c.wr[5] >> 5) & 3];
	if (!(c.wr[5] & 0x08))				// Transmitter off: the receiver's size counts
		s.data_bits = sizes[c.wr[3] >> 6];
	s.parity = !(c.wr[4] & 0x01) ? 0 : (c.wr[4] & 0x02) ? 2 : 1;
	s.two_stop_bits = stop == 3;
	int bits = 1 + s.data_bits + (s.parity ? 1 : 0) + (s.two_stop_bits ? 2 : 1);
	c.byte_time_ns = (uint64)bits * 1000000000ULL / s.baud;
	SerialLinkConfigure(link, s);
}

// Move the next received byte from the bridge into the receive buffer.
// Bytes arrive no faster than a real cable delivers them.
void poll_receive(Channel &c)
{
	if (!port_connected(c))
		return;
	if (!rx_enabled(c)) {
		port_flush_receive(c);		// Receiver off: input is lost, as on real hardware
		return;
	}
	if (!c.rx_avail) {
		uint64 now = now_ns();
		if (now < c.rx_next_ns) {
			schedule_wakeup(c.rx_next_ns);	// Look again when the byte would be complete
			return;
		}
		unsigned char byte;
		if (port_receive(c, &byte)) {
			c.rx_data = byte;
			c.rx_avail = true;
			c.rx_next_ns = now + c.byte_time_ns;
		}
	}
}

bool rx_ip(const Channel &c)
{
	if (!c.rx_avail)
		return false;
	switch (rx_int_mode(c)) {
		case 1: return c.rx_first_armed;	// Int on first character
		case 2: return true;				// Int on all characters
		default: return false;				// Disabled, or special conditions only
	}
}
inline bool tx_ip(const Channel &c) { return c.tx_ip && (c.wr[1] & 0x02); }
inline bool ext_ip(const Channel &c) { return c.ext_ip && (c.wr[1] & 0x01); }

// Interrupt sources in Z8530 priority order, with their status codes (V3..V1)
enum {
	INT_NONE = -1,
	INT_B_TX = 0, INT_B_EXT = 1, INT_B_RX = 2, INT_B_SPECIAL = 3,
	INT_A_TX = 4, INT_A_EXT = 5, INT_A_RX = 6, INT_A_SPECIAL = 7
};

int highest_pending(void)
{
	const Channel &a = chan[CHAN_A], &b = chan[CHAN_B];
	if (rx_ip(a)) return INT_A_RX;
	if (tx_ip(a)) return INT_A_TX;
	if (ext_ip(a)) return INT_A_EXT;
	if (rx_ip(b)) return INT_B_RX;
	if (tx_ip(b)) return INT_B_TX;
	if (ext_ip(b)) return INT_B_EXT;
	return INT_NONE;
}

// Ask the CPU to re-evaluate its interrupt level after a state change
void update_irq(void)
{
	if (master_int_enable() && highest_pending() != INT_NONE)
		TriggerInterrupt();
}

void reset_channel(Channel &c, bool hardware)
{
	int port = c.port;
	uint8 keep2 = c.wr[2], keep9 = c.wr[9];
	memset(&c, 0, sizeof(c));
	c.port = port;
	c.wr[2] = keep2;
	c.wr[9] = keep9;
	if (hardware)
		c.wr[9] = 0;		// Master interrupt enable off
	c.wr[4] = 0x04;			// 1 stop bit
	c.wr[11] = 0x08;
	c.wr[14] = 0x20;
	c.byte_time_ns = MIDI_BYTE_TIME_NS;
	port_flush_receive(c);
	update_line(c);
}

uint8 read_rr2_b(void)
{
	update_tx(chan[CHAN_A]);
	update_tx(chan[CHAN_B]);
	uint8 vector = shared_wr(2);
	int code = highest_pending();
	if (code == INT_NONE)
		code = INT_B_SPECIAL;	// "No interrupt pending" status
	if (shared_wr(9) & 0x10) {
		// Status high: V4 V5 V6 hold the code, bit-reversed
		int rev = ((code & 1) << 2) | (code & 2) | ((code & 4) >> 2);
		return (vector & 0x8f) | (rev << 4);
	}
	// Status low: V3 V2 V1
	return (vector & 0xf1) | (code << 1);
}

uint8 read_register(int ch, int r)
{
	Channel &c = chan[ch];
	switch (r) {
		case 0: case 4:		// Status
			poll_receive(c);
			update_tx(c);
			return (c.rx_avail ? 0x01 : 0)
				| (c.tx_busy ? 0 : 0x04)	// Transmit buffer empty
				| 0x40;						// Transmit underrun/EOM (idle)
		case 1: case 5:		// Special receive conditions
			update_tx(c);
			return (c.tx_busy ? 0 : 0x01) | 0x06;	// All sent, residue code 011
		case 2: case 6:
			return ch == CHAN_B ? read_rr2_b() : shared_wr(2);
		case 3: case 7:		// Interrupt pending bits (channel A only)
			if (ch != CHAN_A)
				return 0;
			poll_receive(chan[CHAN_A]);
			poll_receive(chan[CHAN_B]);
			update_tx(chan[CHAN_A]);
			update_tx(chan[CHAN_B]);
			return (ext_ip(chan[CHAN_B]) ? 0x01 : 0)
				| (tx_ip(chan[CHAN_B]) ? 0x02 : 0)
				| (rx_ip(chan[CHAN_B]) ? 0x04 : 0)
				| (ext_ip(chan[CHAN_A]) ? 0x08 : 0)
				| (tx_ip(chan[CHAN_A]) ? 0x10 : 0)
				| (rx_ip(chan[CHAN_A]) ? 0x20 : 0);
		case 8: {			// Receive data
			poll_receive(c);
			uint8 data = c.rx_data;
			if (c.rx_avail) {
				c.rx_avail = false;
				c.rx_first_armed = false;
				poll_receive(c);	// Next byte, if any (the chip has a 3-byte FIFO)
				update_irq();
			}
			return data;
		}
		case 10: case 14:
			return 0;
		case 12:
			return c.wr[12];
		case 13: case 9:
			return c.wr[13];
		case 15: case 11:
			return c.wr[15] & 0xfa;
	}
	return 0;
}

void write_data(Channel &c, uint8 v)
{
	if (c.wr[5] & 0x08) {		// Transmitter enabled
		port_send(c, v);
	}
	// The buffer stays busy for one byte time, then reports empty
	uint64 now = now_ns();
	uint64 start = (c.tx_busy && c.tx_done_ns > now) ? c.tx_done_ns : now;
	c.tx_busy = true;
	c.tx_ip = false;
	c.tx_done_ns = start + c.byte_time_ns;
	schedule_wakeup(c.tx_done_ns);
}

void write_register(int ch, int r, uint8 v)
{
	Channel &c = chan[ch];
	switch (r) {
		case 0: {
			reg_pointer = v & 7;
			switch ((v >> 3) & 7) {
				case 1:	reg_pointer |= 8; break;			// Point high
				case 2: c.ext_ip = false; break;			// Reset ext/status interrupts
				case 4: c.rx_first_armed = true; break;		// Enable int on next Rx char
				case 5: c.tx_ip = false; break;				// Reset Tx int pending
				default: break;								// Null, abort, error reset, reset IUS
			}
			update_irq();
			return;
		}
		case 1: {
			uint8 old_mode = (c.wr[1] >> 3) & 3;
			c.wr[1] = v;
			if (((v >> 3) & 3) == 1 && old_mode != 1)
				c.rx_first_armed = true;
			update_irq();
			return;
		}
		case 2:					// Interrupt vector (shared)
			chan[CHAN_A].wr[2] = chan[CHAN_B].wr[2] = v;
			return;
		case 9: {				// Master interrupt control (shared)
			switch (v >> 6) {
				case 1: reset_channel(chan[CHAN_B], false); break;
				case 2: reset_channel(chan[CHAN_A], false); break;
				case 3:
					reset_channel(chan[CHAN_A], true);
					reset_channel(chan[CHAN_B], true);
					break;
			}
			chan[CHAN_A].wr[9] = chan[CHAN_B].wr[9] = v & 0x3f;
			update_irq();
			return;
		}
		case 3:
			c.wr[3] = v;
			update_line(c);
			poll_receive(c);
			update_irq();
			return;
		case 8:					// Transmit buffer
			write_data(c, v);
			return;
		case 4: case 5: case 11: case 12: case 13:	// Format and speed
			c.wr[r] = v;
			update_line(c);
			return;
		default:
			c.wr[r] = v;
			return;
	}
}

void receive_notify(void)
{
	// Called on a CoreMIDI or serial link thread: let the CPU thread look at the new data
	TriggerInterrupt();
}

} // namespace


/*
 *  Public interface
 */

void SCCInit(uint32 base_mac)
{
	log_access = getenv("BEIGEBOX_SCC_LOG") != NULL;
	log_count = 0;
	chan[CHAN_A].port = 0;	// Modem port
	chan[CHAN_B].port = 1;	// Printer port
	SCCReset();
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeSetReceiveNotify(receive_notify);
#endif
	SerialLinkSetReceiveNotify(receive_notify);
	timer_quit = false;
	if (!timer_thread_active)
		timer_thread_active = (pthread_create(&timer_thread, NULL, timer_func, NULL) == 0);
	SCCBaseMac = base_mac;
	D(bug("SCC emulation at %08x\n", base_mac));
}

void SCCExit(void)
{
	SCCBaseMac = 0;
	if (timer_thread_active) {
		pthread_mutex_lock(&timer_lock);
		timer_quit = true;
		pthread_cond_signal(&timer_cond);
		pthread_mutex_unlock(&timer_lock);
		pthread_join(timer_thread, NULL);
		timer_thread_active = false;
	}
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeSetReceiveNotify(NULL);
#endif
	SerialLinkSetReceiveNotify(NULL);
}

void SCCReset(void)
{
	reset_channel(chan[CHAN_A], true);
	reset_channel(chan[CHAN_B], true);
	reg_pointer = 0;
}

void SCCPortChanged(int port)
{
	if (SCCBaseMac == 0)
		return;
	for (Channel &c : chan)
		if (c.port == port) {
			c.byte_time_ns = MIDI_BYTE_TIME_NS;		// Unless a serial device has another speed
			update_line(c);
		}
}

uint32 SCCRead(uint32 offset)
{
	int ch = (offset & 2) ? CHAN_A : CHAN_B;
	uint8 v;
	if (offset & 4) {
		v = read_register(ch, 8);
	} else {
		v = read_register(ch, reg_pointer);
		reg_pointer = 0;
	}
	if (log_access && log_count < 20000) {
		log_count++;
		fprintf(stderr, "SCC rd %c %s = %02x\n", ch == CHAN_A ? 'A' : 'B', (offset & 4) ? "data" : "ctl ", v);
	}
	return v;
}

void SCCWrite(uint32 offset, uint32 value)
{
	int ch = (offset & 2) ? CHAN_A : CHAN_B;
	uint8 v = value & 0xff;
	if (log_access && log_count < 20000) {
		log_count++;
		fprintf(stderr, "SCC wr %c %s WR%d <- %02x\n", ch == CHAN_A ? 'A' : 'B', (offset & 4) ? "data" : "ctl ", (offset & 4) ? 8 : reg_pointer, v);
	}
	if (offset & 4) {
		write_register(ch, 8, v);
	} else {
		int r = reg_pointer;
		reg_pointer = 0;
		write_register(ch, r, v);
	}
}

bool SCCInterruptPending(void)
{
	if (SCCBaseMac == 0 || !master_int_enable())
		return false;
	poll_receive(chan[CHAN_A]);
	poll_receive(chan[CHAN_B]);
	update_tx(chan[CHAN_A]);
	update_tx(chan[CHAN_B]);
	for (const Channel &c : chan)
		if (c.tx_busy)
			schedule_wakeup(c.tx_done_ns);	// Only the earliest was kept
	return highest_pending() != INT_NONE;
}

