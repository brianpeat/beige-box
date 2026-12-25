/*
 *  serial_link.cpp - Connect an emulated serial port to a real serial device
 *
 *  Beige Box (C) 2026, based on Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 */

#include <sys/ioctl.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <deque>
#include <string>
#include <vector>

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/serial/IOSerialKeys.h>
#include <IOKit/serial/ioss.h>
#else
#include <glob.h>
#endif

#include "keyspan_usb.h"
#include "midi_monitor.h"
#include "serial_link.h"

SerialLink *SerialPortLink[2] = {NULL, NULL};

static std::atomic<void (*)(void)> receive_notify(NULL);

void SerialLinkSetReceiveNotify(void (*notify)(void))
{
	receive_notify = notify;
}

static const size_t QUEUE_SIZE = 16384;		// Bytes kept in each direction
static const double RETRY_TIME = 1.0;		// Seconds between attempts to open the device
static const double LINGER_TIME = 2.0;		// Programs may switch the chip off and on again
static const double DRAIN_TIME = 1.0;		// Give up on output that is stuck this long
static const unsigned MIDI_BAUD = 31250;

struct SerialLink {
	std::string device;

	pthread_mutex_t fd_lock;	// Guards fd, users and path
	int fd;
	int users;					// Driver and thread: 0..2
	bool dead;					// Unplugged, but the driver still has fd
	bool driver_open;
	bool replugged;				// The driver has to set its speed again
	std::string path;			// Device that is open

	pthread_mutex_t out_lock;	// Held while writing, so the monitor sees the same order
	MIDIMonitor *monitor;		// For the traffic lights and Panic

	pthread_mutex_t lock;		// Guards everything below
	pthread_t thread;
	int wake_pipe[2];
	bool quit;
	bool silence;				// Turn off all notes
	SerialLinkConfig config;
	bool config_changed;
	bool chip_active;			// The chip used the port last, not the driver
	std::deque<unsigned char> tx, rx;
};

static double now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}


/*
 *  Line settings
 */

static const struct { unsigned baud; speed_t speed; } standard_speeds[] = {
	{50, B50}, {75, B75}, {110, B110}, {134, B134}, {150, B150}, {200, B200},
	{300, B300}, {600, B600}, {1200, B1200}, {1800, B1800}, {2400, B2400},
	{4800, B4800},
#ifdef B7200
	{7200, B7200},
#endif
	{9600, B9600},
#ifdef B14400
	{14400, B14400},
#endif
	{19200, B19200},
#ifdef B28800
	{28800, B28800},
#endif
	{38400, B38400}, {57600, B57600}, {115200, B115200}, {230400, B230400}
};

unsigned SerialLinkNearestBaud(unsigned baud)
{
	static const unsigned rates[] = {
		50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 3600, 4800, 7200, 9600,
		14400, 19200, 28800, 31250, 38400, 57600, 115200, 230400
	};
	for (unsigned r : rates)
		if (baud >= r - r / 50 && baud <= r + r / 50)
			return r;
	return baud;
}

bool SerialLinkApply(int fd, struct termios *mode, unsigned baud)
{
	speed_t speed = B9600;		// Stand-in for speeds that termios doesn't know
	bool standard = false;
	for (const auto &s : standard_speeds)
		if (s.baud == baud) {
			speed = s.speed;
			standard = true;
		}
	cfsetispeed(mode, speed);
	cfsetospeed(mode, speed);

	// Adapters sometimes refuse the first change after a non-standard speed
	bool ok = false;
	for (int i = 0; i < 3 && !ok; i++) {
		if (i > 0)
			usleep(20000);
		ok = (tcsetattr(fd, TCSANOW, mode) == 0);
#ifdef __APPLE__
		if (ok && !standard) {
			speed_t custom = baud;
			ok = (ioctl(fd, IOSSIOSPEED, &custom) == 0);
			if (!ok && errno == ENOTTY) {
				// Not a real port (a pseudo-terminal): the speed is only a number
				struct termios t = *mode;
				cfsetspeed(&t, baud);
				ok = tcsetattr(fd, TCSANOW, &t) == 0;
				break;
			}
		}
#else
		if (ok && !standard)
			return false;
#endif
	}
	if (!ok)
		fprintf(stderr, "Serial: could not set %u baud (%s)\n", baud, strerror(errno));
	KeyspanSettingsChanged(fd);
	return ok;
}

void SerialLinkSetLines(int fd, int on, int off)
{
	if (KeyspanSetLines(fd, on, off))
		return;
	if (on)
		ioctl(fd, TIOCMBIS, &on);
	if (off)
		ioctl(fd, TIOCMBIC, &off);
}

int SerialLinkGetLines(int fd)
{
	int lines = 0;
	if (!KeyspanGetLines(fd, &lines) && ioctl(fd, TIOCMGET, &lines) < 0)
		return 0;
	return lines;
}

static void apply_config(int fd, const SerialLinkConfig &c)
{
	struct termios mode;
	if (tcgetattr(fd, &mode) < 0)
		return;
	cfmakeraw(&mode);
	mode.c_cflag &= ~(CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS);
	mode.c_cflag |= CLOCAL | CREAD | HUPCL;
	static const tcflag_t sizes[] = {CS5, CS6, CS7, CS8};
	mode.c_cflag |= sizes[c.data_bits - 5];
	if (c.parity)
		mode.c_cflag |= PARENB | (c.parity == 1 ? PARODD : 0);
	if (c.two_stop_bits)
		mode.c_cflag |= CSTOPB;
	mode.c_cc[VMIN] = 1;
	mode.c_cc[VTIME] = 0;
	SerialLinkApply(fd, &mode, c.baud);
}


/*
 *  Finding and opening the device
 */

#ifdef __APPLE__
// The part of the USB device that a port belongs to, 0 = unknown. Adapters with several
// ports have one each.
static uint64_t usb_interface(io_object_t port)
{
	io_registry_entry_t entry = port, parent;
	uint64_t id = 0;
	IOObjectRetain(entry);
	while (!IOObjectConformsTo(entry, "IOUSBHostInterface")) {
		kern_return_t err = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent);
		IOObjectRelease(entry);
		if (err != KERN_SUCCESS)
			return 0;
		entry = parent;
	}
	IORegistryEntryGetRegistryEntryID(entry, &id);
	IOObjectRelease(entry);
	return id;
}
#endif

// The USB serial adapters that are plugged in. Two drivers can make a port for the
// same adapter (Apple's and the chip maker's): only the one named after its serial number
// counts, or the Mac's two ports could end up on one cable. The launcher does the same.
std::vector<SerialAdapter> SerialAdapters(void)
{
	std::vector<SerialAdapter> found;
#ifdef __APPLE__
	io_iterator_t it;
	if (IOServiceGetMatchingServices(MACH_PORT_NULL,
	                                 IOServiceMatching(kIOSerialBSDServiceValue), &it) != KERN_SUCCESS)
		return found;
	std::vector<uint64_t> places;
	io_object_t port;
	while ((port = IOIteratorNext(it))) {
		CFTypeRef usb = IORegistryEntrySearchCFProperty(port, kIOServicePlane, CFSTR("idVendor"), NULL,
			kIORegistryIterateRecursively | kIORegistryIterateParents);
		CFTypeRef path = IORegistryEntryCreateCFProperty(port, CFSTR(kIOCalloutDeviceKey), NULL, 0);
		char buf[1024];
		if (usb && path && CFGetTypeID(path) == CFStringGetTypeID()
		 && CFStringGetCString((CFStringRef)path, buf, sizeof(buf), kCFStringEncodingUTF8))
		{
			SerialAdapter a = {buf, "USB serial adapter"};
			const std::string &p = a.path;
			CFTypeRef name = IORegistryEntrySearchCFProperty(port, kIOServicePlane, CFSTR("USB Product Name"), NULL,
				kIORegistryIterateRecursively | kIORegistryIterateParents);
			if (name && CFGetTypeID(name) == CFStringGetTypeID()
			 && CFStringGetCString((CFStringRef)name, buf, sizeof(buf), kCFStringEncodingUTF8))
				a.name = buf;
			if (name)
				CFRelease(name);
			uint64_t place = usb_interface(port);
			size_t i = 0;
			while (i < places.size() && (place == 0 || places[i] != place))
				i++;
			if (i == places.size()) {
				found.push_back(a);
				places.push_back(place);
			} else {
				CFTypeRef serial = IORegistryEntrySearchCFProperty(port, kIOServicePlane, CFSTR("USB Serial Number"),
					NULL, kIORegistryIterateRecursively | kIORegistryIterateParents);
				if (serial && CFGetTypeID(serial) == CFStringGetTypeID()
				 && CFStringGetCString((CFStringRef)serial, buf, sizeof(buf), kCFStringEncodingUTF8)) {
					std::string s = buf;
					if (!s.empty() && p.size() > s.size() && p.compare(p.size() - s.size(), s.size(), s) == 0)
						found[i] = a;
				}
				if (serial)
					CFRelease(serial);
			}
		}
		if (usb)
			CFRelease(usb);
		if (path)
			CFRelease(path);
		IOObjectRelease(port);
	}
	IOObjectRelease(it);
#else
	glob_t g;
	if (glob("/dev/ttyUSB*", 0, NULL, &g) == 0)
		for (size_t i = 0; i < g.gl_pathc; i++)
			found.push_back({g.gl_pathv[i], "USB serial adapter"});
	globfree(&g);
#endif
	if (KeyspanPresent()) {
		found.push_back({"keyspan:1", "Keyspan USA-28XG, Port 1"});
		found.push_back({"keyspan:2", "Keyspan USA-28XG, Port 2"});
	}
	return found;
}

static int open_device(const std::string &path)
{
	if (KeyspanIsPort(path.c_str()))
		return KeyspanOpen(path.c_str());
	int fd = open(path.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return -1;
#ifdef TIOCEXCL
	ioctl(fd, TIOCEXCL);		// Two programs reading would each get half of the data
#endif
	// Many devices only talk while these lines are on (the Alesis QS synths need RTS)
	int lines = TIOCM_DTR | TIOCM_RTS;
	ioctl(fd, TIOCMBIS, &lines);
#ifdef __APPLE__
	unsigned long latency = 1000;	// Microseconds; adapters collect input for 16 ms by default
	ioctl(fd, IOSSDATALAT, &latency);
#endif
	return fd;
}

// Open the device if it isn't; call with fd_lock held
static void open_link(SerialLink *l)
{
	if (l->fd < 0 || l->dead) {
		std::vector<std::string> paths;
		if (l->device == "usbserial") {
			for (const SerialAdapter &a : SerialAdapters())
				paths.push_back(a.path);
		} else
			paths.push_back(l->device);
		// An adapter that the other port has open refuses to open again
		for (const std::string &p : paths) {
			int opened = open_device(p);
			if (opened >= 0) {
				if (l->dead) {
					// Put it where the driver expects it
					dup2(opened, l->fd);
					fcntl(l->fd, F_SETFD, FD_CLOEXEC);
					close(opened);
					l->dead = false;
					l->replugged = true;
				} else
					l->fd = opened;
				l->path = p;
				printf("Serial: opened %s\n", p.c_str());
				break;
			}
		}
	}
}

// Get the shared file descriptor, opening the device for the first user
static int acquire(SerialLink *l, bool driver = false)
{
	pthread_mutex_lock(&l->fd_lock);
	open_link(l);
	int fd = l->dead ? -1 : l->fd;
	if (fd >= 0) {
		l->users++;
		if (driver) {
			l->driver_open = true;
			l->replugged = false;
		}
	}
	pthread_mutex_unlock(&l->fd_lock);
	return fd;
}

static bool hung_up(int fd)
{
	struct pollfd p = {fd, POLLIN, 0};		// Without POLLIN, macOS doesn't tell
	return poll(&p, 1, 0) > 0 && (p.revents & (POLLHUP | POLLERR | POLLNVAL));
}

// Only the driver has the device: is it still there, or back? Returns false if
// there is no need to ask again.
static bool watch_driver_device(SerialLink *l)
{
	pthread_mutex_lock(&l->fd_lock);
	const bool watch = l->driver_open;
	if (watch) {
		if (!l->dead)
			l->dead = hung_up(l->fd);
		if (l->dead)
			open_link(l);
	}
	pthread_mutex_unlock(&l->fd_lock);
	return watch;
}

// Let the last bytes out. tcdrain() and close() would wait minutes, or forever,
// for a device that has stopped accepting them.
static void drain(int fd)
{
	int left = 0, last = -1;
	double changed = now();
	while (ioctl(fd, TIOCOUTQ, &left) == 0 && left > 0 && now() - changed < DRAIN_TIME) {
		if (left != last) {
			last = left;
			changed = now();
		}
		usleep(5000);
	}
}

static void release(SerialLink *l, bool unplugged = false)
{
	pthread_mutex_lock(&l->fd_lock);
	if (unplugged)
		l->dead = true;
	if (l->users > 0 && --l->users == 0) {
		if (!l->dead)
			drain(l->fd);
		tcflush(l->fd, TCIOFLUSH);
		close(l->fd);
		l->fd = -1;
		l->dead = false;
		printf("Serial: closed %s\n", l->path.c_str());
	}
	pthread_mutex_unlock(&l->fd_lock);
}


/*
 *  MIDI
 */

ssize_t SerialLinkWrite(SerialLink *l, int fd, const void *data, size_t len, bool midi)
{
	pthread_mutex_lock(&l->out_lock);
	ssize_t n = write(fd, data, len);
	const int error = errno;
	if (midi && n > 0)
		MIDIMonitorOut(l->monitor, (const unsigned char *)data, (int)n);
	pthread_mutex_unlock(&l->out_lock);
	errno = error;
	return n;
}

void SerialLinkDidRead(SerialLink *l, const void *data, size_t len, bool midi)
{
	if (midi)
		MIDIMonitorIn(l->monitor, (const unsigned char *)data, (int)len);
}

// Turn off all notes, between two bytes of whatever the old Mac is sending
static void send_silence(SerialLink *l)
{
	const int fd = acquire(l);		// The program may have closed the port already
	if (fd < 0)
		return;
	pthread_mutex_lock(&l->fd_lock);
	const bool alone = l->users == 1;
	pthread_mutex_unlock(&l->fd_lock);
	if (alone) {
		SerialLinkConfig c;
		memset(&c, 0, sizeof(c));
		c.baud = MIDI_BAUD;
		c.data_bits = 8;
		apply_config(fd, c);
	}
	pthread_mutex_lock(&l->out_lock);
	const std::string s = MIDIMonitorSilence(l->monitor, true);
	const double until = now() + DRAIN_TIME;
	for (size_t done = 0; done < s.size() && now() < until; ) {
		ssize_t n = write(fd, s.data() + done, s.size() - done);
		if (n > 0)
			done += n;
		else if (n < 0 && (errno == EAGAIN || errno == EINTR))
			usleep(2000);
		else
			break;
	}
	pthread_mutex_unlock(&l->out_lock);
	release(l);						// Waits until it is out, if nobody else has the port open
}


/*
 *  Thread that moves the serial chip's bytes
 */

static void wake(SerialLink *l)
{
	char b = 0;
	while (write(l->wake_pipe[1], &b, 1) < 0 && errno == EINTR)
		;
}

static void *link_thread(void *arg)
{
	SerialLink *l = (SerialLink *)arg;
	int fd = -1;
	double retry_at = 0, off_since = 0;
	bool reported = false;

	for (;;) {
		pthread_mutex_lock(&l->lock);
		bool quit = l->quit, silence = l->silence, enabled = l->config.enabled, active = l->chip_active;
		l->silence = false;
		SerialLinkConfig config = l->config;
		bool apply = l->config_changed && active;
		std::vector<unsigned char> out;
		if (fd >= 0)
			out.assign(l->tx.begin(), l->tx.end());
		pthread_mutex_unlock(&l->lock);

		if (silence)
			send_silence(l);

		double t = now();
		int timeout = -1;
		if (enabled) {
			off_since = 0;
			if (fd < 0 && !quit) {
				if (t >= retry_at) {
					fd = acquire(l);
					retry_at = t + RETRY_TIME;
					if (fd >= 0) {
						reported = false;
						pthread_mutex_lock(&l->lock);
						l->config_changed = true;
						pthread_mutex_unlock(&l->lock);
						continue;
					}
					if (!reported)
						fprintf(stderr, "Serial: could not open %s, waiting for it\n", l->device.c_str());
					reported = true;
				}
				// Bytes for a device that isn't there are lost, as with an unplugged cable
				pthread_mutex_lock(&l->lock);
				l->tx.clear();
				pthread_mutex_unlock(&l->lock);
				timeout = (int)((retry_at - t) * 1000) + 1;
			}
		} else if (fd >= 0) {
			if (off_since == 0)
				off_since = t;
			if (out.empty() && t - off_since >= LINGER_TIME) {
				release(l);
				fd = -1;
				continue;
			}
			timeout = std::max((int)((off_since + LINGER_TIME - t) * 1000), 0) + 1;
		} else if (!quit && watch_driver_device(l))
			timeout = (int)(RETRY_TIME * 1000);
		if (quit) {
			if (fd >= 0)
				release(l);
			break;
		}

		bool failed = false, blocked = false;
		if (fd >= 0 && !active) {
			// The driver reads now, so look instead of waiting for input
			failed = hung_up(fd);
			if (timeout < 0 || timeout > RETRY_TIME * 1000)
				timeout = (int)(RETRY_TIME * 1000);
		}
		if (fd >= 0 && apply) {
			drain(fd);
			apply_config(fd, config);
			pthread_mutex_lock(&l->lock);
			if (memcmp(&config, &l->config, sizeof(config)) == 0)
				l->config_changed = false;
			pthread_mutex_unlock(&l->lock);
		}
		if (!out.empty() && !failed) {
			ssize_t n = SerialLinkWrite(l, fd, &out[0], out.size(), config.baud == MIDI_BAUD);
			if (n > 0) {
				pthread_mutex_lock(&l->lock);
				l->tx.erase(l->tx.begin(), l->tx.begin() + n);
				pthread_mutex_unlock(&l->lock);
			} else if (errno != EINTR && errno != EAGAIN)
				failed = true;
			blocked = (n < (ssize_t)out.size());
		}

		struct pollfd fds[2];
		fds[0].fd = l->wake_pipe[0];
		fds[0].events = POLLIN;
		fds[1].fd = fd;			// Ignored if negative
		fds[1].events = (active ? POLLIN : 0) | (blocked ? POLLOUT : 0);
		fds[0].revents = fds[1].revents = 0;
		if (!failed && poll(fds, 2, timeout) > 0) {
			char junk[256];
			if (fds[0].revents)
				while (read(l->wake_pipe[0], junk, sizeof(junk)) > 0)
					;
			if (fds[1].revents & POLLIN) {
				unsigned char buf[1024];
				ssize_t n = read(fd, buf, sizeof(buf));
				if (n > 0) {
					SerialLinkDidRead(l, buf, n, config.baud == MIDI_BAUD);
					pthread_mutex_lock(&l->lock);
					for (ssize_t i = 0; i < n && l->rx.size() < QUEUE_SIZE; i++)
						l->rx.push_back(buf[i]);
					pthread_mutex_unlock(&l->lock);
					if (void (*notify)(void) = receive_notify)
						notify();
				} else if (n == 0 || (errno != EINTR && errno != EAGAIN))
					failed = true;
			} else if (fds[1].revents & (POLLHUP | POLLERR | POLLNVAL))
				failed = true;
		}
		if (failed) {
			// Unplugged: look for it again (retry_at still counts from the last attempt)
			release(l, true);
			fd = -1;
		}
	}
	return NULL;
}


/*
 *  Interface
 */

SerialLink *SerialLinkCreate(const char *device)
{
	SerialLink *l = new SerialLink;
	l->device = device;
	l->fd = -1;
	l->users = 0;
	l->dead = l->driver_open = l->replugged = false;
	l->quit = l->silence = l->config_changed = l->chip_active = false;
	memset(&l->config, 0, sizeof(l->config));
	l->config.baud = 9600;
	l->config.data_bits = 8;
	pthread_mutex_init(&l->fd_lock, NULL);
	pthread_mutex_init(&l->lock, NULL);
	pthread_mutex_init(&l->out_lock, NULL);
	l->monitor = MIDIMonitorCreate();
	if (pipe(l->wake_pipe) < 0) {
		delete l;
		return NULL;
	}
	for (int f : l->wake_pipe) {
		fcntl(f, F_SETFL, O_NONBLOCK);
		fcntl(f, F_SETFD, FD_CLOEXEC);
	}
	if (pthread_create(&l->thread, NULL, link_thread, l) != 0) {
		close(l->wake_pipe[0]);
		close(l->wake_pipe[1]);
		delete l;
		return NULL;
	}
	return l;
}

void SerialLinkDestroy(SerialLink *l)
{
	if (l == NULL)
		return;
	for (SerialLink *&p : SerialPortLink)
		if (p == l)
			p = NULL;
	pthread_mutex_lock(&l->lock);
	l->quit = true;
	pthread_mutex_unlock(&l->lock);
	wake(l);
	pthread_join(l->thread, NULL);
	close(l->wake_pipe[0]);
	close(l->wake_pipe[1]);
	pthread_mutex_destroy(&l->lock);
	pthread_mutex_destroy(&l->fd_lock);
	pthread_mutex_destroy(&l->out_lock);
	MIDIMonitorDestroy(l->monitor);
	delete l;
}

void SerialLinkSilence(SerialLink *l)
{
	if (l == NULL || !MIDIMonitorUsed(l->monitor))
		return;
	pthread_mutex_lock(&l->lock);
	l->silence = true;
	pthread_mutex_unlock(&l->lock);
	wake(l);
}

int SerialLinkOpen(SerialLink *l)
{
	if (l == NULL)
		return -1;
	int fd = acquire(l, true);
	if (fd >= 0)
		wake(l);		// To watch it
	return fd;
}

void SerialLinkClose(SerialLink *l)
{
	pthread_mutex_lock(&l->fd_lock);
	l->driver_open = false;
	pthread_mutex_unlock(&l->fd_lock);
	release(l);
}

bool SerialLinkClaim(SerialLink *l)
{
	pthread_mutex_lock(&l->lock);
	bool was_active = l->chip_active;
	l->chip_active = false;
	pthread_mutex_unlock(&l->lock);
	if (was_active)
		wake(l);
	pthread_mutex_lock(&l->fd_lock);
	const bool replugged = l->replugged;
	l->replugged = false;
	pthread_mutex_unlock(&l->fd_lock);
	return was_active || replugged;
}

bool SerialLinkChipActive(SerialLink *l)
{
	if (l == NULL)
		return false;
	pthread_mutex_lock(&l->lock);
	const bool active = l->chip_active;
	pthread_mutex_unlock(&l->lock);
	return active;
}

// Call with the lock held: the chip takes the port over from the driver
static void chip_claim(SerialLink *l)
{
	if (!l->chip_active) {
		l->chip_active = true;
		l->config_changed = true;
	}
}

void SerialLinkConfigure(SerialLink *l, const SerialLinkConfig &config)
{
	if (l == NULL)
		return;
	SerialLinkConfig c;
	memset(&c, 0, sizeof(c));		// Compared with memcmp, padding included
	c.enabled = config.enabled;
	c.baud = config.baud;
	c.data_bits = config.data_bits;
	c.parity = config.parity;
	c.two_stop_bits = config.two_stop_bits;

	pthread_mutex_lock(&l->lock);
	bool changed = memcmp(&c, &l->config, sizeof(c)) != 0;
	if (changed) {
		l->config = c;
		l->config_changed = true;
	}
	if (c.enabled && !l->chip_active) {
		chip_claim(l);
		changed = true;
	}
	pthread_mutex_unlock(&l->lock);
	if (changed)
		wake(l);
}

void SerialLinkSend(SerialLink *l, unsigned char byte)
{
	if (l == NULL)
		return;
	pthread_mutex_lock(&l->lock);
	chip_claim(l);
	if (l->tx.size() < QUEUE_SIZE)
		l->tx.push_back(byte);
	pthread_mutex_unlock(&l->lock);
	wake(l);
}

bool SerialLinkReceive(SerialLink *l, unsigned char *byte)
{
	if (l == NULL)
		return false;
	pthread_mutex_lock(&l->lock);
	bool got = !l->rx.empty();
	if (got) {
		*byte = l->rx.front();
		l->rx.pop_front();
	}
	pthread_mutex_unlock(&l->lock);
	return got;
}

void SerialLinkFlushReceive(SerialLink *l)
{
	if (l == NULL)
		return;
	pthread_mutex_lock(&l->lock);
	l->rx.clear();
	pthread_mutex_unlock(&l->lock);
}
