// Beige Box's main program. It starts the launcher or a machine, then becomes that program.
//   beigebox                    open the launcher (or start the machine set to
//                               start automatically; hold Option to skip that)
//   beigebox --machine <folder> start the machine in that folder (its prefs file
//                               is <folder>/prefs)
//   beigebox --config <prefs>   start Basilisk II with any prefs file
//   beigebox --settings         open the launcher
// Machines live in ~/Library/Application Support/Beige Box/Machines.

#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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
	snprintf(program, sizeof(program), "%s/beigebox-proxy", dir);
	snprintf(memory, sizeof(memory), "%ld", ram >> 20);		// Less memory: fewer pictures in pages
	int null = open("/dev/null", O_RDWR);
	if (null >= 0) {
		dup2(null, STDIN_FILENO);
		dup2(null, STDERR_FILENO);
	}
	execl(program, program, "--port", "8765", "--memory", memory, "--watch-parent", (char *)NULL);
	_exit(1);
}

int main(int argc, char **argv)
{
	char path[PATH_MAX], real[PATH_MAX];
	uint32_t size = sizeof(path);
	if (_NSGetExecutablePath(path, &size) != 0 || !realpath(path, real)) return 1;
	const char *dir = dirname(real);
	char emulator[PATH_MAX], launcher[PATH_MAX];
	snprintf(emulator, sizeof(emulator), "%s/BasiliskII", dir);
	snprintf(launcher, sizeof(launcher), "%s/../Resources/Beige Box Launcher.app", dir);

	if (has(argc, argv, "--config")) become(emulator, argv);

	if (argc >= 3 && strcmp(argv[1], "--machine") == 0 && argv[2][0]) {
		char prefs[PATH_MAX];
		snprintf(prefs, sizeof(prefs), "%s/prefs", argv[2]);
		start_proxy(dir, prefs);
		argv[1] = "--config";
		argv[2] = prefs;
		become(emulator, argv);
	}

	char *open_args[] = {"open", launcher, NULL, NULL, NULL};
	if (!has(argc, argv, "--settings")) {
		open_args[2] = "--args";
		open_args[3] = "--auto";
	}
	become("/usr/bin/open", open_args);
}
