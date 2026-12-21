/*
 *  midi_bridge_test.cpp - Tests for the CoreMIDI serial port bridge (macOS)
 *
 *  Build and run from macemu/:
 *    clang++ -std=c++17 -IBasiliskII/src/MacOSX tests/midi_bridge_test.cpp \
 *      BasiliskII/src/MacOSX/midi_coremidi.cpp -framework CoreMIDI \
 *      -framework CoreFoundation -o /tmp/midi_bridge_test && /tmp/midi_bridge_test
 *
 *  Other apps that probe new MIDI ports (e.g. a DAW looking for control
 *  surfaces) may send extra bytes to the test port; the tests allow for that.
 */
#include <CoreMIDI/CoreMIDI.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <vector>
#include <algorithm>
#include <fcntl.h>
#include <string>
#include "midi_coremidi.h"
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static int fails = 0;
#define CHECK(c, msg) do { if (!(c)) { printf("FAIL: %s\n", msg); fails++; } else printf("ok: %s\n", msg); } while (0)

static std::vector<std::vector<unsigned char>> got;
static void collect(const unsigned char *m, int n, void *) { got.push_back(std::vector<unsigned char>(m, m + n)); }
static std::string dump() { std::string s; char b[8]; for (auto &m : got) { s += "["; for (auto c : m) { snprintf(b, 8, "%02X ", c); s += b; } s += "]"; } return s; }

static void parse(std::vector<unsigned char> in) {
	MIDIStreamParser p; MIDIStreamParserReset(&p); got.clear();
	// feed one byte at a time to exercise message splitting across writes
	for (auto c : in) MIDIStreamParserFeed(&p, &c, 1, collect, NULL);
}

// host side
static std::vector<unsigned char> host_rx;
static void host_read(const MIDIPacketList *l, void *, void *) {
	const MIDIPacket *p = &l->packet[0];
	for (UInt32 i = 0; i < l->numPackets; i++) { host_rx.insert(host_rx.end(), p->data, p->data + p->length); p = MIDIPacketNext(p); }
}
static MIDIEndpointRef find(bool src, const char *name) {
	ItemCount n = src ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations();
	for (ItemCount i = 0; i < n; i++) {
		MIDIEndpointRef e = src ? MIDIGetSource(i) : MIDIGetDestination(i);
		CFStringRef s; char buf[128] = "";
		if (MIDIObjectGetStringProperty(e, kMIDIPropertyName, &s) == noErr) { CFStringGetCString(s, buf, 128, kCFStringEncodingUTF8); CFRelease(s); }
		if (!strcmp(buf, name)) return e;
	}
	return 0;
}

int main() {
	parse({0x90, 0x3C, 0x64, 0x3E, 0x50, 0x80, 0x3C, 0x00});
	CHECK(dump() == "[90 3C 64 ][90 3E 50 ][80 3C 00 ]", ("running status note on/off " + dump()).c_str());
	parse({0xC0, 0x05, 0x07, 0xD0, 0x40});
	CHECK(dump() == "[C0 05 ][C0 07 ][D0 40 ]", ("2-byte messages " + dump()).c_str());
	parse({0x90, 0x3C, 0xF8, 0x64});
	CHECK(dump() == "[F8 ][90 3C 64 ]", ("realtime inside message " + dump()).c_str());
	parse({0xF0, 0x43, 0x10, 0xF8, 0x01, 0xF7, 0x3C});
	CHECK(dump() == "[F8 ][F0 43 10 01 F7 ]", ("sysex with realtime, then data dropped " + dump()).c_str());
	std::vector<unsigned char> big = {0xF0}; for (int i = 0; i < 600; i++) big.push_back(i & 0x7F); big.push_back(0xF7);
	parse(big);
	size_t total = 0; for (auto &m : got) total += m.size();
	CHECK(got.size() == 3 && total == 602 && got[0][0] == 0xF0 && got.back().back() == 0xF7, "large sysex split into chunks");
	parse({0xF0, 0x01, 0x02, 0x90, 0x3C, 0x64});
	CHECK(dump() == "[F0 01 02 F7 ][90 3C 64 ]", ("unterminated sysex closed by status " + dump()).c_str());
	parse({0xF2, 0x10, 0x20, 0x30, 0xF6, 0xF1, 0x22});
	CHECK(dump() == "[F2 10 20 ][F6 ][F1 22 ]", ("system common, no running status " + dump()).c_str());

	// Live CoreMIDI round trip
	MIDIBridge *b = MIDIBridgeCreate("Midi Mac Test Port");
	CHECK(b != NULL, "bridge created");
	usleep(200000);
	MIDIEndpointRef src = find(true, "Midi Mac Test Port"), dst = find(false, "Midi Mac Test Port");
	CHECK(src && dst, "virtual source and destination visible to other apps");
	MIDIClientRef c; MIDIPortRef in, out;
	MIDIClientCreate(CFSTR("tester"), NULL, NULL, &c);
	MIDIInputPortCreate(c, CFSTR("in"), host_read, NULL, &in);
	MIDIOutputPortCreate(c, CFSTR("out"), &out);
	MIDIPortConnectSource(in, src, NULL);

	int fd = MIDIBridgeAttach(b);
	CHECK(fd >= 0, "attach");
	unsigned char mac_out[] = {0x90, 0x3C, 0x64, 0x40, 0x7F, 0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7};
	write(fd, mac_out, 2); usleep(20000); write(fd, mac_out + 2, sizeof(mac_out) - 2);  // split write
	usleep(300000);
	unsigned char want_host[] = {0x90, 0x3C, 0x64, 0x90, 0x40, 0x7F, 0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7};
	CHECK(host_rx.size() == sizeof(want_host) && !memcmp(host_rx.data(), want_host, sizeof(want_host)), "Mac -> host bytes arrive as MIDI");

	Byte pbuf[256]; MIDIPacketList *pl = (MIDIPacketList *)pbuf; MIDIPacket *pk = MIDIPacketListInit(pl);
	Byte note[] = {0x91, 0x40, 0x22}; pk = MIDIPacketListAdd(pl, sizeof(pbuf), pk, 0, 3, note);
	Byte cc[] = {0xB1, 0x07, 0x64}; pk = MIDIPacketListAdd(pl, sizeof(pbuf), pk, 0, 3, cc);
	MIDISend(out, dst, pl);
	usleep(300000);
	std::vector<unsigned char> all; unsigned char rx[256]; ssize_t n;
	fcntl(fd, F_SETFL, O_NONBLOCK);
	while ((n = read(fd, rx, sizeof(rx))) > 0) all.insert(all.end(), rx, rx + n);
	unsigned char want_mac[] = {0x91, 0x40, 0x22, 0xB1, 0x07, 0x64};
	// Other apps (e.g. a DAW scanning for control surfaces) may also send to the new port
	bool found = std::search(all.begin(), all.end(), want_mac, want_mac + 6) != all.end();
	printf("  (Mac side received %zu bytes in total)\n", all.size());
	CHECK(found, "host -> Mac MIDI arrives as serial bytes");
	close(fd); MIDIBridgeDetach(b);
	fd = MIDIBridgeAttach(b);
	CHECK(fd >= 0, "re-attach after Mac closes and reopens port");
	close(fd);
	MIDIBridgeDestroy(b);
	usleep(200000);
	CHECK(find(true, "Midi Mac Test Port") == 0, "ports removed on destroy");
	printf("%s (%d failures)\n", fails ? "FAILED" : "ALL PASSED", fails);
	return fails != 0;
}
