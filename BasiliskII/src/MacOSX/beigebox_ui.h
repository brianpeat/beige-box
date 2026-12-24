/*
 *  beigebox_ui.h - Beige Box's macOS integration: menus, title bar buttons,
 *                 drag and drop, disk image mounting, shared folder watching
 */

#ifndef BEIGEBOX_UI_H
#define BEIGEBOX_UI_H

#include <string>

// Set up menus and the shared folder watcher (after the emulator is initialized)
extern void BeigeBoxInstallMenu(const char *prefs_path);

// A new emulator window was created (NSWindow *); adds the title bar buttons
extern void BeigeBoxWindowCreated(void *nswindow);

// A file or folder was dropped on the emulator window
extern void BeigeBoxHandleDrop(const char *path);

// Coherence mode: make the window see-through (or normal again), let clicks through it
extern void BeigeBoxSetCoherenceWindow(bool on);
extern void BeigeBoxKeepSeeThrough(void);
extern void BeigeBoxSetClickThrough(bool on);
extern void BeigeBoxBeep(void);
extern void BeigeBoxBringForward(void);		// Beige Box and its window, to type in

// Show or remove the old Mac's drives on the host's desktop (see drive_icons.h)
extern void BeigeBoxUpdateDriveIcons(bool show);

// Open a disk image in the disk browser; copy a file or folder into the shared folder
extern void BeigeBoxBrowseDisk(const char *path);
extern void BeigeBoxCopyToShared(const char *path);

// The sound output chosen for all machines, in the launcher's preferences (empty = the host's own choice)
extern std::string BeigeBoxSoundOutput(void);

// In video_sdl2.cpp
extern void VideoToggleCoherence(void);
extern bool VideoCoherenceWanted(void);
extern void BeigeBoxMenusTick(bool coherence);		// The old program's menus in the host's menu bar
extern bool BeigeBoxMenusShown(void);
extern void BeigeBoxMIDITick(bool coherence);		// MIDI lights and the Panic button
extern void BeigeBoxLookTick(bool coherence);		// Should the old Mac's windows look like OS X?

#endif
