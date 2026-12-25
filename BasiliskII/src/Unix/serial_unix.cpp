/*
 *  serial_unix.cpp - Serial device driver, Unix specific stuff
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#include "sysdeps.h"

#include <sys/ioctl.h>

#ifdef HAVE_SYS_FILIO_H
#include <sys/filio.h>
#endif

#include <sys/stat.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <semaphore.h>
#include <termios.h>
#include <errno.h>
#include <time.h>

#include <string>

#ifdef __linux__
#include <linux/lp.h>
#include <linux/major.h>
#include <linux/kdev_t.h>
#endif

#include "cpu_emulation.h"
#include "main.h"
#include "macos_util.h"
#include "prefs.h"
#include "serial.h"
#include "serial_defs.h"
#include "serial_link.h"
#include "midi_monitor.h"
#include "scc.h"

extern "C" {
#include "sshpty.h"
}

#ifdef HAVE_FRAMEWORK_COREMIDI
#include "midi_coremidi.h"
#endif


#define DEBUG 0
#include "debug.h"

#define MONITOR 0


// IRIX missing or unsupported defines
#ifdef sgi
#ifndef CRTSCTS
#define CRTSCTS CNEW_RTSCTS
#endif
#ifndef B230400
#define B230400 B115200
#endif
#endif


// Missing functions
#ifndef HAVE_CFMAKERAW
static int cfmakeraw(struct termios *termios_p)
{
	termios_p->c_iflag &= ~(IGNBRK|BRKINT|PARMRK|ISTRIP|INLCR|IGNCR|ICRNL|IXON);
	termios_p->c_oflag &= ~OPOST;
	termios_p->c_lflag &= ~(ECHO|ECHONL|ICANON|ISIG|IEXTEN);
	termios_p->c_cflag &= ~(CSIZE|PARENB);
	termios_p->c_cflag |= CS8;
	return 0;
}
#endif


// Driver private variables
class XSERDPort : public SERDPort {
public:
	XSERDPort(const char *dev, int port_index, const char *port_label) : index(port_index), label(port_label)
	{
		fd = -1;
		wake_pipe[0] = wake_pipe[1] = -1;
		pid = 0;
		opened = primed = false;
		input_thread_active = output_thread_active = false;
		keep_requests = false;
		read_so_far = write_so_far = 0;
		retry_at = 0;
		midi_bridge = NULL;
		link = NULL;
		baud = 9600;
		memset(&mode, 0, sizeof(mode));
		Set_pthread_attr(&thread_attr, 2);
		set_device(dev);
	}

	virtual ~XSERDPort()
	{
		close();
		free_device();
	}

	virtual int16 open(uint16 config);
	virtual int16 prime_in(uint32 pb, uint32 dce);
	virtual int16 prime_out(uint32 pb, uint32 dce);
	virtual int16 control(uint32 pb, uint32 dce, uint16 code);
	virtual int16 status(uint32 pb, uint32 dce, uint16 code);
	virtual int16 close(void);

	void change_device(const char *dev);
	const char *device(void) const { return device_name; }

private:
	void set_device(const char *dev);
	void free_device(void);
	bool connect(bool keep_settings);
	void disconnect(void);
	bool start_workers(void);
	void stop_workers(bool keep);
	void retry(void);
	bool open_pty(void);
	bool configure(uint16 config);
	void set_handshake(uint32 s, bool with_dtr);
	void apply_mode(void) { if (protocol == serial && fd >= 0) SerialLinkApply(fd, &mode, baud); }
	void claim(void);
	void close_device(void);
	void wake_workers(void);
	void drain_wake_pipe(void);
	bool wait_for_io(short events);
	static void *input_func(void *arg);
	static void *output_func(void *arg);

	const int index;					// 0 = modem, 1 = printer
	const char *const label;
	std::string device_store;
	const char *device_name;			// Device name, NULL = off
	enum {serial, parallel, pty, midi}
		protocol;						// Type of device
	int fd;								// FD of device. -1 while the port is open: the device was changed
										// to one that isn't there, so nothing comes in and output is lost
	bool opened;						// The Mac has the port open
	bool primed;						// and has used the driver to read or write
	double retry_at;					// Time to look for the missing device again
	int wake_pipe[2];					// Self-pipe to wake blocked I/O workers
	pid_t pid;							// PID of child process

	volatile bool io_killed;			// Flag: KillIO called, I/O threads must not call deferred tasks
	volatile bool quitting;				// Flag: Quit threads
	bool keep_requests;					// Flag: they are replaced, and the new ones go on with the requests
	int32 read_so_far, write_so_far;	// Bytes of such a request that are done

	pthread_attr_t thread_attr;			// Input/output thread attributes

	bool input_thread_active;			// Flag: Input thread installed
	volatile bool input_thread_cancel;	// Flag: Cancel input thread
	pthread_t input_thread;				// Data input thread
	sem_t input_signal;					// Signal for input thread: execute command
	uint32 input_pb;					// Command parameter for input thread

	bool output_thread_active;			// Flag: Output thread installed
	volatile bool output_thread_cancel;	// Flag: Cancel output thread
	pthread_t output_thread;			// Data output thread
	sem_t output_signal;				// Signal for output thread: execute command
	uint32 output_pb;					// Command parameter for output thread

	struct termios mode;				// Terminal configuration, except the speed
	unsigned baud;						// Speed
	SerialLink *link;					// Real serial device (protocol == serial)

#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridge *midi_bridge;			// CoreMIDI virtual ports (protocol == midi)
#else
	void *midi_bridge;
#endif
};


/*
 *  Initialization
 */

void SerialInit(void)
{
	// Read serial preferences and create structs for both ports
	the_serd_port[0] = new XSERDPort(PrefsFindString("seriala"), 0, "Modem Port");
	the_serd_port[1] = new XSERDPort(PrefsFindString("serialb"), 1, "Printer Port");
}


/*
 *  Deinitialization
 */

void SerialExit(void)
{
	delete (XSERDPort *)the_serd_port[0];
	delete (XSERDPort *)the_serd_port[1];
}


/*
 *  Connect a port to something else, also while a Mac program has it open.
 *  Call this on the emulation thread, but not from within a driver call.
 */

void SerialSetDevice(int port, const char *dev)
{
	((XSERDPort *)the_serd_port[port])->change_device(dev);
}

const char *SerialDevice(int port)
{
	return the_serd_port[port] ? ((XSERDPort *)the_serd_port[port])->device() : NULL;
}

void XSERDPort::set_device(const char *dev)
{
	device_store = dev ? dev : "";
	device_name = dev ? device_store.c_str() : NULL;
	protocol = serial;

	// "midi" or "midi:<name>" bridges the port to CoreMIDI virtual ports
	if (dev && (!strcmp(dev, "midi") || !strncmp(dev, "midi:", 5))) {
		protocol = midi;
#ifdef HAVE_FRAMEWORK_COREMIDI
		char name[128];
		if (dev[4] == ':' && dev[5])
			snprintf(name, sizeof(name), "%s", dev + 5);
		else
			snprintf(name, sizeof(name), "Midi Mac %s", label);
		midi_bridge = MIDIBridgeCreate(name);
		MIDIPortBridge[index] = midi_bridge;
#else
		printf("WARNING: MIDI serial ports are not supported in this build\n");
#endif
	} else if (dev && *dev && dev[0] != '|') {
		link = SerialLinkCreate(dev);
		SerialPortLink[index] = link;
	}
}

void XSERDPort::free_device(void)
{
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeDestroy(midi_bridge);
#endif
	midi_bridge = NULL;
	SerialLinkDestroy(link);
	link = NULL;
}

void XSERDPort::change_device(const char *dev)
{
	if (dev ? device_name && !strcmp(dev, device_name) : !device_name)
		return;
	const bool had_link = link != NULL, chip = SerialLinkChipActive(link);
	if (opened) {
		stop_workers(true);
		disconnect();
	}

	// Nothing else will end the notes that are on
#ifdef HAVE_FRAMEWORK_COREMIDI
	MIDIBridgeSilence(midi_bridge);
#endif
	SerialLinkSilence(link);
	free_device();

	set_device(dev);
	if (opened) {
		connect(true);
		start_workers();
	}
	SCCPortChanged(index);
	// Input goes to whichever used the port last
	if (opened && (had_link ? !chip : primed))
		claim();
}


/*
 *  Turn off all MIDI notes. Doesn't need the old Mac, so it works after a crash, too.
 */

void MIDIPanic(void)
{
	for (int i = 0; i < 2; i++) {
#ifdef HAVE_FRAMEWORK_COREMIDI
		MIDIBridgeSilence(MIDIPortBridge[i]);
#endif
		SerialLinkSilence(SerialPortLink[i]);
	}
}


/*
 *  Open serial port
 */

int16 XSERDPort::open(uint16 config)
{
	// Don't open NULL name devices
	if (device_name == NULL)
		return openErr;

	memset(&mode, 0, sizeof(mode));
	mode.c_cflag = HUPCL;
	read_so_far = write_so_far = 0;
	primed = false;
	if (!connect(false))
		return openErr;
	if (link)
		SerialLinkClaim(link);
	configure(config);
	if (!start_workers()) {
		disconnect();
		return openErr;
	}
	opened = true;
	return noErr;
}


/*
 *  Open the device, according to the syntax of the path, with the settings that
 *  the Mac has made or with default ones
 */

bool XSERDPort::connect(bool keep_settings)
{
	if (device_name == NULL)
		return false;
	if (device_name[0] == '|') {
		// Open a process via ptys
		if (!open_pty())
			goto open_error;
	}
	else if (protocol == midi) {
#ifdef HAVE_FRAMEWORK_COREMIDI
		// Talk to CoreMIDI virtual ports through a socket
		fd = MIDIBridgeAttach(midi_bridge);
#endif
		if (fd < 0)
			return false;
	}
	else {
		// Device special file
		fd = SerialLinkOpen(link);
		if (fd < 0)
			return false;

#if defined(__linux__)
		// Parallel port?
		struct stat st;
		if (fstat(fd, &st) == 0)
			if (S_ISCHR(st.st_mode))
				protocol = ((MAJOR(st.st_rdev) == LP_MAJOR) ? parallel : serial);
#elif defined(__FreeBSD__) || defined(__NetBSD__)
		// Parallel port?
		struct stat st;
		if (fstat(fd, &st) == 0)
			if (S_ISCHR(st.st_mode))
				protocol = (((st.st_rdev >> 16) == 16) ? parallel : serial);
#endif
	}

	// Configure port for raw mode
	if (protocol == serial || protocol == pty) {
		const struct termios old = mode;
		if (tcgetattr(fd, &mode) < 0) {
			mode = old;
			goto open_error;
		}
		cfmakeraw(&mode);
		mode.c_cflag |= HUPCL | CLOCAL | CREAD;
		mode.c_cc[VMIN] = 1;
		mode.c_cc[VTIME] = 0;
		if (keep_settings && protocol == serial) {
			const tcflag_t c = CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS | HUPCL;
			mode.c_cflag = (mode.c_cflag & ~c) | (old.c_cflag & c);
			mode.c_iflag = (mode.c_iflag & ~INPCK) | (old.c_iflag & INPCK);
			apply_mode();
		} else
			tcsetattr(fd, TCSANOW, &mode);	// Not TCSAFLUSH: it waits for a device that is off
		tcflush(fd, TCIFLUSH);
	}

	// Use non-blocking I/O with poll() so KillIO/close() can wake blocked workers
	{
		int flags = fcntl(fd, F_GETFL, 0);
		if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0)
			goto open_error;
	}
	return true;

open_error:
	disconnect();
	return false;
}

void XSERDPort::disconnect(void)
{
	close_device();
#ifdef HAVE_FRAMEWORK_COREMIDI
	if (protocol == midi)
		MIDIBridgeDetach(midi_bridge);
#endif

	// Wait for the subprocess to exit
	if (pid > 0)
		waitpid(pid, NULL, 0);
	pid = 0;
}


/*
 *  Start and stop the input/output threads
 */

bool XSERDPort::start_workers(void)
{
	io_killed = false;
	quitting = false;
	if (pipe(wake_pipe) < 0) {
		wake_pipe[0] = wake_pipe[1] = -1;
		return false;
	}
	for (int i = 0; i < 2; i++) {
		int flags = fcntl(wake_pipe[i], F_GETFL, 0);
		if (flags >= 0)
			fcntl(wake_pipe[i], F_SETFL, flags | O_NONBLOCK);
		fcntl(wake_pipe[i], F_SETFD, FD_CLOEXEC);
	}

	input_thread_cancel = false;
	output_thread_cancel = false;
	if (sem_init(&input_signal, 0, 0) == 0) {
		input_thread_active = (pthread_create(&input_thread, &thread_attr, input_func, this) == 0);
		if (!input_thread_active)
			sem_destroy(&input_signal);
	}
	if (sem_init(&output_signal, 0, 0) == 0) {
		output_thread_active = (pthread_create(&output_thread, &thread_attr, output_func, this) == 0);
		if (!output_thread_active)
			sem_destroy(&output_signal);
	}
	if (!input_thread_active || !output_thread_active) {
		stop_workers(false);
		return false;
	}

	// Go on with what the previous threads didn't finish
	if (keep_requests) {
		keep_requests = false;
		if (read_pending && !read_done)
			sem_post(&input_signal);
		if (write_pending && !write_done)
			sem_post(&output_signal);
	}
	return true;
}

void XSERDPort::stop_workers(bool keep)
{
	keep_requests = keep;
	if (input_thread_active || output_thread_active) {
		quitting = true;
		wake_workers();
	}
	if (input_thread_active) {
		sem_post(&input_signal);
		pthread_join(input_thread, NULL);
		input_thread_active = false;
		sem_destroy(&input_signal);
	}
	if (output_thread_active) {
		sem_post(&output_signal);
		pthread_join(output_thread, NULL);
		output_thread_active = false;
		sem_destroy(&output_signal);
	}
	for (int i = 0; i < 2; i++) {
		if (wake_pipe[i] >= 0) {
			::close(wake_pipe[i]);
			wake_pipe[i] = -1;
		}
	}
}


/*
 *  The port was changed to a device that wasn't there: is it now?
 */

void XSERDPort::retry(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	const double t = ts.tv_sec + ts.tv_nsec * 1e-9;
	if (t < retry_at)
		return;
	retry_at = t + 1;
	stop_workers(true);
	connect(true);
	start_workers();
}


/*
 *  Read data from port
 */

int16 XSERDPort::prime_in(uint32 pb, uint32 dce)
{
	// Send input command to input_thread
	claim();
	primed = true;
	read_so_far = 0;
	read_done = false;
	read_pending = true;
	input_pb = pb;
	WriteMacInt32(input_dt + serdtDCE, dce);
	sem_post(&input_signal);
	return 1;	// Command in progress
}


/*
 *  Write data to port
 */

int16 XSERDPort::prime_out(uint32 pb, uint32 dce)
{
	// Send output command to output_thread
	claim();
	primed = true;
	write_so_far = 0;
	write_done = false;
	write_pending = true;
	output_pb = pb;
	WriteMacInt32(output_dt + serdtDCE, dce);
	sem_post(&output_signal);
	return 1;	// Command in progress
}


/*
 *	Control calls
 */

int16 XSERDPort::control(uint32 pb, uint32 dce, uint16 code)
{
	switch (code) {
		case 1:			// KillIO
			io_killed = true;
			if (protocol == serial)
				tcflush(fd, TCIOFLUSH);
			wake_workers();
			while (read_pending || write_pending) {
				if (read_pending && read_done) {
					WriteMacInt16(input_pb + ioResult, uint16(abortErr));
					WriteMacInt32(input_pb + ioActCount, 0);
					read_pending = read_done = false;
				}
				if (write_pending && write_done) {
					WriteMacInt16(output_pb + ioResult, uint16(abortErr));
					WriteMacInt32(output_pb + ioActCount, 0);
					write_pending = write_done = false;
				}
				if (read_pending || write_pending)
					usleep(10000);
			}
			drain_wake_pipe();
			io_killed = false;
			return noErr;

		// Line settings are kept for a serial device, even if the port isn't one now
		case kSERDConfiguration:
			if (configure(ReadMacInt16(pb + csParam)))
				return noErr;
			else
				return paramErr;

		case kSERDInputBuffer:
			return noErr;	// Not supported under Unix

		case kSERDSerHShake:
			set_handshake(pb + csParam, false);
			return noErr;

		case kSERDSetBreak:
			if (protocol == serial)
				tcsendbreak(fd, 0);
			return noErr;

		case kSERDClearBreak:
			return noErr;

		case kSERDBaudRate: {
			uint16 rate = ReadMacInt16(pb + csParam);
			if (rate < 50)
				rate = 50;
			WriteMacInt16(pb + csParam, rate);
			baud = SerialLinkNearestBaud(rate);
			apply_mode();
			return noErr;
		}

		case kSERDClockMIDI:	// The interface supplies the clock for MIDI's speed
			baud = 31250;
			apply_mode();
			return noErr;

		case kSERDHandshake:
		case kSERDHandshakeRS232:
			set_handshake(pb + csParam, true);
			return noErr;

		case kSERDMiscOptions:
			if (ReadMacInt8(pb + csParam) & kOptionPreserveDTR)
				mode.c_cflag &= ~HUPCL;
			else
				mode.c_cflag |= HUPCL;
			apply_mode();
			return noErr;

		case kSERDAssertDTR: {
			if (protocol != serial)
				return noErr;
			unsigned int status = TIOCM_DTR;
			ioctl(fd, TIOCMBIS, &status);
			return noErr;
		}

		case kSERDNegateDTR: {
			if (protocol != serial)
				return noErr;
			unsigned int status = TIOCM_DTR;
			ioctl(fd, TIOCMBIC, &status);
			return noErr;
		}

		case kSERDSetPEChar:
		case kSERDSetPEAltChar:
			return noErr;	// Not supported under Unix

		case kSERDResetChannel:
			if (protocol == serial)
				tcflush(fd, TCIOFLUSH);
			return noErr;

		case kSERDAssertRTS: {
			if (protocol != serial)
				return noErr;
			unsigned int status = TIOCM_RTS;
			ioctl(fd, TIOCMBIS, &status);
			return noErr;
		}

		case kSERDNegateRTS: {
			if (protocol != serial)
				return noErr;
			unsigned int status = TIOCM_RTS;
			ioctl(fd, TIOCMBIC, &status);
			return noErr;
		}

		case kSERD115KBaud:
			baud = 115200;
			apply_mode();
			return noErr;

		case kSERD230KBaud:
		case kSERDSetHighSpeed:
			baud = 230400;
			apply_mode();
			return noErr;

		default:
			printf("WARNING: SerialControl(): unimplemented control code %d\n", code);
			return controlErr;
	}
}


/*
 *	Status calls
 */

int16 XSERDPort::status(uint32 pb, uint32 dce, uint16 code)
{
	switch (code) {
		case kSERDInputCount: {
			claim();
			int num = 0;
			ioctl(fd, FIONREAD, &num);
			WriteMacInt32(pb + csParam, num);
			return noErr;
		}

		case kSERDStatus: {
			uint32 p = pb + csParam;
			WriteMacInt8(p + staCumErrs, cum_errors);
			cum_errors = 0;
			WriteMacInt8(p + staXOffSent, 0);
			WriteMacInt8(p + staXOffHold, 0);
			WriteMacInt8(p + staRdPend, read_pending);
			WriteMacInt8(p + staWrPend, write_pending);
			if (protocol != serial || fd < 0) {
				WriteMacInt8(p + staCtsHold, 0);
				WriteMacInt8(p + staDsrHold, 0);
				WriteMacInt8(p + staModemStatus, dsrEvent | dcdEvent | ctsEvent);
			} else {
				unsigned int status;
				ioctl(fd, TIOCMGET, &status);
				WriteMacInt8(p + staCtsHold, status & TIOCM_CTS ? 0 : 1);
				WriteMacInt8(p + staDsrHold, status & TIOCM_DTR ? 0 : 1);
				WriteMacInt8(p + staModemStatus,
					(status & TIOCM_DSR ? dsrEvent : 0)
					| (status & TIOCM_RI ? riEvent : 0)
					| (status & TIOCM_CD ? dcdEvent : 0)
					| (status & TIOCM_CTS ? ctsEvent : 0));
			}
			return noErr;
		}

		default:
			printf("WARNING: SerialStatus(): unimplemented status code %d\n", code);
			return statusErr;
	}
}


/*
 *	Close serial port
 */

int16 XSERDPort::close()
{
	stop_workers(false);
	disconnect();
	opened = false;
	return noErr;
}


/*
 *  Close the device
 */

void XSERDPort::close_device(void)
{
	if (fd < 0)
		return;
	if (link)
		SerialLinkClose(link);
	else
		::close(fd);
	fd = -1;
}


/*
 *  The driver uses the port: take it back if a program has used the serial chip
 */

void XSERDPort::claim(void)
{
	if (link && opened && fd < 0)
		retry();
	if (link && SerialLinkClaim(link))
		apply_mode();
}


/*
 * Open a process via ptys
 */

bool XSERDPort::open_pty(void)
{
	// Talk to a process via a pty
	char slave[128];
	int slavefd;

	protocol = pty;
	if (!pty_allocate(&fd, &slavefd, slave, sizeof(slave)))
		return false;
		
	fflush(stdout);
	fflush(stderr);
	switch (pid = fork()) {
	case -1:				// error
		return false;
		break;
	case 0:					// child
		::close(fd);

		/* Make the pseudo tty our controlling tty. */
		pty_make_controlling_tty(&slavefd, slave);

		::close(0); dup(slavefd); // Use the slave fd for stdin,
		::close(1); dup(slavefd); // stdout,
		::close(2); dup(slavefd); // and stderr.

		// <should we be more paranoid about closing unused fds?>
		// <should we drop privileges if running setuid?>

		// Let the shell do the dirty work
		execlp("/bin/sh", "/bin/sh", "-c", ++device_name, (char *)NULL);

		// exec failed!
		printf("serial_open:  could not exec %s: %s\n",
			   "/bin/sh", strerror(errno));
		exit(1);
		break;
	default:				// parent
		// Pid was stored above
		break;
	}

	return true;
}


/*
 *  Configure serial port with MacOS config word
 */

bool XSERDPort::configure(uint16 config)
{
	D(bug(" configure %04x\n", config));
	claim();

	// Set number of stop bits
	switch (config & 0xc000) {
		case stop10:
			mode.c_cflag &= ~CSTOPB;
			break;
		case stop20:
			mode.c_cflag |= CSTOPB;
			break;
		default:
			return protocol != serial;
	}

	// Set parity mode
	switch (config & 0x3000) {
		case noParity:
			mode.c_iflag &= ~INPCK;
			mode.c_cflag &= ~PARENB;
			break;
		case oddParity:
			mode.c_iflag |= INPCK;
			mode.c_cflag |= PARENB;
			mode.c_cflag |= PARODD;
			break;
		case evenParity:
			mode.c_iflag |= INPCK;
			mode.c_cflag |= PARENB;
			mode.c_cflag &= ~PARODD;
			break;
		default:
			return protocol != serial;
	}

	// Set number of data bits
	switch (config & 0x0c00) {
		case data5:
			mode.c_cflag = (mode.c_cflag & ~CSIZE) | CS5;
			break;
		case data6:
			mode.c_cflag = (mode.c_cflag & ~CSIZE) | CS6;
			break;
		case data7:
			mode.c_cflag = (mode.c_cflag & ~CSIZE) | CS7;
			break;
		case data8:
			mode.c_cflag = (mode.c_cflag & ~CSIZE) | CS8;
			break;
	}

	// Set baud rate: the config word holds the value for the serial chip's rate generator
	baud = SerialLinkNearestBaud(114750 / ((config & 0x03ff) + 2));
	apply_mode();
	return true;
}


/*
 *  Set serial handshaking
 */

void XSERDPort::set_handshake(uint32 s, bool with_dtr)
{
	D(bug(" set_handshake %02x %02x %02x %02x %02x %02x %02x %02x\n",
		ReadMacInt8(s + 0), ReadMacInt8(s + 1), ReadMacInt8(s + 2), ReadMacInt8(s + 3),
		ReadMacInt8(s + 4), ReadMacInt8(s + 5), ReadMacInt8(s + 6), ReadMacInt8(s + 7)));
	if (with_dtr) {
		if (ReadMacInt8(s + shkFCTS) || ReadMacInt8(s + shkFDTR))
			mode.c_cflag |= CRTSCTS;
		else
			mode.c_cflag &= ~CRTSCTS;
	} else {
		if (ReadMacInt8(s + shkFCTS))
			mode.c_cflag |= CRTSCTS;
		else
			mode.c_cflag &= ~CRTSCTS;
	}

	D(bug(" %sware flow control\n", mode.c_cflag & CRTSCTS ? "hard" : "soft"));
	apply_mode();
}


/*
 *  Wakeup pipe helpers for interruptible blocking I/O
 */

void XSERDPort::wake_workers(void)
{
	if (wake_pipe[1] >= 0) {
		char b = 1;
		ssize_t r;
		do {
			r = write(wake_pipe[1], &b, 1);
		} while (r < 0 && errno == EINTR);
	}
}

void XSERDPort::drain_wake_pipe(void)
{
	if (wake_pipe[0] >= 0) {
		char buf[16];
		while (read(wake_pipe[0], buf, sizeof(buf)) > 0)
			;
	}
}

bool XSERDPort::wait_for_io(short events)
{
	while (!io_killed && !quitting) {
		struct pollfd fds[2];
		fds[0].fd = fd;
		fds[0].events = events;
		fds[0].revents = 0;
		fds[1].fd = wake_pipe[0];
		fds[1].events = POLLIN;
		fds[1].revents = 0;

		int res = poll(fds, 2, -1);
		if (res < 0) {
			if (errno == EINTR)
				continue;
			return false;
		}
		if (fds[1].revents & (POLLIN | POLLERR | POLLHUP | POLLNVAL))
			return false;
		if (fds[0].revents & (events | POLLERR | POLLHUP | POLLNVAL))
			return true;
	}
	return false;
}


/*
 *  Data input thread
 */

void *XSERDPort::input_func(void *arg)
{
	XSERDPort *s = (XSERDPort *)arg;
	while (!s->input_thread_cancel) {

		// Wait for commands
		while (sem_wait(&s->input_signal) < 0 && errno == EINTR)
			;
		if (s->quitting)
			break;

		// Execute command
		void *buf = Mac2HostAddr(ReadMacInt32(s->input_pb + ioBuffer));
		uint32 length = ReadMacInt32(s->input_pb + ioReqCount);
		D(bug("input_func waiting for %ld bytes of data...\n", length));
		int32 actual = 0, total = s->read_so_far;
		if ((int32)length > total) {
			for (;;) {
				if (s->io_killed || s->quitting)
					break;
				if (s->fd < 0) {		// Nothing is connected
					s->wait_for_io(0);
					continue;
				}
				actual = (int32)read(s->fd, (uint8 *)buf + total, length - total);
				if (actual < 0 && errno == EINTR)
					continue;
				if (actual < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
					actual = 0;
					if (!s->wait_for_io(POLLIN))
						break;
					continue;
				}
				if (actual <= 0)
					break;
				if (s->link)
					SerialLinkDidRead(s->link, (uint8 *)buf + total, actual, s->baud == 31250);
				total += actual;
				// As on a real Mac, a read from a device completes when it has everything
				if (s->protocol != serial || total >= (int32)length)
					break;
			}
		}
		if (actual >= 0)
			actual = total;
		D(bug(" %ld bytes received\n", actual));

		if (s->quitting) {
			s->read_so_far = total;
			if (!s->keep_requests)
				s->read_pending = s->read_done = false;
			break;
		}

#if MONITOR
		bug("Receiving serial data:\n");
		uint8 *adr = (uint8 *)buf;
		for (int i=0; i<actual; i++) {
			bug("%02x ", adr[i]);
		}
		bug("\n");
#endif

		// KillIO called? Then simply return
		if (s->io_killed) {

			WriteMacInt16(s->input_pb + ioResult, uint16(abortErr));
			WriteMacInt32(s->input_pb + ioActCount, total);
			s->read_pending = s->read_done = false;

		} else {

			// Set error code
			if (actual >= 0) {
				WriteMacInt32(s->input_pb + ioActCount, actual);
				WriteMacInt32(s->input_dt + serdtResult, noErr);
			} else {
				WriteMacInt32(s->input_pb + ioActCount, 0);
				WriteMacInt32(s->input_dt + serdtResult, uint16(readErr));
			}

			// Trigger serial interrupt
			D(bug(" triggering serial interrupt\n"));
			s->read_done = true;
			SetInterruptFlag(INTFLAG_SERIAL);
			TriggerInterrupt();
		}
	}
	return NULL;
}


/*
 *  Data output thread
 */

void *XSERDPort::output_func(void *arg)
{
	XSERDPort *s = (XSERDPort *)arg;
	while (!s->output_thread_cancel) {

		// Wait for commands
		while (sem_wait(&s->output_signal) < 0 && errno == EINTR)
			;
		if (s->quitting)
			break;

		// Execute command
		void *buf = Mac2HostAddr(ReadMacInt32(s->output_pb + ioBuffer));
		uint32 length = ReadMacInt32(s->output_pb + ioReqCount);
		D(bug("output_func transmitting %ld bytes of data...\n", length));

#if MONITOR
		bug("Sending serial data:\n");
		uint8 *adr = (uint8 *)buf;
		for (int i=0; i<length; i++) {
			bug("%02x ", adr[i]);
		}
		bug("\n");
#endif

		int32 total = s->write_so_far;
		uint8 *ptr = (uint8 *)buf + total;
		uint32 remaining = length - total;
		int32 actual = 0;
		while (remaining > 0) {
			if (s->io_killed || s->quitting)
				break;
			if (s->fd < 0) {			// Nothing is connected
				total += remaining;
				break;
			}
			actual = (int32)(s->link ? SerialLinkWrite(s->link, s->fd, ptr, remaining, s->baud == 31250)
				: write(s->fd, ptr, remaining));
			if (actual < 0) {
				if (errno == EINTR)
					continue;
				if (errno == EAGAIN || errno == EWOULDBLOCK) {
					if (!s->wait_for_io(POLLOUT))
						break;
					continue;
				}
				break;
			}
			if (actual == 0)
				break;
			ptr += actual;
			remaining -= actual;
			total += actual;
		}
		if (actual >= 0)
			actual = total;
		D(bug(" %ld bytes transmitted\n", actual));

		if (s->quitting) {
			s->write_so_far = total;
			if (!s->keep_requests)
				s->write_pending = s->write_done = false;
			break;
		}

		// KillIO called? Then simply return
		if (s->io_killed) {

			WriteMacInt16(s->output_pb + ioResult, uint16(abortErr));
			WriteMacInt32(s->output_pb + ioActCount, 0);
			s->write_pending = s->write_done = false;

		} else {

			// Set error code
			if (actual >= 0) {
				WriteMacInt32(s->output_pb + ioActCount, actual);
				WriteMacInt32(s->output_dt + serdtResult, noErr);
			} else {
				WriteMacInt32(s->output_pb + ioActCount, 0);
				WriteMacInt32(s->output_dt + serdtResult, uint16(writErr));
			}
	
			// Trigger serial interrupt
			D(bug(" triggering serial interrupt\n"));
			s->write_done = true;
			SetInterruptFlag(INTFLAG_SERIAL);
			TriggerInterrupt();
		}
	}
	return NULL;
}
