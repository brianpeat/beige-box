/*
 *  beigebox_ui.h - Beige Box's macOS integration: menus, title bar buttons,
 *                 drag and drop, disk image mounting, shared folder watching
 */

#ifndef BEIGEBOX_UI_H
#define BEIGEBOX_UI_H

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

// In video_sdl2.cpp
extern void VideoToggleCoherence(void);
extern bool VideoCoherenceWanted(void);

#endif
