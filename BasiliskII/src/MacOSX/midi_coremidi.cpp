/*
 *  midi_coremidi.cpp - Bridge an emulated serial port to CoreMIDI virtual ports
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
#include <string>
#include <vector>
#include <CoreMIDI/CoreMIDI.h>
#include <dispatch/dispatch.h>
#include <CoreFoundation/CoreFoundation.h>

#include <sys/socket.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>

#include "midi_coremidi.h"
#include "midi_monitor.h"

// The classic MIDIPacketList API is deprecated in favor of UMP event lists,
// but it is still supported and maps one-to-one onto a MIDI 1.0 byte stream.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"


/*
 *  Byte stream parser
 */

void MIDIStreamParserReset(MIDIStreamParser *p)
{
	memset(p, 0, sizeof(*p));
}

static void flush_sysex(MIDIStreamParser *p, MIDIEmitFunc emit, void *ctx)
{
	if (p->sysex_len > 0) {
		emit(p->sysex, p->sysex_len, ctx);
		p->sysex_len = 0;
	}
}

// Number of bytes (including status) in a message with this status byte,
// or 0 for status bytes that are complete on their own handling elsewhere.
static int message_length(unsigned char status)
{
	if (status < 0xf0) {
		unsigned char type = status & 0xf0;
		return (type == 0xc0 || type == 0xd0) ? 2 : 3;
	}
	switch (status) {
		case 0xf1: return 2;	// MTC quarter frame
		case 0xf2: return 3;	// Song position pointer
		case 0xf3: return 2;	// Song select
		default:   return 1;	// F4, F5 (undefined), F6 (tune request)
	}
}

void MIDIStreamParserFeed(MIDIStreamParser *p, const unsigned char *data, int len,
                          MIDIEmitFunc emit, void *ctx)
{
	for (int i = 0; i < len; i++) {
		unsigned char c = data[i];

		// Real-time messages may appear anywhere, even inside SysEx
		if (c >= 0xf8) {
			emit(&c, 1, ctx);
			continue;
		}

		if (c & 0x80) {
			// Any status byte ends a SysEx in progress
			if (p->in_sysex) {
				if (p->sysex_len == (int)sizeof(p->sysex))
					flush_sysex(p, emit, ctx);
				p->sysex[p->sysex_len++] = 0xf7;
				flush_sysex(p, emit, ctx);
				p->in_sysex = false;
				if (c == 0xf7)
					continue;
			} else if (c == 0xf7) {
				continue;	// Stray end-of-exclusive
			}

			if (c == 0xf0) {
				p->in_sysex = true;
				p->sysex[0] = 0xf0;
				p->sysex_len = 1;
				p->running = 0;
				p->msg_need = 0;
				p->msg_len = 0;
				continue;
			}

			int need = message_length(c);
			if (c < 0xf0)
				p->running = c;
			else
				p->running = 0;		// System common cancels running status
			if (need == 1) {
				emit(&c, 1, ctx);
				p->msg_need = 0;
				p->msg_len = 0;
			} else {
				p->msg[0] = c;
				p->msg_len = 1;
				p->msg_need = need;
			}
			continue;
		}

		// Data byte
		if (p->in_sysex) {
			if (p->sysex_len == (int)sizeof(p->sysex))
				flush_sysex(p, emit, ctx);
			p->sysex[p->sysex_len++] = c;
			continue;
		}
		if (p->msg_need == 0 || p->msg_len == 0) {
			if (p->running == 0)
				continue;	// Data with no status: drop
			p->msg[0] = p->running;
			p->msg_len = 1;
			p->msg_need = message_length(p->running);
		}
		p->msg[p->msg_len++] = c;
		if (p->msg_len == p->msg_need) {
			emit(p->msg, p->msg_len, ctx);
			p->msg_len = 0;
			if (p->running == 0)
				p->msg_need = 0;
		}
	}
}


/*
 *  CoreMIDI bridge
 */

// A host port that's connected to a bridge
struct HostLink {
	SInt32 id;
	std::string name;
	MIDIEndpointRef endpoint;		// 0 while it isn't there
};

struct HostLinks {
	std::mutex lock;
	std::vector<HostLink> links[2];	// MIDI_PLAYS_TO, MIDI_LISTENS_TO
	MIDIPortRef out, in;
	HostLinks() : out(0), in(0) {}
};

struct MIDIBridge {
	char name[128];
	MIDIMonitor *monitor;			// For the traffic lights and Panic
	MIDIEndpointRef source;			// Mac -> host
	MIDIEndpointRef destination;	// host -> Mac
	HostLinks *host;				// Ports it's connected to without another app's help

	pthread_mutex_t lock;			// Guards host_fd for the CoreMIDI callback
	int host_fd;					// Bridge side of the socket pair (-1 = detached)
	bool thread_active;
	pthread_t thread;

	MIDIStreamParser parser;
	unsigned long dropped;			// Bytes from host dropped because the Mac wasn't reading

	// Direct access (emulated SCC)
	pthread_mutex_t direct_lock;
	MIDIStreamParser direct_parser;
	enum { RX_QUEUE_SIZE = 16384 };
	unsigned char rx_queue[RX_QUEUE_SIZE];
	unsigned rx_head, rx_tail;		// Ring buffer indices (guarded by lock)
};

MIDIBridge *MIDIPortBridge[2] = {NULL, NULL};
static std::atomic<void (*)(void)> receive_notify(NULL);

void MIDIBridgeSetReceiveNotify(void (*notify)(void))
{
	receive_notify = notify;
}

static MIDIClientRef midi_client = 0;
static pthread_mutex_t client_lock = PTHREAD_MUTEX_INITIALIZER;

static std::mutex bridges_lock;
static std::vector<MIDIBridge *> bridges;
static void refresh_links(MIDIBridge *b);

// Devices came or went. Not on CoreMIDI's own thread: this calls it back
static void setup_changed(void)
{
	static dispatch_queue_t queue = dispatch_queue_create("beigebox.midi", NULL);
	dispatch_async(queue, ^{
		std::lock_guard<std::mutex> guard(bridges_lock);
		for (MIDIBridge *b : bridges)
			refresh_links(b);
	});
}

static bool ensure_client(void)
{
	pthread_mutex_lock(&client_lock);
	if (midi_client == 0) {
		OSStatus err = MIDIClientCreateWithBlock(CFSTR("Beige Box"), &midi_client, ^(const MIDINotification *n) {
			if (n->messageID == kMIDIMsgSetupChanged || n->messageID == kMIDIMsgPropertyChanged)
				setup_changed();
		});
		if (err != noErr) {
			fprintf(stderr, "MIDI: could not create CoreMIDI client (%d)\n", (int)err);
			midi_client = 0;
		}
	}
	pthread_mutex_unlock(&client_lock);
	return midi_client != 0;
}

// Stable unique ID derived from the endpoint name, so host apps remember connections
static SInt32 unique_id_for(const char *name, int direction)
{
	uint32_t h = 2166136261u;	// FNV-1a
	for (const char *s = name; *s; s++) {
		h ^= (unsigned char)*s;
		h *= 16777619u;
	}
	h ^= direction;
	h *= 16777619u;
	return (SInt32)(h & 0x7fffffff);
}

// Host -> Mac: called on a CoreMIDI thread
static void destination_read(const MIDIPacketList *list, void *ref_con, void *)
{
	MIDIBridge *b = (MIDIBridge *)ref_con;
	const MIDIPacket *p = &list->packet[0];
	for (UInt32 i = 0; i < list->numPackets; i++, p = MIDIPacketNext(p))
		MIDIMonitorIn(b->monitor, p->data, p->length);
	pthread_mutex_lock(&b->lock);
	if (b->host_fd < 0) {
		// No serial driver session: queue bytes for the emulated SCC
		bool queued = false;
		const MIDIPacket *pkt = &list->packet[0];
		for (UInt32 i = 0; i < list->numPackets; i++) {
			for (UInt16 j = 0; j < pkt->length; j++) {
				unsigned next = (b->rx_head + 1) % MIDIBridge::RX_QUEUE_SIZE;
				if (next == b->rx_tail) {
					b->dropped++;
					continue;
				}
				b->rx_queue[b->rx_head] = pkt->data[j];
				b->rx_head = next;
				queued = true;
			}
			pkt = MIDIPacketNext(pkt);
		}
		pthread_mutex_unlock(&b->lock);
		void (*notify)(void) = receive_notify;
		if (queued && notify)
			notify();
		return;
	}
	{
		const MIDIPacket *pkt = &list->packet[0];
		for (UInt32 i = 0; i < list->numPackets; i++) {
			const Byte *data = pkt->data;
			ssize_t left = pkt->length;
			while (left > 0) {
				ssize_t n = write(b->host_fd, data, left);
				if (n < 0 && errno == EINTR)
					continue;
				if (n <= 0) {
					// Mac side isn't reading fast enough; drop rather than stall CoreMIDI
					b->dropped += left;
					break;
				}
				data += n;
				left -= n;
			}
			pkt = MIDIPacketNext(pkt);
		}
	}
	pthread_mutex_unlock(&b->lock);
}

// Mac -> host: collect parsed messages into a packet list
struct EmitContext {
	MIDIBridge *bridge;
	Byte buffer[4096];
	MIDIPacketList *list;
	MIDIPacket *pkt;
};

static void emit_flush(EmitContext *e)
{
	if (e->list->numPackets > 0) {
		HostLinks *h = e->bridge->host;
		{
			std::lock_guard<std::mutex> guard(h->lock);
			for (const HostLink &l : h->links[MIDI_PLAYS_TO])
				if (l.endpoint)
					MIDISend(h->out, l.endpoint, e->list);
		}
		MIDIReceived(e->bridge->source, e->list);		// Marks the list as sent, so it's last
	}
	e->pkt = MIDIPacketListInit(e->list);
}

static void emit_message(const unsigned char *msg, int len, void *ctx)
{
	EmitContext *e = (EmitContext *)ctx;
	MIDIMonitorOut(e->bridge->monitor, msg, len);
	MIDIPacket *next = MIDIPacketListAdd(e->list, sizeof(e->buffer), e->pkt, 0, len, msg);
	if (next == NULL) {
		emit_flush(e);
		next = MIDIPacketListAdd(e->list, sizeof(e->buffer), e->pkt, 0, len, msg);
	}
	if (next != NULL)
		e->pkt = next;
}

static void *output_thread(void *arg)
{
	MIDIBridge *b = (MIDIBridge *)arg;
	EmitContext e;
	e.bridge = b;
	e.list = (MIDIPacketList *)e.buffer;
	e.pkt = MIDIPacketListInit(e.list);

	unsigned char buf[1024];
	for (;;) {
		struct pollfd pfd;
		pfd.fd = b->host_fd;
		pfd.events = POLLIN;
		pfd.revents = 0;
		int res = poll(&pfd, 1, -1);
		if (res < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		ssize_t n = read(b->host_fd, buf, sizeof(buf));
		if (n < 0) {
			if (errno == EINTR || errno == EAGAIN)
				continue;
			break;
		}
		if (n == 0)
			break;	// Emulator closed its end
		MIDIStreamParserFeed(&b->parser, buf, (int)n, emit_message, &e);
		emit_flush(&e);
	}
	return NULL;
}

MIDIBridge *MIDIBridgeCreate(const char *name)
{
	if (!ensure_client())
		return NULL;

	MIDIBridge *b = new MIDIBridge;
	memset(b, 0, sizeof(*b));
	strlcpy(b->name, name, sizeof(b->name));
	b->host_fd = -1;
	b->monitor = MIDIMonitorCreate();
	b->host = new HostLinks;
	pthread_mutex_init(&b->lock, NULL);
	pthread_mutex_init(&b->direct_lock, NULL);
	MIDIStreamParserReset(&b->parser);
	MIDIStreamParserReset(&b->direct_parser);

	CFStringRef cfname = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
	OSStatus err = MIDISourceCreate(midi_client, cfname, &b->source);
	if (err == noErr)
		err = MIDIDestinationCreate(midi_client, cfname, destination_read, b, &b->destination);
	CFRelease(cfname);
	if (err == noErr)
		err = MIDIOutputPortCreate(midi_client, CFSTR("Out"), &b->host->out);
	if (err == noErr)
		err = MIDIInputPortCreate(midi_client, CFSTR("In"), destination_read, b, &b->host->in);
	if (err != noErr) {
		fprintf(stderr, "MIDI: could not create virtual ports \"%s\" (%d)\n", name, (int)err);
		MIDIBridgeDestroy(b);
		return NULL;
	}

	// Ignore failures: another running copy may already use the same IDs
	MIDIObjectSetIntegerProperty(b->source, kMIDIPropertyUniqueID, unique_id_for(name, 1));
	MIDIObjectSetIntegerProperty(b->destination, kMIDIPropertyUniqueID, unique_id_for(name, 2));
	MIDIObjectSetStringProperty(b->source, kMIDIPropertyManufacturer, CFSTR("Midi Mac"));
	MIDIObjectSetStringProperty(b->destination, kMIDIPropertyManufacturer, CFSTR("Midi Mac"));

	{
		std::lock_guard<std::mutex> guard(bridges_lock);
		bridges.push_back(b);
	}
	printf("MIDI: created virtual ports \"%s\"\n", name);
	return b;
}

void MIDIBridgeDestroy(MIDIBridge *b)
{
	if (b == NULL)
		return;
	{
		std::lock_guard<std::mutex> guard(bridges_lock);
		for (size_t i = 0; i < bridges.size(); i++)
			if (bridges[i] == b)
				bridges.erase(bridges.begin() + i--);
	}
	MIDIBridgeDetach(b);
	{
		std::lock_guard<std::mutex> guard(b->host->lock);
		b->host->links[MIDI_PLAYS_TO].clear();
		b->host->links[MIDI_LISTENS_TO].clear();
	}
	if (b->host->in)
		MIDIPortDispose(b->host->in);
	if (b->host->out)
		MIDIPortDispose(b->host->out);
	if (b->destination)
		MIDIEndpointDispose(b->destination);
	if (b->source)
		MIDIEndpointDispose(b->source);
	for (int i = 0; i < 2; i++)
		if (MIDIPortBridge[i] == b)
			MIDIPortBridge[i] = NULL;
	// Not freed: CoreMIDI may still be in a callback that uses it. This only happens
	// at quit, and when the user connects the port to something else.
}


/*
 *  Connections to other host ports
 */

static std::string midi_string(MIDIObjectRef o, CFStringRef property)
{
	CFStringRef s = NULL;
	char buf[256] = "";
	if (MIDIObjectGetStringProperty(o, property, &s) == noErr && s) {
		CFStringGetCString(s, buf, sizeof(buf), kCFStringEncodingUTF8);
		CFRelease(s);
	}
	return buf;
}

struct HostEndpoint {
	MIDIEndpointRef endpoint;
	SInt32 id;
	std::string name;
};

static std::vector<HostEndpoint> host_endpoints(int direction)
{
	std::vector<HostEndpoint> v;
	const bool sources = direction == MIDI_LISTENS_TO;
	const ItemCount n = sources ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations();
	for (ItemCount i = 0; i < n; i++) {
		HostEndpoint e;
		e.endpoint = sources ? MIDIGetSource(i) : MIDIGetDestination(i);
		SInt32 offline = 0;
		e.id = 0;
		if (e.endpoint == 0 || (MIDIObjectGetIntegerProperty(e.endpoint, kMIDIPropertyOffline, &offline) == noErr && offline))
			continue;
		if (midi_string(e.endpoint, kMIDIPropertyManufacturer) == "Midi Mac")
			continue;		// Ours, or those of another machine
		MIDIObjectGetIntegerProperty(e.endpoint, kMIDIPropertyUniqueID, &e.id);
		e.name = midi_string(e.endpoint, kMIDIPropertyDisplayName);
		v.push_back(e);
	}
	return v;
}

static MIDIEndpointRef find_endpoint(const std::vector<HostEndpoint> &v, const HostLink &l)
{
	for (const HostEndpoint &e : v)
		if (e.id == l.id)
			return e.endpoint;
	for (const HostEndpoint &e : v)
		if (e.name == l.name)
			return e.endpoint;
	return 0;
}

static void refresh_links(MIDIBridge *b)
{
	HostLinks *h = b->host;
	for (int d = 0; d < 2; d++) {
		const std::vector<HostEndpoint> v = host_endpoints(d);
		std::lock_guard<std::mutex> guard(h->lock);
		for (HostLink &l : h->links[d]) {
			const MIDIEndpointRef e = find_endpoint(v, l);
			if (e == l.endpoint)
				continue;
			if (d == MIDI_LISTENS_TO) {
				if (l.endpoint)
					MIDIPortDisconnectSource(h->in, l.endpoint);
				if (e)
					MIDIPortConnectSource(h->in, e, NULL);
			}
			l.endpoint = e;
		}
	}
}

// Nobody else will end the notes that it still plays
static void quiet_endpoint(MIDIPortRef out, MIDIEndpointRef endpoint)
{
	Byte buffer[1024];
	MIDIPacketList *list = (MIDIPacketList *)buffer;
	MIDIPacket *p = MIDIPacketListInit(list);
	for (int c = 0; c < 16 && p; c++) {
		const Byte msg[] = {Byte(0xb0 | c), 64, 0, Byte(0xb0 | c), 123, 0};		// Pedal up, all notes off
		p = MIDIPacketListAdd(list, sizeof(buffer), p, 0, sizeof(msg), msg);
	}
	if (p)
		MIDISend(out, endpoint, list);
}

const char *MIDIBridgeName(MIDIBridge *b)
{
	return b ? b->name : "";
}

std::vector<MIDIHostPort> MIDIBridgeHostPorts(MIDIBridge *b, int direction)
{
	std::vector<MIDIHostPort> ports;
	if (b == NULL)
		return ports;
	const std::vector<HostEndpoint> v = host_endpoints(direction);
	std::lock_guard<std::mutex> guard(b->host->lock);
	const std::vector<HostLink> &links = b->host->links[direction];
	for (const HostEndpoint &e : v) {
		MIDIHostPort p = {e.id, e.name, true, false};
		for (const HostLink &l : links)
			p.connected |= l.endpoint == e.endpoint;
		ports.push_back(p);
	}
	for (const HostLink &l : links)
		if (l.endpoint == 0) {
			MIDIHostPort p = {l.id, l.name, false, true};
			ports.push_back(p);
		}
	return ports;
}

void MIDIBridgeConnect(MIDIBridge *b, int direction, int id, const char *name, bool on)
{
	if (b == NULL)
		return;
	{
		std::lock_guard<std::mutex> guard(b->host->lock);
		std::vector<HostLink> &links = b->host->links[direction];
		// One that was found by its name has another ID now
		for (size_t i = 0; i < links.size(); ) {
			SInt32 now = links[i].id;
			if (links[i].endpoint)
				MIDIObjectGetIntegerProperty(links[i].endpoint, kMIDIPropertyUniqueID, &now);
			if (links[i].id != id && now != id) {
				i++;
				continue;
			}
			if (on)
				return;		// It's there already
			if (links[i].endpoint) {
				if (direction == MIDI_LISTENS_TO)
					MIDIPortDisconnectSource(b->host->in, links[i].endpoint);
				else if (MIDIMonitorUsed(b->monitor))
					quiet_endpoint(b->host->out, links[i].endpoint);
			}
			links.erase(links.begin() + i);
		}
		if (!on)
			return;
		HostLink l = {id, name, 0};
		links.push_back(l);
	}
	refresh_links(b);
}


int MIDIBridgeAttach(MIDIBridge *b)
{
	if (b == NULL)
		return -1;
	MIDIBridgeDetach(b);

	int sv[2];
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) < 0)
		return -1;
	int bufsize = 64 * 1024;
	for (int i = 0; i < 2; i++) {
		setsockopt(sv[i], SOL_SOCKET, SO_SNDBUF, &bufsize, sizeof(bufsize));
		setsockopt(sv[i], SOL_SOCKET, SO_RCVBUF, &bufsize, sizeof(bufsize));
		fcntl(sv[i], F_SETFD, FD_CLOEXEC);
		int on = 1;
		setsockopt(sv[i], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
	}
	// The bridge side never blocks, so the CoreMIDI callback can't stall
	fcntl(sv[1], F_SETFL, fcntl(sv[1], F_GETFL, 0) | O_NONBLOCK);

	MIDIStreamParserReset(&b->parser);
	pthread_mutex_lock(&b->lock);
	b->host_fd = sv[1];
	b->dropped = 0;
	pthread_mutex_unlock(&b->lock);

	b->thread_active = (pthread_create(&b->thread, NULL, output_thread, b) == 0);
	if (!b->thread_active) {
		pthread_mutex_lock(&b->lock);
		b->host_fd = -1;
		pthread_mutex_unlock(&b->lock);
		close(sv[0]);
		close(sv[1]);
		return -1;
	}
	return sv[0];
}

void MIDIBridgeDetach(MIDIBridge *b)
{
	if (b == NULL || b->host_fd < 0)
		return;

	// Wake the output thread (it also exits on its own when the emulator closes its end)
	shutdown(b->host_fd, SHUT_RDWR);
	if (b->thread_active) {
		pthread_join(b->thread, NULL);
		b->thread_active = false;
	}

	pthread_mutex_lock(&b->lock);
	int fd = b->host_fd;
	b->host_fd = -1;
	unsigned long dropped = b->dropped;
	pthread_mutex_unlock(&b->lock);
	close(fd);

	if (dropped)
		printf("MIDI: \"%s\" dropped %lu bytes the Mac did not read in time\n", b->name, dropped);
}


/*
 *  Direct byte access (emulated SCC)
 */

void MIDIBridgeSend(MIDIBridge *b, const unsigned char *data, int len)
{
	if (b == NULL || len <= 0)
		return;
	pthread_mutex_lock(&b->direct_lock);
	EmitContext e;
	e.bridge = b;
	e.list = (MIDIPacketList *)e.buffer;
	e.pkt = MIDIPacketListInit(e.list);
	MIDIStreamParserFeed(&b->direct_parser, data, len, emit_message, &e);
	emit_flush(&e);
	pthread_mutex_unlock(&b->direct_lock);
}

void MIDIBridgeSilence(MIDIBridge *b)
{
	if (b == NULL || !MIDIMonitorUsed(b->monitor))
		return;
	// The port only carries whole messages, so these can go in between
	const std::string s = MIDIMonitorSilence(b->monitor, false);
	EmitContext e;
	e.bridge = b;
	e.list = (MIDIPacketList *)e.buffer;
	e.pkt = MIDIPacketListInit(e.list);
	for (size_t i = 0; i + 3 <= s.size(); i += 3)
		emit_message((const unsigned char *)s.data() + i, 3, &e);
	emit_flush(&e);
}

bool MIDIBridgeReceive(MIDIBridge *b, unsigned char *byte)
{
	if (b == NULL)
		return false;
	bool got = false;
	pthread_mutex_lock(&b->lock);
	if (b->rx_tail != b->rx_head) {
		*byte = b->rx_queue[b->rx_tail];
		b->rx_tail = (b->rx_tail + 1) % MIDIBridge::RX_QUEUE_SIZE;
		got = true;
	}
	pthread_mutex_unlock(&b->lock);
	return got;
}

void MIDIBridgeFlushReceive(MIDIBridge *b)
{
	if (b == NULL)
		return;
	pthread_mutex_lock(&b->lock);
	b->rx_tail = b->rx_head;
	pthread_mutex_unlock(&b->lock);
}
