/*
 *  midimac_ui.h - Midi Mac's macOS integration: menus, title bar buttons,
 *                 drag and drop, disk image mounting, shared folder watching
 */

#ifndef MIDIMAC_UI_H
#define MIDIMAC_UI_H

// Set up menus and the shared folder watcher (after the emulator is initialized)
extern void MidiMacInstallMenu(const char *prefs_path);

// A new emulator window was created (NSWindow *); adds the title bar buttons
extern void MidiMacWindowCreated(void *nswindow);

// A file or folder was dropped on the emulator window
extern void MidiMacHandleDrop(const char *path);

#endif
