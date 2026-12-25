/*
 *  serial_port_test.cpp - Tests for the serial chip and driver with a real serial device,
 *  and for the VIA timer that music programs use with them
 *
 *  A pseudo-terminal stands in for the USB serial adapter. See BEIGE_BOX.md for
 *  how to build and run this.
 */

#include "sysdeps.h"

#include <sys/ioctl.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include <atomic>
#include <string>

#define noErr host_noErr		// macos_util.h has one, too
#include <CoreMIDI/CoreMIDI.h>
#undef noErr

#include "cpu_emulation.h"
#include "macos_util.h"
#include "main.h"
#include "midi_coremidi.h"
#include "midi_monitor.h"
#include "prefs.h"
#include "scc.h"
#include "serial.h"
#include "serial_defs.h"
#include "serial_link.h"
#include "via.h"

// What the rest of the emulator would provide
static uint8 mac_ram[65536];
uintptr MEMBaseDiff = (uintptr)mac_ram;
uint32 InterruptFlags = 0;
SERDPort *the_serd_port[2];
static std::atomic<int> interrupts(0);
static std::string device = "";
void SetInterruptFlag(uint32) {}
static int ticks = 0;
void Execute68k(uint32 addr, M68kRegisters *) { if (addr == 0x1234) ticks++; }
int Get68kInterruptLevel(void) { return 0; }
void Set68kInterruptLevel(int) {}
void TriggerInterrupt(void) { interrupts++; }
const char *PrefsFindString(const char *name, int) { return !strcmp(name, "seriala") ? device.c_str() : NULL; }
void Set_pthread_attr(pthread_attr_t *attr, int) { pthread_attr_init(attr); }

static int failures = 0;
static void check(bool ok, const char *what)
{
	printf("%s: %s\n", ok ? "ok  " : "FAIL", what);
	if (!ok)
		failures++;
}
static void ms(int n) { usleep(n * 1000); }

// The far end of the cable
static int far_end = -1;
static const char *link_path = "/tmp/beigebox_serial_test";
static void plug_in(void)
{
	far_end = posix_openpt(O_RDWR | O_NOCTTY);
	grantpt(far_end);
	unlockpt(far_end);
	unlink(link_path);
	if (symlink(ptsname(far_end), link_path) < 0)
		perror("symlink");
	fcntl(far_end, F_SETFL, O_NONBLOCK);
}
static void unplug(void) { unlink(link_path); close(far_end); far_end = -1; }

static std::string hear(size_t want, int timeout = 1500)
{
	std::string s;
	for (int i = 0; i < timeout / 5 && s.size() < want; i++) {
		char b[4096];
		ssize_t n = read(far_end, b, sizeof(b));
		if (n > 0)
			s.append(b, n);
		else
			ms(5);
	}
	return s;
}
static bool say(const std::string &s)
{
	size_t done = 0;		// The pseudo-terminal takes a limited amount at a time
	for (int i = 0; i < 200 && done < s.size(); i++) {
		ssize_t n = write(far_end, s.data() + done, s.size() - done);
		if (n > 0)
			done += n;
		else
			ms(5);
	}
	return done == s.size();
}

static struct termios settings(void) { struct termios t; memset(&t, 0, sizeof(t)); tcgetattr(far_end, &t); return t; }

// Chip access as a Mac program does it (channel A)
static void wr(int r, int v) { if (r) SCCWrite(2, r); SCCWrite(2, v); }
static int rr0(void) { return SCCRead(2); }
static void chip_setup(int wr4, int wr11, int tc, int wr3 = 0xc1, int wr5 = 0xea)
{
	SCCWrite(2, 9); SCCWrite(2, 0x80);		// Reset channel A
	wr(4, wr4); wr(11, wr11); wr(12, tc & 0xff); wr(13, tc >> 8); wr(14, 1); wr(3, wr3); wr(5, wr5);
}
static void chip_send(const std::string &s)
{
	for (unsigned char c : s) {
		while (!(rr0() & 4))
			usleep(20);
		SCCWrite(6, c);
	}
}
static std::string chip_hear(size_t want, int timeout = 1500)
{
	std::string s;
	for (int i = 0; i < timeout * 10 && s.size() < want; i++) {
		if (rr0() & 1)
			s += (char)SCCRead(6);
		else
			usleep(100);
	}
	return s;
}

// Driver calls
enum { PB_IN = 0x1000, PB_OUT = 0x1100, DT = 0x2000, BUF_IN = 0x4000, BUF_OUT = 0x8000 };
static SERDPort *drv;
static int16 control(int code, uint16 param = 0) { WriteMacInt16(PB_OUT + csParam, param); return drv->control(PB_OUT, 0, code); }
static bool wait_done(bool &done, int timeout = 1500) { for (int i = 0; i < timeout && !*(volatile bool *)&done; i++) ms(1); return done; }
static void start_read(int n)
{
	WriteMacInt32(PB_IN + ioBuffer, BUF_IN); WriteMacInt32(PB_IN + ioReqCount, n);
	drv->prime_in(PB_IN, 0);
}
static std::string finish_read(void)
{
	if (!wait_done(drv->read_done)) return "(timeout)";
	drv->read_pending = drv->read_done = false;
	return std::string((char *)mac_ram + BUF_IN, ReadMacInt32(PB_IN + ioActCount));
}
static bool driver_send(const std::string &s)
{
	memcpy(mac_ram + BUF_OUT, s.data(), s.size());
	WriteMacInt32(PB_OUT + ioBuffer, BUF_OUT); WriteMacInt32(PB_OUT + ioReqCount, s.size());
	drv->prime_out(PB_OUT, 0);
	bool ok = wait_done(drv->write_done);
	drv->write_pending = drv->write_done = false;
	return ok && ReadMacInt32(PB_OUT + ioActCount) == s.size();
}

// Another host program sends MIDI to the Mac's port
static const char *MIDI_NAME = "BB Switch Test";
static bool host_sends(const std::string &s)
{
	static MIDIClientRef client = 0;
	static MIDIPortRef port = 0;
	if (!client) {
		MIDIClientCreate(CFSTR("BB Test"), NULL, NULL, &client);
		MIDIOutputPortCreate(client, CFSTR("Out"), &port);
	}
	for (ItemCount i = 0; i < MIDIGetNumberOfDestinations(); i++) {
		CFStringRef name = NULL;
		MIDIEndpointRef e = MIDIGetDestination(i);
		MIDIObjectGetStringProperty(e, kMIDIPropertyName, &name);
		char b[100] = "";
		if (name) { CFStringGetCString(name, b, sizeof(b), kCFStringEncodingUTF8); CFRelease(name); }
		if (strcmp(b, MIDI_NAME))
			continue;
		MIDIPacketList l;
		MIDIPacketListAdd(&l, sizeof(l), MIDIPacketListInit(&l), 0, s.size(), (const Byte *)s.data());
		return MIDISend(port, e, &l) == noErr;
	}
	return false;
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	plug_in();
	device = link_path;
	SerialInit();
	SCCInit(0x100);
	drv = the_serd_port[0];
	drv->input_dt = DT; drv->output_dt = DT + 64;

	ms(100);
	check(SerialPortLink[0] && !SerialPortLink[1], "only the modem port has a device");

	// MIDI through the chip: clock from the interface, x32
	chip_setup(0x84, 0x28, 0);
	const std::string inquiry("\xf0\x7e\x7f\x06\x01\xf7", 6), reply("\xf0\x7e\x7f\x06\x02\x00\x00\x0e\x0e\x00\x0f\x00" "0100\xf7", 17);
	chip_send(inquiry);
	check(hear(6) == inquiry, "chip sends a device inquiry");
	check(cfgetospeed(&(const struct termios &)settings()) == 31250, "MIDI clock gives 31250 baud");
	say(reply);
	check(chip_hear(17) == reply, "chip receives the reply");

	std::string block;
	for (int i = 0; i < 1181; i++) block += (char)(i * 7);
	struct timespec a, b;
	clock_gettime(CLOCK_MONOTONIC, &a);
	chip_send(block);
	clock_gettime(CLOCK_MONOTONIC, &b);
	double t = b.tv_sec - a.tv_sec + (b.tv_nsec - a.tv_nsec) * 1e-9;
	check(hear(1181) == block, "1181-byte block goes out intact");
	check(t > .36 && t < .6, "at the speed of the real line");
	pthread_t sender;		// The far end sends while the chip reads
	pthread_create(&sender, NULL, [](void *p) -> void * { say(*(std::string *)p); return NULL; }, &block);
	check(chip_hear(1181) == block, "1181-byte block comes in intact");

	// Interrupt on receive
	wr(1, 0x10); wr(9, 0x08);
	int before = interrupts;
	say("x");
	pthread_join(sender, NULL);
	ms(60);
	check(interrupts > before && SCCInterruptPending(), "received byte raises an interrupt");
	SCCRead(6);
	check(!SCCInterruptPending(), "reading it clears the interrupt");
	wr(1, 0);

	// Speeds from the rate generator, x16
	const struct { int tc; unsigned baud; } rates[] = {{94, 1200}, {10, 9600}, {4, 19200}, {1, 38400}, {0, 57600}, {30, 3600}};
	for (auto &r : rates) {
		chip_setup(0x44, 0x50, r.tc);
		chip_send("U");
		std::string s = hear(1);
		ms(30);
		char what[80];
		snprintf(what, sizeof(what), "time constant %d gives %u baud", r.tc, r.baud);
		struct termios m = settings();
		check(s == "U" && cfgetospeed(&m) == r.baud, what);
	}
	chip_setup(0x44 | 0x0c | 0x03, 0x50, 10, 0x41, 0xaa);
	chip_send("U"); hear(1); ms(30);
	struct termios m = settings();
	check((m.c_cflag & CSIZE) == CS7 && (m.c_cflag & PARENB) && !(m.c_cflag & PARODD) && (m.c_cflag & CSTOPB), "7 bits, even parity, 2 stop bits");

	// LocalTalk must leave the device alone
	unplug(); ms(50);
	SCCReset();
	ms(2200);
	plug_in();
	wr(4, 0x20); wr(3, 0xdd); wr(5, 0x68);
	ms(100);
	check(write(far_end, "zz", 2) < 0, "synchronous mode doesn't use the device");
	SCCReset();

	// Driver
	check(drv->open(stop10 | noParity | data8 | baud9600) == noErr, "driver opens");
	m = settings();
	check(cfgetospeed(&m) == 9600 && (m.c_cflag & CSIZE) == CS8, "at 9600 baud, 8 bits");
	while (read(far_end, mac_ram, 100) > 0) ;
	check(driver_send("ATZ\r") && hear(4) == "ATZ\r", "driver sends");
	start_read(10);
	say("OK\r\n"); ms(60);
	check(!drv->read_done, "a read waits for all of its bytes");
	say("123456789");
	check(finish_read() == "OK\r\n123456", "and then completes");
	ms(20);
	drv->status(PB_IN, 0, kSERDInputCount);
	check(ReadMacInt32(PB_IN + csParam) == 3, "three bytes are left");
	start_read(3); finish_read();
	start_read(50); say("abc"); ms(60);
	check(control(1) == noErr && !drv->read_pending && ReadMacInt32(PB_IN + ioActCount) == 3, "KillIO ends a read and reports its bytes");
	check(control(kSERDConfiguration, stop20 | oddParity | data7 | baud2400) == noErr, "driver changes settings");
	m = settings();
	check(cfgetospeed(&m) == 2400 && (m.c_cflag & PARENB) && (m.c_cflag & PARODD) && (m.c_cflag & CSTOPB) && (m.c_cflag & CSIZE) == CS7, "2400 baud, 7 bits, odd parity, 2 stop bits");
	control(kSERDConfiguration, stop10 | noParity | data8 | baud9600);
	check(control(kSERDClockMIDI, 0x80) == noErr, "driver sets the MIDI clock");
	m = settings();
	check(cfgetospeed(&m) == 31250, "31250 baud");
	control(kSERDBaudRate, 28800);
	m = settings();
	check(cfgetospeed(&m) == 28800, "28800 baud");

	// Program that opens the driver, then uses the chip
	chip_setup(0x84, 0x28, 0);
	chip_send(inquiry);
	check(hear(6) == inquiry, "chip sends while the driver is open");
	say(reply);
	check(chip_hear(17) == reply, "chip receives while the driver is open");
	check(driver_send("back") && hear(4) == "back", "driver takes the port back");
	m = settings();
	check(cfgetospeed(&m) == 28800, "with its own speed");
	start_read(3); say("abc");
	check(finish_read() == "abc", "and its own input");
	drv->close();
	SCCReset();

	// Not plugged in
	ms(2300);
	check(open(link_path, O_RDWR | O_NOCTTY | O_NONBLOCK) >= 0, "device is free for others when unused");
	unplug();
	check(drv->open(stop10 | data8 | baud9600) == openErr, "driver reports a missing device");
	chip_setup(0x84, 0x28, 0);
	chip_send("lost");
	plug_in();
	ms(1300);
	chip_send("found");
	check(hear(5) == "found", "chip finds a device that is plugged in later");
	unplug();
	ms(200);
	chip_send("lost");
	plug_in();
	ms(2300);
	chip_send("again");
	check(hear(5) == "again", "and one that is unplugged and plugged in again");

	// The same while the old Mac has the port open
	ms(2300);
	check(drv->open(stop10 | data8 | baud9600) == noErr, "driver opens the port again");
	unplug();
	ms(300);
	plug_in();
	ms(1500);
	check(driver_send("still") && hear(5) == "still", "driver sends after its device was plugged in again");
	m = settings();
	check(cfgetospeed(&m) == 9600, "at its own speed");
	start_read(4); say("here");
	check(finish_read() == "here", "and receives");
	drv->close();

	// The port is connected to something else while the driver has it open
	const std::string midi = std::string("midi:") + MIDI_NAME, note("\x90\x3c\x40", 3);
	check(drv->open(stop20 | evenParity | data7 | baud2400) == noErr, "driver opens the port for switching");
	start_read(6); say("abc"); ms(60);
	SerialSetDevice(0, NULL);
	check(!SerialPortLink[0] && !SerialDevice(0) && drv->read_pending && !drv->read_done, "off: a read goes on waiting");
	check(driver_send("nowhere"), "and writes don't hang");
	drv->status(PB_IN, 0, kSERDInputCount);
	check(ReadMacInt32(PB_IN + csParam) == 0, "nothing comes in");
	control(kSERDBaudRate, 19200);
	SerialSetDevice(0, link_path);
	ms(20);
	m = settings();
	check(cfgetospeed(&m) == 19200 && (m.c_cflag & PARENB) && !(m.c_cflag & PARODD) && (m.c_cflag & CSTOPB) && (m.c_cflag & CSIZE) == CS7,
		"back on: the program's settings apply, also those it made meanwhile");
	say("def");
	check(finish_read() == "abcdef", "and the read completes with the rest");
	check(driver_send("back") && hear(4) == "back", "driver sends");

	SerialSetDevice(0, midi.c_str());
	check(MIDIPortBridge[0] && !SerialPortLink[0], "switched to MIDI");
	control(kSERDClockMIDI, 0x80);
	start_read(3);
	check(host_sends(note) && finish_read() == note, "MIDI comes in through the open port");
	unsigned out = MIDICountOut();
	check(driver_send(note), "and goes out");
	ms(50);
	check(MIDICountOut() == out + 1, "as one note");
	check(open(link_path, O_RDWR | O_NOCTTY | O_NONBLOCK) >= 0, "the serial device is free for others");
	start_read(3);
	SerialSetDevice(0, link_path);
	ms(20);
	check(!MIDIPortBridge[0] && !host_sends(note), "switched back: the MIDI port is gone");
	m = settings();
	check(cfgetospeed(&m) == 31250, "the cable runs at MIDI's speed");
	say("xyz");
	check(finish_read() == "xyz", "a read that began on MIDI completes on the cable");
	start_read(3);
	check(control(1) == noErr && !drv->read_pending, "KillIO works after switching");
	drv->close();

	check(drv->open(stop10 | data8 | baud9600) == noErr, "driver opens the port again");
	SerialSetDevice(0, NULL);
	unplug();
	SerialSetDevice(0, link_path);
	check(driver_send("lost"), "switched to a cable that isn't there: writes don't hang");
	start_read(4);
	plug_in();
	ms(1100);
	check(driver_send("found") && hear(5) == "found", "it works once it's plugged in");
	say("here");
	check(finish_read() == "here", "for a waiting read, too");
	for (int i = 0; i < 40; i++) {
		start_read(4);
		SerialSetDevice(0, i & 1 ? link_path : NULL);
		control(1);
	}
	check(!drv->read_pending && driver_send("ok") && hear(2) == "ok", "40 quick switches");
	drv->close();

	// The same with the chip
	SerialSetDevice(0, midi.c_str());
	chip_setup(0x84, 0x28, 0);
	host_sends(note);
	check(chip_hear(3) == note, "chip receives MIDI");
	SerialSetDevice(0, link_path);
	chip_send(inquiry);
	check(hear(6) == inquiry, "switched to the cable: chip sends");
	m = settings();
	check(cfgetospeed(&m) == 31250, "at MIDI's speed");
	say(reply);
	check(chip_hear(17) == reply, "and receives");
	SerialSetDevice(0, NULL);
	chip_send("nowhere");
	SerialSetDevice(0, midi.c_str());
	host_sends(note);
	check(chip_hear(3) == note, "and MIDI again");
	SCCReset();

	// VIA timer 1, set up the way Deluxe Music does it: 5 ms, free-running
	const uint32 HW = 0xb000, VIA = HW + VIA_OFFSET;
	VIAInit(HW);
	WriteMacInt32(0x1aa, 0x1234);
	WriteMacInt32(0x1d4, VIA);
	const int count = 3917 - 2;
	WriteMacInt8(VIA + 0x800, count & 0xff);
	WriteMacInt8(VIA + 0xa00, count >> 8);
	WriteMacInt8(VIA + 0x1600, ReadMacInt8(VIA + 0x1600) | 0x40);
	WriteMacInt8(VIA + 0x1c00, ReadMacInt8(VIA + 0x1c00) | 0x40);
	for (int i = 0; i < 100; i++) { ms(10); VIAInterrupt(); }
	clock_gettime(CLOCK_MONOTONIC, &a);
	ticks = 0;
	for (int i = 0; i < 100; i++) { ms(10); VIAInterrupt(); }
	clock_gettime(CLOCK_MONOTONIC, &b);
	t = b.tv_sec - a.tv_sec + (b.tv_nsec - a.tv_nsec) * 1e-9;
	check(ticks > t * 200 - 4 && ticks < t * 200 + 4, "timer 1 ticks at the right rate");
	WriteMacInt8(VIA + 0x1c00, 0x40);
	VIAInterrupt(); ticks = 0; ms(50); VIAInterrupt();
	check(ticks == 0, "and stops when its interrupt is turned off");
	WriteMacInt8(VIA + 0x0000, 0x5a);
	check(ReadMacInt8(VIA + 0x0000) == 0x5a, "other VIA registers are memory");
	VIAExit();

	SCCExit();
	SerialExit();
	unplug();
	printf(failures ? "%d FAILED\n" : "All tests passed\n", failures);
	return failures != 0;
}
