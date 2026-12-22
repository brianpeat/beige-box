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

#endif
