// Beige Box's main program. It starts the launcher or a machine, then becomes that program.
//   beigebox                    open the launcher (or start the machine set to
//                               start automatically; hold Option to skip that)
//   beigebox --machine <folder> start the machine in that folder (its prefs file
//                               is <folder>/prefs)
//   beigebox --machine <folder> --open <Volume:Folder:Program> [--disk <image>]
//                               the same, and open a program in it. If the machine is
//                               running already, or another one that has the program's
//                               disk image, the program opens there
//   beigebox --config <prefs>   start the emulator with any prefs file
//   beigebox --settings         open the launcher
// The machine's ROM decides which emulator: Basilisk II for a 68K Mac, SheepShaver for
// a Power Mac.
// Machines live in ~/Library/Application Support/Beige Box/Machines.

#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static bool has(int argc, char **argv, const char *arg)
{
	for (int i = 1; i < argc; i++)
		if (strcmp(argv[i], arg) == 0) return true;
	return false;
}

static void become(const char *program, char **argv)
{
	argv[0] = (char *)program;
	execv(program, argv);
	perror(program);
	exit(1);
}

// The web proxy for old browsers (10.0.2.2:8765 inside the emulated Mac). It quits when
// this Mac does: Beige Box is its parent. If another Mac is already running one, this one
// fails to listen and quits, and both share it.
static void start_proxy(const char *dir, const char *prefs)
{
	FILE *f = fopen(prefs, "r");
	if (!f) return;
	bool network = false, proxy = true, proxy_seen = false, ram_seen = false;
	long ram = 0;
	char line[PATH_MAX + 64];
	while (fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\r\n")] = 0;
		if (strncmp(line, "ether slirp", 11) == 0) network = true;
		if (!proxy_seen && strncmp(line, "webproxy ", 9) == 0) {
			proxy_seen = true;
			proxy = strcmp(line + 9, "false") != 0;
		}
		if (!ram_seen && strncmp(line, "ramsize ", 8) == 0) {
			ram_seen = true;
			ram = strtol(line + 8, NULL, 10);
		}
	}
	fclose(f);
	if (!network || !proxy || fork() != 0) return;

	char program[PATH_MAX], memory[32];
	snprintf(program, sizeof(program), "%s/../Helpers/beigebox-proxy", dir);
	snprintf(memory, sizeof(memory), "%ld", ram >> 20);		// Less memory: fewer pictures in pages
	int null = open("/dev/null", O_RDWR);
	if (null >= 0) {
		dup2(null, STDIN_FILENO);
		dup2(null, STDERR_FILENO);
	}
	execl(program, program, "--port", "8765", "--memory", memory, "--watch-parent", (char *)NULL);
	_exit(1);
}

// Is it a Power Mac, going by its ROM? (The launcher's ROMInfo.isPowerPC() does the same)
static bool is_power_mac(const char *prefs)
{
	FILE *f = fopen(prefs, "r");
	if (!f) return false;
	char line[PATH_MAX + 64], rom[PATH_MAX] = "";
	while (!rom[0] && fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\r\n")] = 0;
		if (strncmp(line, "rom ", 4) == 0) snprintf(rom, sizeof(rom), "%s", line + 4);
	}
	fclose(f);
	struct stat st;
	if (stat(rom, &st) != 0) return false;
	if (st.st_size == 4 << 20) return true;
	char start[11] = "";
	if (!(f = fopen(rom, "r"))) return false;
	bool power = fread(start, sizeof(start), 1, f) == 1 && memcmp(start, "<CHRP-BOOT>", 11) == 0;	// A Mac OS ROM file
	fclose(f);
	return power;
}

static bool same_file(const char *a, const char *b)
{
	char x[PATH_MAX], y[PATH_MAX];
	return strcmp(a, b) == 0 || (realpath(a, x) && realpath(b, y) && strcmp(x, y) == 0);
}

// The path of the disk image in a line of a prefs file, or NULL
static const char *disk_line(char *line)
{
	line[strcspn(line, "\r\n")] = 0;
	if (strncmp(line, "disk ", 5) != 0) return NULL;
	return line[5] == '*' ? line + 6 : line + 5;		// Read-only
}

static bool has_disk(const char *prefs, const char *disk)
{
	FILE *f = fopen(prefs, "r");
	if (!f) return false;
	char line[PATH_MAX + 64];
	bool found = false;
	while (!found && fgets(line, sizeof(line), f)) {
		const char *d = disk_line(line);
		found = d && same_file(d, disk);
	}
	fclose(f);
	return found;
}

// The disk that the machine starts from, or at least the first one
static bool first_disk(const char *prefs, char *disk, size_t size)
{
	FILE *f = fopen(prefs, "r");
	if (!f) return false;
	char line[PATH_MAX + 64];
	const char *d = NULL;
	while (!d && fgets(line, sizeof(line), f)) d = disk_line(line);
	if (d) snprintf(disk, size, "%s", d);
	fclose(f);
	return d != NULL;
}

// Find the running machine to open a program in: the one with this prefs file, or else one
// that has the program's disk. Only one machine at a time can use a disk, so a second one
// would start without it. Returns false if there's none.
static bool find_running(const char *prefs, const char *disk, char *found, size_t size)
{
	setenv("LC_ALL", "en_US.UTF-8", 1);		// Or ps garbles names like Café
	FILE *f = popen("/bin/ps -axww -o args=", "r");
	if (!f) return false;
	char line[4 * PATH_MAX];
	const char *keys[] = {"/Contents/MacOS/BasiliskII --config ", "/Contents/MacOS/SheepShaver --config "};
	bool exact = false, other = false;
	while (fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\r\n")] = 0;
		const char *key = keys[0];
		char *p = strstr(line, key);
		if (!p) p = strstr(line, key = keys[1]);
		if (!p || exact) continue;
		p += strlen(key);
		char *more = strstr(p, "/prefs --");
		if (more) more[strlen("/prefs")] = 0;
		exact = strcmp(p, prefs) == 0;
		if (exact || (!other && disk[0] && has_disk(p, disk))) {
			other = true;
			snprintf(found, size, "%s", p);
		}
	}
	pclose(f);
	return exact || other;
}

// Ask a running machine to open a program (see listen_for_programs() in beigebox_ui.mm)
static void send_open(const char *prefs, const char *program)
{
	CFStringRef object = CFStringCreateWithFileSystemRepresentation(NULL, prefs);
	CFStringRef key = CFSTR("path"), value = CFStringCreateWithCString(NULL, program, kCFStringEncodingUTF8);
	if (!object || !value) return;
	CFDictionaryRef info = CFDictionaryCreate(NULL, (const void **)&key, (const void **)&value, 1,
		&kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(),
		CFSTR("io.github.brianpeat.beigebox.open"), object, info, true);
}

static void choose_emulator(char *path, size_t size, const char *dir, const char *prefs)
{
	snprintf(path, size, "%s/%s", dir, is_power_mac(prefs) ? "SheepShaver" : "BasiliskII");
}

int main(int argc, char **argv)
{
	char path[PATH_MAX], real[PATH_MAX];
	uint32_t size = sizeof(path);
	if (_NSGetExecutablePath(path, &size) != 0 || !realpath(path, real)) return 1;
	const char *dir = dirname(real);
	char emulator[PATH_MAX], launcher[PATH_MAX];
	snprintf(launcher, sizeof(launcher), "%s/../Resources/Beige Box Launcher.app", dir);

	if (has(argc, argv, "--config")) {
		const char *prefs = "";
		for (int i = 1; i < argc - 1; i++)
			if (strcmp(argv[i], "--config") == 0) prefs = argv[i + 1];
		choose_emulator(emulator, sizeof(emulator), dir, prefs);
		become(emulator, argv);
	}

	if (argc >= 3 && strcmp(argv[1], "--machine") == 0 && argv[2][0]) {
		char prefs[PATH_MAX];
		snprintf(prefs, sizeof(prefs), "%s/prefs", argv[2]);
		if (argc >= 5 && strcmp(argv[3], "--open") == 0) {
			char disk[PATH_MAX] = "", running[PATH_MAX];
			if (argc >= 7 && strcmp(argv[5], "--disk") == 0) snprintf(disk, sizeof(disk), "%s", argv[6]);
			else first_disk(prefs, disk, sizeof(disk));
			if (find_running(prefs, disk, running, sizeof(running))) {
				send_open(running, argv[4]);
				return 0;
			}
			setenv("BEIGEBOX_OPEN", argv[4], 1);
			argv[3] = NULL;
		}
		start_proxy(dir, prefs);
		argv[1] = "--config";
		argv[2] = prefs;
		choose_emulator(emulator, sizeof(emulator), dir, prefs);
		become(emulator, argv);
	}

	char *open_args[] = {"open", launcher, NULL, NULL, NULL};
	if (!has(argc, argv, "--settings")) {
		open_args[2] = "--args";
		open_args[3] = "--auto";
	}
	become("/usr/bin/open", open_args);
}
