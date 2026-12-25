/*
 *  keyspan_test.cpp - Test keyspan_usb.cpp with a real Keyspan USA-28XG
 *
 *  Nothing has to be connected to it: the adapter returns what it sends. With "cable",
 *  a Mac printer cable has to connect its two ports. From BasiliskII/src/Unix:
 *
 *  clang++ -std=c++17 -I. ../../../tests/keyspan_test.cpp keyspan_usb.cpp \
 *      -framework IOKit -framework CoreFoundation -o /tmp/keyspan_test
 */

#include <sys/ioctl.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include <string>

#include "keyspan_usb.h"

static int failures = 0;

static void check(bool ok, const char *what)
{
	printf("%s: %s\n", ok ? "ok" : "FAILED", what);
	failures += !ok;
}

static double now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static void set_speed(int fd, unsigned baud)
{
	struct termios t;
	tcgetattr(fd, &t);
	cfsetspeed(&t, baud);
	tcsetattr(fd, TCSANOW, &t);
	KeyspanSettingsChanged(fd);
	usleep(20000);
}

// Send bytes and see what arrives; returns the seconds it took
static double transfer(int from, int to, size_t count, bool *same)
{
	std::string sent, got;
	for (size_t i = 0; i < count; i++)
		sent += (char)(i * 7 + i / 256);
	const double start = now();
	double last = start;
	size_t done = 0;
	while (got.size() < count && now() - last < 1) {
		if (done < count) {
			ssize_t n = write(from, sent.data() + done, count - done);
			if (n > 0)
				done += n;
		}
		struct pollfd p = {to, POLLIN, 0};
		poll(&p, 1, 5);
		char buf[1024];
		ssize_t n = read(to, buf, sizeof(buf));
		if (n > 0) {
			got.append(buf, n);
			last = now();
		}
	}
	*same = got == sent;
	if (!*same)
		printf("  sent %zu, got %zu\n", sent.size(), got.size());
	return last - start;
}

int main(int argc, char **argv)
{
	const bool cable = argc > 1 && !strcmp(argv[1], "cable");
	KeyspanLoopback = !cable;
	if (!KeyspanPresent()) {
		printf("No Keyspan USA-28XG is plugged in\n");
		return 1;
	}
	check(KeyspanOpen("keyspan:3") < 0 && KeyspanOpen("/dev/null") < 0, "other names are refused");
	int a = KeyspanOpen("keyspan:1"), b = KeyspanOpen("keyspan:2");
	check(a >= 0 && b >= 0, "both ports open");
	if (a < 0 || b < 0)
		return 1;
	check(KeyspanOpen("keyspan:1") < 0, "a port opens only once");
	const int to_a = cable ? b : a, to_b = cable ? a : b;

	bool same;
	for (unsigned baud : {31250u, 38400u, 57600u, 9600u, 31250u}) {
		set_speed(a, baud);
		set_speed(b, baud);
		const size_t count = baud / 10;		// One second
		const double t = transfer(a, to_a, count, &same);
		char what[100];
		snprintf(what, sizeof(what), "port 1, %u baud: %zu bytes in %.2f s", baud, count, t);
		check(same && t > 0.9 && t < 1.15, what);
	}
	transfer(b, to_b, 3000, &same);
	check(same, "port 2, 3000 bytes");

	double worst = 0, total = 0;
	bool all = true;
	for (int i = 0; i < 100; i++) {
		const double t = transfer(a, to_a, 3, &same);
		all &= same;
		total += t;
		worst = t > worst ? t : worst;
	}
	char what[100];
	snprintf(what, sizeof(what), "100 notes arrive after %.1f ms (at most %.1f)", total * 10, worst * 1000);
	check(all && total < 1, what);

	if (cable) {
		int lines = 0, before = 0;
		KeyspanGetLines(b, &before);
		KeyspanSetLines(a, 0, TIOCM_DTR | TIOCM_RTS);
		usleep(200000);
		KeyspanGetLines(b, &lines);
		KeyspanSetLines(a, TIOCM_DTR | TIOCM_RTS, 0);
		check((before & TIOCM_CTS) && !(lines & TIOCM_CTS), "port 2 sees port 1's handshake line");
	}

	// Everything sent before a close still goes out
	if (cable) {
		(void)!write(a, "0123456789", 10);
		int left = 0;
		while (ioctl(a, TIOCOUTQ, &left) == 0 && left > 0)
			usleep(1000);
		close(a);
		usleep(200000);
		char buf[64];
		check(read(b, buf, sizeof(buf)) == 10, "the last bytes before a close arrive");
	} else
		close(a);
	all = true;
	for (int i = 0; i < 20; i++) {
		a = KeyspanOpen("keyspan:1");
		all &= a >= 0;
		close(a);
	}
	check(all, "20 times open and close, the other port still open");
	close(b);
	for (int i = 0; i < 20; i++) {
		a = KeyspanOpen("keyspan:2");
		all &= a >= 0;
		close(a);
	}
	check(all, "20 times open and close, alone");
	KeyspanLoopback = true;
	a = KeyspanOpen("keyspan:1");
	set_speed(a, 31250);
	transfer(a, a, 500, &same);
	check(same, "works after that");
	close(a);
	usleep(300000);
	printf(failures ? "%d FAILED\n" : "All tests passed\n", failures);
	return failures != 0;
}
