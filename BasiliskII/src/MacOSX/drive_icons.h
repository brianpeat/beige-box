/*
 *  drive_icons.h - The old Mac's drives as icons on the host's desktop
 */

#ifndef DRIVE_ICONS_H
#define DRIVE_ICONS_H

// Setting: show them in Coherence mode, in place of the old Mac's own icons
extern bool DriveIconsEnabled(void);
extern void DriveIconsSetEnabled(bool on);

// Show an icon for each of GuestDrives() on the display the window is on, or
// take them all away
extern void DriveIconsUpdate(void *nswindow);
extern void DriveIconsRemove(void);

#endif
