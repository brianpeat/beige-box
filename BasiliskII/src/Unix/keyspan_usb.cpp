/*
 *  keyspan_usb.cpp - Keyspan USA-28XG USB serial adapter, without a macOS driver
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  The adapter's messages are described in Keyspan's usa67msg.h, (C) 1998-2007 InnoSys
 *  Incorporated, which is part of the Linux driver.
 */

#include "keyspan_usb.h"

#include <stdlib.h>
#include <string.h>

bool KeyspanLoopback = false;

static int port_number(const char *device)		// 0, 1, or -1
{
	if (device == NULL || strncmp(device, "keyspan:", 8) != 0)
		return -1;
	return !strcmp(device + 8, "1") ? 0 : !strcmp(device + 8, "2") ? 1 : -1;
}

bool KeyspanIsPort(const char *device)
{
	return port_number(device) >= 0;
}

#ifdef __APPLE__

#include <sys/ioctl.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <util.h>

#include <algorithm>
#include <atomic>
#include <vector>

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>

typedef IOUSBDeviceInterface182 USBDevice;
typedef IOUSBInterfaceInterface190 USBInterface;

static const int VENDOR = 0x06cd, PRODUCT = 0x0135;
static const UInt8 CONFIGURATION = 1;			// All pipes are bulk pipes (2: input by interrupt)
static const unsigned CLOCK = 12000000;
static const int PACKET = 64;
static const double AHEAD = 0.02;				// Seconds of output to keep in the adapter
static const UInt32 WRITE_TIMEOUT = 2000;		// Milliseconds, if the device holds output off

// Pipes, by endpoint address
enum { CONTROL = 0x01, STATUS = 0x81 };
static const int DATA_OUT[2] = {0x02, 0x06}, DATA_IN[2] = {0x84, 0x88};

// Message to a port. All "SET" fields are 0xff if the fields after them are to be used.
enum {
	M_PORT, M_SET_CLOCK, M_BAUD_LOW, M_BAUD_HIGH, M_EXTERNAL_CLOCK, M_SET_LCR, M_LCR,
	M_SET_FLOW, M_CTS_FLOW, M_XON_FLOW, M_XON_CHAR, M_XOFF_CHAR, M_SET_RTS, M_RTS, M_SET_DTR, M_DTR,
	M_SET_PRESCALER, M_PRESCALER, M_FORWARD_LENGTH, M_DSR_FLOW, M_TX_ACK_THRESHOLD, M_LOOPBACK,
	M_TX_ON, M_TX_OFF, M_TX_FLUSH, M_TX_BREAK, M_RX_ON, M_RX_OFF, M_RX_FLUSH, M_RX_FORWARD,
	M_RETURN_STATUS, M_RESET_TOGGLE, M_SIZE
};
// Message from a port
enum { S_PORT, S_CTS, S_DCD, S_TX_OFF, S_TX_XOFF, S_TX_ACK, S_RX_ENABLED, S_CONTROL_RESPONSE, S_SIZE };

struct Adapter;

struct Port {
	Adapter *adapter;
	int number;
	bool used;						// Guarded by 'lock'
	int master;						// Our end of the pseudo-terminal
	dev_t tty;						// The other end
	int wake_pipe[2];
	pthread_t reader;
	std::atomic<bool> stop;
	std::atomic<int> out_lines;		// TIOCM_DTR, TIOCM_RTS
	std::atomic<int> in_lines;		// TIOCM_CTS, TIOCM_CD
	bool loopback;
	// Used by the writer thread only
	struct termios mode;
	int lines_set;
	double busy_until;				// When the bytes sent so far will be out
};

struct Adapter {
	UInt32 location;
	USBDevice **device;
	USBInterface **interface;
	UInt8 pipes[256];				// Endpoint address -> pipe
	int users;						// Ports in use, guarded by 'lock'
	pthread_t status_thread;
	std::atomic<bool> stop, gone;	// gone = unplugged
	pthread_mutex_t control_lock;
	Port ports[2];
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t port_closed = PTHREAD_COND_INITIALIZER;
static std::vector<Adapter *> adapters;			// Those that are open
static int closing = 0;							// Adapters that are being closed

static double now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static void sleep_until(double t)
{
	const double left = t - now();
	if (left > 0)
		usleep((useconds_t)(left * 1e6));
}


/*
 *  USB
 */

static io_iterator_t find_adapters(void)
{
	CFMutableDictionaryRef match = IOServiceMatching(kIOUSBDeviceClassName);
	const int ids[2] = {VENDOR, PRODUCT};
	const CFStringRef keys[2] = {CFSTR(kUSBVendorID), CFSTR(kUSBProductID)};
	for (int i = 0; i < 2; i++) {
		CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &ids[i]);
		CFDictionarySetValue(match, keys[i], n);
		CFRelease(n);
	}
	io_iterator_t it = 0;
	if (IOServiceGetMatchingServices(MACH_PORT_NULL, match, &it) != KERN_SUCCESS)
		return 0;
	return it;
}

bool KeyspanPresent(void)
{
	io_iterator_t it = find_adapters();
	if (!it)
		return false;
	io_service_t s = IOIteratorNext(it);
	if (s)
		IOObjectRelease(s);
	IOObjectRelease(it);
	return s != 0;
}

// Get the USB library's interface to a device or to one of its interfaces
static void *usb_library(io_service_t service, CFUUIDRef type, CFUUIDRef interface)
{
	IOCFPlugInInterface **plugin = NULL;
	SInt32 score;
	void *result = NULL;
	if (IOCreatePlugInInterfaceForService(service, type, kIOCFPlugInInterfaceID, &plugin, &score) != KERN_SUCCESS || !plugin)
		return NULL;
	if ((*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interface), &result) != S_OK)
		result = NULL;
	IODestroyPlugInInterface(plugin);
	return result;
}

static IOReturn write_pipe(Adapter *a, int endpoint, void *data, UInt32 len)
{
	USBInterface **i = a->interface;
	const UInt8 pipe = a->pipes[endpoint];
	IOReturn err = (*i)->WritePipeTO(i, pipe, data, len, WRITE_TIMEOUT, WRITE_TIMEOUT);
	if (err == kIOUSBPipeStalled || err == kIOUSBTransactionTimeout)
		(*i)->ClearPipeStallBothEnds(i, pipe);
	return err;
}

// Returns false if the pipe can't be used any more
static bool read_pipe(Adapter *a, int endpoint, std::atomic<bool> &stop, unsigned char *buf, UInt32 *len)
{
	USBInterface **i = a->interface;
	const UInt8 pipe = a->pipes[endpoint];
	for (int errors = 0; errors < 10 && !stop && !a->gone; errors++) {
		*len = PACKET;
		IOReturn err = (*i)->ReadPipe(i, pipe, buf, len);
		if (err == kIOReturnSuccess)
			return true;
		if (stop || err == kIOReturnNoDevice || err == kIOReturnNotOpen)
			return false;
		if (err == kIOUSBPipeStalled)
			(*i)->ClearPipeStallBothEnds(i, pipe);
		usleep(10000);
	}
	return false;
}

static void wake(Port *p)
{
	char b = 0;
	while (write(p->wake_pipe[1], &b, 1) < 0 && errno == EINTR)
		;
}

static void unplugged(Adapter *a)
{
	a->gone = true;
	pthread_mutex_lock(&lock);
	for (Port &p : a->ports)
		if (p.used)
			wake(&p);
	pthread_mutex_unlock(&lock);
}

static void *status_loop(void *arg)
{
	Adapter *a = (Adapter *)arg;
	unsigned char m[PACKET];
	UInt32 len;
	while (read_pipe(a, STATUS, a->stop, m, &len))
		if (len == S_SIZE && m[S_PORT] < 2)
			a->ports[m[S_PORT]].in_lines = (m[S_CTS] ? TIOCM_CTS : 0) | (m[S_DCD] ? TIOCM_CD : 0);
	if (!a->stop)
		unplugged(a);
	return NULL;
}

// Close what is open of an adapter
static void free_adapter(Adapter *a)
{
	if (a->interface) {
		(*a->interface)->USBInterfaceClose(a->interface);
		(*a->interface)->Release(a->interface);
	}
	if (a->device) {
		(*a->device)->USBDeviceClose(a->device);
		(*a->device)->Release(a->device);
	}
	pthread_mutex_destroy(&a->control_lock);
	delete a;
}

static bool open_interface(Adapter *a)
{
	USBDevice **d = a->device;
	if ((*d)->USBDeviceOpen(d) != kIOReturnSuccess)		// Another program has it
		return false;
	if ((*d)->SetConfiguration(d, CONFIGURATION) != kIOReturnSuccess)
		return false;

	IOUSBFindInterfaceRequest any = {kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare,
		kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare};
	io_service_t service = 0;
	for (int i = 0; i < 40 && !service; i++) {		// macOS may need a moment to find it
		if (i > 0)
			usleep(5000);
		io_iterator_t it = 0;
		if ((*d)->CreateInterfaceIterator(d, &any, &it) != kIOReturnSuccess)
			return false;
		service = IOIteratorNext(it);
		IOObjectRelease(it);
	}
	if (!service)
		return false;
	USBInterface **i = (USBInterface **)usb_library(service, kIOUSBInterfaceUserClientTypeID, kIOUSBInterfaceInterfaceID190);
	IOObjectRelease(service);
	if (!i)
		return false;
	a->interface = i;
	if ((*i)->USBInterfaceOpen(i) != kIOReturnSuccess)
		return false;

	UInt8 count = 0;
	(*i)->GetNumEndpoints(i, &count);
	for (int pipe = 1; pipe <= count; pipe++) {
		UInt8 direction, number, type, interval;
		UInt16 size;
		if ((*i)->GetPipeProperties(i, pipe, &direction, &number, &type, &size, &interval) == kIOReturnSuccess)
			a->pipes[number | (direction == kUSBIn ? 0x80 : 0)] = pipe;
	}
	for (int e : {(int)CONTROL, (int)STATUS, DATA_OUT[0], DATA_OUT[1], DATA_IN[0], DATA_IN[1]})
		if (!a->pipes[e])
			return false;
	return true;
}

// Call with the lock held
static Adapter *open_adapter(io_service_t service)
{
	USBDevice **d = (USBDevice **)usb_library(service, kIOUSBDeviceUserClientTypeID, kIOUSBDeviceInterfaceID182);
	if (!d)
		return NULL;
	Adapter *a = new Adapter();
	a->device = d;
	pthread_mutex_init(&a->control_lock, NULL);
	(*d)->GetLocationID(d, &a->location);
	for (const Adapter *other : adapters)
		if (other->location == a->location && !other->gone) {
			(*d)->Release(d);
			a->device = NULL;
			free_adapter(a);
			return NULL;
		}
	for (int i = 0; i < 2; i++) {
		a->ports[i].adapter = a;
		a->ports[i].number = i;
	}
	if (!open_interface(a) || pthread_create(&a->status_thread, NULL, status_loop, a) != 0) {
		free_adapter(a);
		return NULL;
	}
	adapters.push_back(a);
	return a;
}

// Call without the lock, after the last port was closed and the adapter taken off the list
static void close_adapter(Adapter *a)
{
	a->stop = true;
	(*a->interface)->AbortPipe(a->interface, a->pipes[STATUS]);
	pthread_join(a->status_thread, NULL);
	free_adapter(a);
}


/*
 *  Port settings
 */

// The speed is CLOCK / 16 / (prescaler / 8) / divisor
static bool speed_values(unsigned baud, unsigned char *m)
{
	double best = 0.03;			// More than 3 % off doesn't work
	bool found = false;
	for (int prescaler = 8; baud > 0 && prescaler < 256; prescaler++) {
		const double ideal = CLOCK * 8.0 / 16 / prescaler / baud;
		const int divisor = (int)(ideal + 0.5);
		if (divisor < 1 || divisor > 0xffff)
			continue;
		const double error = divisor > ideal ? divisor / ideal - 1 : ideal / divisor - 1;
		if (error < best) {
			best = error;
			found = true;
			m[M_SET_CLOCK] = m[M_SET_PRESCALER] = 0xff;
			m[M_PRESCALER] = prescaler;
			m[M_BAUD_LOW] = divisor & 0xff;
			m[M_BAUD_HIGH] = divisor >> 8;
		}
	}
	return found;
}

static unsigned speed(const Port *p)
{
	const speed_t s = cfgetospeed(&p->mode);
	return s ? (unsigned)s : 9600;
}

enum { OPEN, CHANGE, CLOSE };

static bool send_settings(Port *p, int what)
{
	unsigned char m[M_SIZE];
	memset(m, 0, sizeof(m));
	const tcflag_t c = p->mode.c_cflag;
	const int lines = what == CLOSE ? 0 : p->out_lines.load();

	m[M_PORT] = p->number;
	if (what != CLOSE && !speed_values(speed(p), m))
		fprintf(stderr, "Serial: the Keyspan adapter can't do %u baud\n", speed(p));
	m[M_SET_LCR] = 0xff;
	m[M_LCR] = (c & CSIZE) == CS5 ? 0 : (c & CSIZE) == CS6 ? 1 : (c & CSIZE) == CS7 ? 2 : 3;
	if (c & CSTOPB)
		m[M_LCR] |= 0x04;
	if (c & PARENB)
		m[M_LCR] |= (c & PARODD) ? 0x08 : 0x18;
	m[M_SET_FLOW] = 0xff;
	m[M_CTS_FLOW] = (c & CCTS_OFLOW) ? 1 : 0;
	m[M_XON_CHAR] = 17;
	m[M_XOFF_CHAR] = 19;
	m[M_SET_RTS] = m[M_SET_DTR] = 0xff;
	m[M_RTS] = what != CLOSE;	// The transmitter's output. Like a Mac, the ports have no RTS line.
	m[M_DTR] = (lines & TIOCM_DTR) ? 1 : 0;
	m[M_FORWARD_LENGTH] = speed(p) <= 38400 ? 1 : 16;	// Don't let MIDI wait
	m[M_LOOPBACK] = p->loopback;
	m[M_TX_ON] = what != CLOSE;
	m[M_TX_OFF] = what == CLOSE;
	m[M_RX_ON] = what == OPEN;
	m[M_RX_OFF] = what == CLOSE;
	m[M_RX_FLUSH] = what != CHANGE;
	m[M_RESET_TOGGLE] = what == OPEN ? 0xff : 0;

	pthread_mutex_lock(&p->adapter->control_lock);
	const IOReturn err = write_pipe(p->adapter, CONTROL, m, sizeof(m));
	pthread_mutex_unlock(&p->adapter->control_lock);
	p->lines_set = lines;
	return err == kIOReturnSuccess;
}

// Look at the settings of the pseudo-terminal
static void update_settings(Port *p)
{
	struct termios t;
	if (tcgetattr(p->master, &t) < 0)
		return;
	const tcflag_t used = CSIZE | CSTOPB | PARENB | PARODD | CCTS_OFLOW;
	const bool line = (t.c_cflag & used) != (p->mode.c_cflag & used) || cfgetospeed(&t) != cfgetospeed(&p->mode);
	if (!line && p->out_lines == p->lines_set)
		return;
	if (line)
		sleep_until(p->busy_until);		// The bytes before it go out at the old speed
	p->mode = t;
	send_settings(p, CHANGE);
}


/*
 *  Threads of a port
 */

static void *read_loop(void *arg)
{
	Port *p = (Port *)arg;
	Adapter *a = p->adapter;
	unsigned char in[PACKET], data[PACKET];
	UInt32 len;
	while (read_pipe(a, DATA_IN[p->number], p->stop, in, &len)) {
		int n = 0;
		if (len > 0 && in[0] & 0x80) {
			// Some bytes had errors: each has its status before it
			for (UInt32 i = 0; i + 1 < len; i += 2)
				if (!(in[i] & 0x1c))		// Parity, framing, break
					data[n++] = in[i + 1];
		} else
			for (UInt32 i = 1; i < len; i++)
				data[n++] = in[i];
		if (n > 0)
			(void)!write(p->master, data, n);	// Lost if the program doesn't read, as with a real port
	}
	if (!p->stop)
		unplugged(a);
	return NULL;
}

static void *port_loop(void *arg)
{
	Port *p = (Port *)arg;
	Adapter *a = p->adapter;
	bool open = true;
	while (open && !a->gone) {
		struct pollfd fds[2] = {{p->master, POLLIN, 0}, {p->wake_pipe[0], POLLIN, 0}};
		poll(fds, 2, 250);
		char junk[64];
		if (fds[1].revents)
			while (read(p->wake_pipe[0], junk, sizeof(junk)) > 0)
				;
		if (a->gone)
			break;
		update_settings(p);
		if (!fds[0].revents)
			continue;

		// Only a little at a time, so that a change of speed or Panic needn't wait for long
		unsigned char out[PACKET];
		const double byte_time = 10.0 / speed(p);
		const int most = std::min(PACKET - 1, std::max(1, (int)(AHEAD / byte_time)));
		sleep_until(p->busy_until - AHEAD);
		const ssize_t n = read(p->master, out + 1, most);
		if (n > 0) {
			out[0] = 0;					// No reply when it's sent
			const IOReturn err = write_pipe(a, DATA_OUT[p->number], out, (UInt32)n + 1);
			if (err == kIOReturnNoDevice)
				a->gone = true;
			p->busy_until = std::max(p->busy_until, now()) + n * byte_time;
		} else if (n == 0 || (errno != EAGAIN && errno != EINTR))
			open = false;				// The program has closed it
	}

	if (!a->gone) {
		sleep_until(p->busy_until + 0.005);
		send_settings(p, CLOSE);
	}
	p->stop = true;
	(*a->interface)->AbortPipe(a->interface, a->pipes[DATA_IN[p->number]]);
	pthread_join(p->reader, NULL);

	pthread_mutex_lock(&lock);
	close(p->master);					// Hangs up, if the adapter was unplugged
	close(p->wake_pipe[0]);
	close(p->wake_pipe[1]);
	const bool last = --a->users == 0;
	if (last) {
		// Another open has to wait until the adapter is free again
		adapters.erase(std::find(adapters.begin(), adapters.end(), a));
		a->stop = true;
		closing++;
	}
	p->used = false;
	if (last) {
		// The status thread may be waiting for the lock in unplugged()
		pthread_mutex_unlock(&lock);
		close_adapter(a);
		pthread_mutex_lock(&lock);
		closing--;
	}
	pthread_cond_broadcast(&port_closed);
	pthread_mutex_unlock(&lock);
	return NULL;
}


/*
 *  Interface
 */

// Call with the lock held
static bool start_port(Port *p, int *fd)
{
	Adapter *a = p->adapter;
	struct termios t;
	memset(&t, 0, sizeof(t));
	cfmakeraw(&t);
	t.c_cflag |= CREAD | CLOCAL | CS8;
	t.c_cc[VMIN] = 1;
	cfsetspeed(&t, 9600);
	int slave;
	if (openpty(&p->master, &slave, NULL, &t, NULL) < 0)
		return false;
	if (pipe(p->wake_pipe) < 0) {
		close(p->master);
		close(slave);
		return false;
	}
	for (int f : {p->master, slave, p->wake_pipe[0], p->wake_pipe[1]}) {
		fcntl(f, F_SETFL, fcntl(f, F_GETFL) | O_NONBLOCK);
		fcntl(f, F_SETFD, FD_CLOEXEC);
	}
	struct stat st;
	fstat(slave, &st);
	p->tty = st.st_rdev;
	p->mode = t;
	p->busy_until = 0;
	p->stop = false;
	p->loopback = KeyspanLoopback;
	p->out_lines = TIOCM_DTR | TIOCM_RTS;
	p->in_lines = 0;

	pthread_t thread;
	bool ok = send_settings(p, OPEN);
	if (ok) {
		// The adapter starts counting packets anew
		(*a->interface)->ClearPipeStallBothEnds(a->interface, a->pipes[DATA_IN[p->number]]);
		(*a->interface)->ClearPipeStallBothEnds(a->interface, a->pipes[DATA_OUT[p->number]]);
		ok = pthread_create(&p->reader, NULL, read_loop, p) == 0;
	}
	if (ok && pthread_create(&thread, NULL, port_loop, p) != 0) {
		p->stop = true;
		(*a->interface)->AbortPipe(a->interface, a->pipes[DATA_IN[p->number]]);
		pthread_join(p->reader, NULL);
		ok = false;
	}
	if (!ok) {
		close(p->master);
		close(slave);
		close(p->wake_pipe[0]);
		close(p->wake_pipe[1]);
		return false;
	}
	pthread_detach(thread);
	p->used = true;
	a->users++;
	*fd = slave;
	return true;
}

// Call with the lock held
static int try_open(int number)
{
	int fd = -1;
	for (Adapter *a : adapters)
		if (!a->gone && !a->ports[number].used && start_port(&a->ports[number], &fd))
			return fd;
	io_iterator_t it = find_adapters();
	io_service_t service;
	while (it && fd < 0 && (service = IOIteratorNext(it))) {
		Adapter *a = open_adapter(service);
		IOObjectRelease(service);
		if (a && !start_port(&a->ports[number], &fd)) {
			adapters.pop_back();
			pthread_mutex_unlock(&lock);
			close_adapter(a);
			pthread_mutex_lock(&lock);
		}
	}
	if (it)
		IOObjectRelease(it);
	return fd;
}

int KeyspanOpen(const char *device)
{
	const int number = port_number(device);
	if (number < 0 || !KeyspanPresent())
		return -1;
	pthread_mutex_lock(&lock);
	int fd = -1;
	const double until = now() + 0.5;
	while ((fd = try_open(number)) < 0) {
		// It may be sending its last bytes after a close
		bool busy = closing > 0;
		for (const Adapter *a : adapters)
			busy |= a->ports[number].used;
		if (!busy || now() >= until)
			break;
		struct timespec wait = {0, 50000000};
		pthread_cond_timedwait_relative_np(&port_closed, &lock, &wait);
	}
	pthread_mutex_unlock(&lock);
	return fd;
}

// The port that a file descriptor belongs to, or NULL. Call with the lock held.
static Port *port_of(int fd)
{
	struct stat st;
	if (adapters.empty() || fd < 0 || fstat(fd, &st) < 0 || !S_ISCHR(st.st_mode))
		return NULL;
	for (Adapter *a : adapters)
		for (Port &p : a->ports)
			if (p.used && p.tty == st.st_rdev)
				return &p;
	return NULL;
}

bool KeyspanSettingsChanged(int fd)
{
	return KeyspanSetLines(fd, 0, 0);
}

bool KeyspanSetLines(int fd, int on, int off)
{
	pthread_mutex_lock(&lock);
	Port *p = port_of(fd);
	if (p) {
		p->out_lines = (p->out_lines | on) & ~off;
		wake(p);
	}
	pthread_mutex_unlock(&lock);
	return p != NULL;
}

bool KeyspanGetLines(int fd, int *lines)
{
	pthread_mutex_lock(&lock);
	Port *p = port_of(fd);
	if (p)
		*lines = p->out_lines | p->in_lines;
	pthread_mutex_unlock(&lock);
	return p != NULL;
}

#else

// Linux has a driver for it, which makes /dev/ttyUSB*
bool KeyspanPresent(void) { return false; }
int KeyspanOpen(const char *) { return -1; }
bool KeyspanSettingsChanged(int) { return false; }
bool KeyspanSetLines(int, int, int) { return false; }
bool KeyspanGetLines(int, int *) { return false; }

#endif
