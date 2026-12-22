/*
 *  host_printing.h - Beige Box: printing from the old Mac (see host_printing.mm)
 */

#ifndef HOST_PRINTING_H
#define HOST_PRINTING_H

#ifdef __OBJC__
extern NSMenu *HostPrintingMenu(void);		// For the menu bar
#endif

// Called 60 times a second, on the emulated Mac's thread
extern void HostPrintingTick(const char *shared_folder);

#endif
