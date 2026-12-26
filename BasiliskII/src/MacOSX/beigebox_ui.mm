/*
 *  beigebox_ui.mm - Beige Box's macOS integration (menus, title bar buttons,
 *                  drag and drop, disk image mounting, shared folder watching)
 *
 *  Beige Box (Basilisk II) is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  - "Settings..." opens Beige Box Launcher.app (in the bundle's Resources) on the
 *    prefs file this emulator was started with; "Show Launcher" opens its window.
 *  - "Disks" menu and title bar buttons: mount a disk image, open the shared
 *    folder, settings.
 *  - Dropping a disk image on the window mounts it; dropping anything else
 *    copies it into the shared folder (hold Option to copy an image too).
 *    Modern .dmg images and Disk Copy images are converted to a plain image first.
 *  - Changes in the shared folder are passed to the emulated Finder.
 *  - The window's position is remembered for each machine (prefs file).
 */

#import <Cocoa/Cocoa.h>
#import <QuartzCore/CALayer.h>
#include <CoreServices/CoreServices.h>
#include <copyfile.h>
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <atomic>
#include <initializer_list>
#include <string>
#include <vector>

#include "sysdeps.h"
#include "main.h"
#include "adb.h"
#include "disk.h"
#include "extfs.h"
#include "guest_drives.h"
#include "beigebox_ui.h"
#include "drive_icons.h"
#include "modern_look.h"
#include "sticky_menus.h"
#include "host_printing.h"
#include "host_menus.h"
#include "midi_coremidi.h"
#include "../Unix/midi_monitor.h"
#include "../Unix/serial_link.h"

static NSString *prefs_file = nil;
static NSMenuItem *settings_item = nil;
static NSWindow *emulator_window = nil;
static bool coherence_window = false;	// The window is the see-through one of Coherence mode


/*
 *  Helpers
 */

static NSString *bundle_resource(NSString *name)
{
	char exe[4096];
	uint32_t size = sizeof(exe);
	if (_NSGetExecutablePath(exe, &size) != 0)
		return nil;
	NSString *macos = [[NSString stringWithUTF8String:exe] stringByDeletingLastPathComponent];
	return [[[macos stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"Resources"] stringByAppendingPathComponent:name];
}

static NSString *shared_folder(void)
{
	const char *p = ExtFSRootPath();
	if (p == NULL || *p == 0)
		return nil;
	NSString *s = [NSString stringWithUTF8String:p];
	BOOL dir = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath:s isDirectory:&dir] || !dir)
		return nil;
	return s;
}

static void show_alert(NSString *title, NSString *text)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		NSAlert *a = [[NSAlert alloc] init];
		a.messageText = title;
		a.informativeText = text;
		if (emulator_window && emulator_window.visible && emulator_window.attachedSheet == nil)
			[a beginSheetModalForWindow:emulator_window completionHandler:nil];
		else
			[a runModal];
	});
}


/*
 *  Disk image detection
 */

enum image_kind {
	IMAGE_NONE,			// Not a disk image we can mount
	IMAGE_MOUNTABLE,	// HFS or MFS volume or partitioned disk (raw)
	IMAGE_HFS_PLUS,		// Mac OS Extended: System 7 cannot read it
	IMAGE_UDIF,			// Modern .dmg: convert first
	IMAGE_DISK_COPY		// Disk Copy 4.2 or 6 (NDIF) image: convert first
};

// Run beigebox-image (BeigeBox/ImageTool). Returns its output, or nil with the reason in *error
static NSString *image_tool(NSArray *args, NSString **error)
{
	NSString *tool = bundle_resource(@"Beige Box Launcher.app/Contents/Resources/beigebox-image");
	NSTask *t = [[[NSTask alloc] init] autorelease];
	NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
	t.launchPath = tool ? tool : @"";
	t.arguments = args;
	t.standardOutput = out;
	t.standardError = err;
	NSData *o = nil, *e = nil;
	@try {
		[t launch];
		o = [out.fileHandleForReading readDataToEndOfFile];		// Both are short
		e = [err.fileHandleForReading readDataToEndOfFile];
		[t waitUntilExit];
	} @catch (NSException *x) {
		if (error)
			*error = @"Beige Box's image converter is missing.";
		return nil;
	}
	if (t.terminationReason != NSTaskTerminationReasonExit || t.terminationStatus != 0) {
		NSString *s = [[[NSString alloc] initWithData:e encoding:NSUTF8StringEncoding] autorelease];
		if (error)
			*error = s.length ? s : @"The image is damaged or incomplete.";
		return nil;
	}
	NSString *s = [[[NSString alloc] initWithData:o encoding:NSUTF8StringEncoding] autorelease];
	return [s stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
}

static bool has_resource_fork(NSString *path)
{
	return getxattr(path.fileSystemRepresentation, XATTR_RESOURCEFORK_NAME, NULL, 0, 0, 0) > 0;
}

static image_kind classify_image(NSString *path)
{
	NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
	if (f == nil)
		return IMAGE_NONE;
	NSData *head = [f readDataOfLength:2048];
	unsigned long long size = [f seekToEndOfFile];
	NSData *tail = nil;
	if (size >= 512) {
		[f seekToFileOffset:size - 512];
		tail = [f readDataOfLength:512];
	}
	[f closeFile];
	const uint8 *h = (const uint8 *)head.bytes;
	NSUInteger n = head.length;

	if (tail.length == 512 && memcmp(tail.bytes, "koly", 4) == 0)
		return IMAGE_UDIF;

	// Disk Copy 4.2: name length < 64 at 0, "private" word 0x0100 at 0x52. Disk Copy 6 images keep
	// their map in the resource fork, and packed data can look like anything
	// (such as the start of a disk: then the file is shorter than the volume says it is)
	NSString *ext = path.pathExtension.lowercaseString;
	bool too_short = n >= 1054 && h[1024] == 'B' && h[1025] == 'D'
		&& (h[1052] << 8 | h[1053]) * 512ull + (h[1042] << 8 | h[1043]) * (unsigned long long)
			((uint32)h[1044] << 24 | h[1045] << 16 | h[1046] << 8 | h[1047]) > size;
	if (too_short || (n >= 84 && h[0] < 64 && h[0x52] == 0x01 && h[0x53] == 0x00) || has_resource_fork(path)
			|| [@[@"img", @"image", @"smi", @"dc42", @"bin"] containsObject:ext]) {
		NSString *kind = image_tool(@[@"kind", path], NULL);
		if (too_short || [kind isEqualToString:@"convert"] || [kind isEqualToString:@"damaged"])
			return IMAGE_DISK_COPY;
	}

	if (n >= 1026 && h[1024] == 'B' && h[1025] == 'D')
		return IMAGE_MOUNTABLE;
	if (n >= 1026 && h[1024] == 0xd2 && h[1025] == 0xd7)		// MFS, from 400K disks
		return IMAGE_MOUNTABLE;
	if (n >= 1026 && ((h[1024] == 'H' && h[1025] == '+') || (h[1024] == 'H' && h[1025] == 'X')))
		return IMAGE_HFS_PLUS;
	if (n >= 514 && ((h[0] == 'E' && h[1] == 'R') || (h[512] == 'P' && h[513] == 'M')))
		return IMAGE_MOUNTABLE;
	return IMAGE_NONE;
}

static bool is_cd_image(NSString *path)
{
	return [@[@"iso", @"toast", @"cdr", @"cdrom"] containsObject:path.pathExtension.lowercaseString];
}


/*
 *  Copying into the shared folder
 */

static void copy_to_shared(NSString *path)
{
	NSString *shared = shared_folder();
	if (shared == nil) {
		show_alert(@"No shared folder",
			@"Choose a shared folder in Beige Box Settings to copy files into the emulated Mac.");
		return;
	}
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSString *name = path.lastPathComponent;
		NSString *dest = [shared stringByAppendingPathComponent:name];
		NSString *base = name.stringByDeletingPathExtension, *ext = name.pathExtension;
		for (int i = 2; [[NSFileManager defaultManager] fileExistsAtPath:dest]; i++) {
			NSString *n = [NSString stringWithFormat:@"%@ %d", base, i];
			dest = [shared stringByAppendingPathComponent:ext.length ? [n stringByAppendingPathExtension:ext] : n];
		}
		// copyfile keeps resource forks and Finder info (type, creator, icons)
		BOOL dir = NO;
		[[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir];
		copyfile_flags_t flags = COPYFILE_ALL | (dir ? COPYFILE_RECURSIVE : 0);
		if (copyfile(path.fileSystemRepresentation, dest.fileSystemRepresentation, NULL, flags) != 0)
			show_alert(@"Could not copy to the shared folder", [NSString stringWithFormat:@"%@: %s", name, strerror(errno)]);
		else
			ExtFSHostChanged();
	});
}


void BeigeBoxCopyToShared(const char *path)
{
	copy_to_shared([NSString stringWithUTF8String:path]);
}


/*
 *  Mounting disk images
 */

static NSString *converted_folder(void)
{
	NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Beige Box/Converted"];
	[[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	return dir;
}

// Mount an image that has just been converted; path is the one the user chose
static void mount_converted(NSString *path, NSString *out)
{
	image_kind k = classify_image(out);
	if (k == IMAGE_MOUNTABLE)
		DiskInsertImage(out.fileSystemRepresentation, true);
	else if (k == IMAGE_HFS_PLUS)
		show_alert(@"This disk uses Mac OS Extended format",
			[NSString stringWithFormat:@"%@ uses Mac OS Extended (HFS+), which System 7 cannot read.", path.lastPathComponent]);
	else
		show_alert(@"No Mac disk found",
			[NSString stringWithFormat:@"%@ does not contain a disk System 7 can read.", path.lastPathComponent]);
}

static void convert_disk_copy_and_mount(NSString *path)
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		@autoreleasepool {
			NSString *error = nil;
			NSString *out = image_tool(@[@"convert", path, converted_folder()], &error);
			if (out)
				mount_converted(path, out);
			else
				show_alert([NSString stringWithFormat:@"Could not open %@", path.lastPathComponent], error);
		}
	});
}

static void convert_and_mount(NSString *path)
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		// The same file gives the same disk; a different one with the same name doesn't
		NSDictionary *info = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
		unsigned long long key = 14695981039346656037ull;		// FNV-1a
		NSString *what = [NSString stringWithFormat:@"%@|%llu|%f", path, info.fileSize,
			info.fileModificationDate.timeIntervalSince1970];
		for (const char *p = what.UTF8String; *p; p++)
			key = (key ^ (uint8)*p) * 1099511628211ull;
		NSString *out = [converted_folder() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %08x.cdr",
			path.lastPathComponent.stringByDeletingPathExtension, (unsigned)(key ^ key >> 32)]];
		// Under another name until it's complete
		NSString *part = [converted_folder() stringByAppendingPathComponent:
			[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"cdr"]];
		if (![[NSFileManager defaultManager] fileExistsAtPath:out]) {
			NSTask *t = [[NSTask alloc] init];
			t.launchPath = @"/usr/bin/hdiutil";
			t.arguments = @[@"convert", path, @"-format", @"UDTO", @"-quiet", @"-o", part];
			@try {
				[t launch];
				[t waitUntilExit];
			} @catch (NSException *e) {
			}
			if (t.terminationStatus == 0)
				rename(part.fileSystemRepresentation, out.fileSystemRepresentation);
			if (![[NSFileManager defaultManager] fileExistsAtPath:out]) {
				[[NSFileManager defaultManager] removeItemAtPath:part error:nil];
				show_alert(@"Could not convert the disk image",
					[NSString stringWithFormat:@"%@ could not be converted to a plain disk image.", path.lastPathComponent]);
				return;
			}
		}
		mount_converted(path, out);
	});
}

// Old Mac disk images that macOS would open itself (and can't read) open in Beige Box instead
// when they're double-clicked in the host's Finder. Path is an image, or a folder of them.
// The launcher does it: see BeigeBox/Launcher/HostOpen.swift
static void open_on_host_with_beige_box(NSString *path)
{
	NSString *launcher = bundle_resource(@"Beige Box Launcher.app/Contents/MacOS/Beige Box Launcher");
	if (path == nil || launcher == nil || ![[NSFileManager defaultManager] isExecutableFileAtPath:launcher])
		return;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		@autoreleasepool {
			NSTask *t = [[[NSTask alloc] init] autorelease];
			t.launchPath = launcher;
			t.arguments = @[@"--mark", path];
			t.standardOutput = t.standardError = [NSFileHandle fileHandleWithNullDevice];
			@try {
				[t launch];
				[t waitUntilExit];
			} @catch (NSException *e) {
			}
		}
	});
}

// Mount an image; returns false if the file is not a disk image at all
static bool mount_image(NSString *path, bool explain_non_images)
{
	const image_kind kind = classify_image(path);
	if (kind == IMAGE_MOUNTABLE || kind == IMAGE_DISK_COPY)
		open_on_host_with_beige_box(path);
	switch (kind) {
		case IMAGE_MOUNTABLE:
			DiskInsertImage(path.fileSystemRepresentation, is_cd_image(path));
			return true;
		case IMAGE_UDIF:
			convert_and_mount(path);
			return true;
		case IMAGE_HFS_PLUS:
			show_alert(@"This disk uses Mac OS Extended format",
				[NSString stringWithFormat:@"%@ uses Mac OS Extended (HFS+), which System 7 cannot read.", path.lastPathComponent]);
			return true;
		case IMAGE_DISK_COPY:
			convert_disk_copy_and_mount(path);
			return true;
		default:
			if (explain_non_images)
				show_alert(@"Not a disk image",
					[NSString stringWithFormat:@"%@ is not a Mac disk image, or it is a Disk Copy image that lost its "
						"resource fork (which holds the map of the disk) when it was downloaded or copied. In that case, "
						"get it in its original archive and unpack that inside the emulated Mac.", path.lastPathComponent]);
			return false;
	}
}

// Does another program (or macOS) keep this file locked?
static bool is_locked(const char *path)
{
	int fd = open(path, O_RDONLY | O_NONBLOCK | O_EXLOCK);
	if (fd >= 0)
		close(fd);
	return fd < 0 && errno == EAGAIN;
}

static NSData *hdiutil(NSArray *args, bool *ok)
{
	NSTask *t = [[[NSTask alloc] init] autorelease];
	NSPipe *out = [NSPipe pipe];
	t.launchPath = @"/usr/bin/hdiutil";
	t.arguments = args;
	t.standardOutput = out;
	t.standardError = [NSFileHandle fileHandleWithNullDevice];
	*ok = false;
	NSData *d = nil;
	@try {
		[t launch];
		d = [out.fileHandleForReading readDataToEndOfFile];
		[t waitUntilExit];
		*ok = t.terminationStatus == 0;
	} @catch (NSException *e) {
	}
	return d;
}

// Opening an old Mac's disk image in the host's Finder attaches it, but macOS can't read
// the disk: nothing shows up, and the file stays locked until the host restarts.
// Let go of it if no part of it is mounted. Returns why the image can't be used, or nil
static NSString *release_from_host(NSString *path)
{
	NSString *busy = @"Another program on this Mac is using this disk image. Close it there first.";
	bool ok;
	NSData *d = hdiutil(@[@"info", @"-plist"], &ok);
	NSDictionary *info = ok && d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL] : nil;
	struct stat a, b;
	if (![info isKindOfClass:[NSDictionary class]] || stat(path.fileSystemRepresentation, &a) < 0)
		return busy;
	for (NSDictionary *image in info[@"images"]) {
		NSString *p = image[@"image-path"];
		if (p == nil)
			continue;
		// macOS remembers where the file was: it may have been moved since
		bool same = stat(p.fileSystemRepresentation, &b) == 0 ? a.st_dev == b.st_dev && a.st_ino == b.st_ino
			: [p.lastPathComponent isEqualToString:path.lastPathComponent];
		if (!same)
			continue;
		NSString *device = nil;
		for (NSDictionary *part in image[@"system-entities"]) {
			if (part[@"mount-point"])
				return @"This disk is open on this Mac's own desktop. Eject it there first.";
			NSString *dev = part[@"dev-entry"];
			if (dev && (device == nil || dev.length < device.length))		// The whole disk
				device = dev;
		}
		if (device)
			hdiutil(@[@"detach", device], &ok);
	}
	return is_locked(path.fileSystemRepresentation) ? busy : nil;
}

static void insert_failed(const char *cpath, bool read_only, const char *creason)
{
	NSString *path = [NSString stringWithUTF8String:cpath], *reason = [NSString stringWithUTF8String:creason];
	NSString *title = [NSString stringWithFormat:@"Could not mount %@", path.lastPathComponent];
	// Our own machine may have it too: then it's not the host's
	if (strstr(creason, "slots") || !is_locked(cpath)) {
		show_alert(title, reason);
		return;
	}
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		@autoreleasepool {
			NSString *problem = release_from_host(path);
			if (problem)
				show_alert(title, problem);
			else
				DiskInsertImage(path.fileSystemRepresentation, read_only);
		}
	});
}

static NSString *from_mac_roman(const std::string &s);

// The image chosen is on the old Mac's desktop already: offer to eject it
static void already_mounted(const mounted_disk &disk)
{
	NSString *file = [NSString stringWithUTF8String:disk.path.c_str()].lastPathComponent;
	NSString *path = [NSString stringWithUTF8String:disk.path.c_str()], *name = from_mac_roman(disk.name);
	const bool can_eject = disk.can_eject;
	dispatch_async(dispatch_get_main_queue(), ^{
		NSAlert *a = [[NSAlert alloc] init];
		a.messageText = [NSString stringWithFormat:@"%@ is already in the old Mac", file];
		a.informativeText = can_eject
			? [NSString stringWithFormat:@"It\u2019s the disk \u201c%@\u201d on the old Mac\u2019s desktop. Do you want to eject it?", name]
			: [NSString stringWithFormat:@"It\u2019s the disk \u201c%@\u201d, which the old Mac started up from.", name];
		[a addButtonWithTitle:@"OK"];
		if (can_eject)
			[a addButtonWithTitle:@"Eject"];
		void (^done)(NSModalResponse) = ^(NSModalResponse r) {
			if (r == NSAlertSecondButtonReturn)
				DiskEjectImage(path.fileSystemRepresentation);
		};
		if (emulator_window && emulator_window.visible && emulator_window.attachedSheet == nil)
			[a beginSheetModalForWindow:emulator_window completionHandler:done];
		else
			done([a runModal]);
	});
}

static void eject_failed(const char *cpath, int error)
{
	NSString *title = [NSString stringWithFormat:@"Could not eject %@", [NSString stringWithUTF8String:cpath].lastPathComponent];
	if (error == DISK_EJECT_NO_ANSWER)
		show_alert(title, @"The old Mac didn\u2019t answer. If a menu or a message is open there, close it and try again.");
	else if (error == DISK_EJECT_STARTUP)
		show_alert(title, @"The old Mac started up from this disk.");
	else if (error == -47)		// fBsyErr
		show_alert(title, @"Something on this disk is still open in the old Mac. Quit the programs that use it and try again.");
	else
		show_alert(title, [NSString stringWithFormat:@"The old Mac reported error %d.", error]);
}

void BeigeBoxHandleDrop(const char *cpath)
{
	@autoreleasepool {
		NSString *path = [NSString stringWithUTF8String:cpath];
		bool option = ([NSEvent modifierFlags] & NSEventModifierFlagOption) != 0;
		// Looking into an image can take a while, and the old Mac runs on this thread
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			@autoreleasepool {
				BOOL dir = NO;
				[[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir];
				if (dir || option || !mount_image(path, false))
					copy_to_shared(path);
			}
		});
	}
}


/*
 *  The old Mac's windows in the style of OS X
 */

enum { LOOK_OFF, LOOK_COHERENCE, LOOK_ALWAYS };

static NSInteger window_look(void)
{
	return [[NSUserDefaults standardUserDefaults] integerForKey:@"WindowLook"];
}

// Menus stay open after a click, unless it's turned off
static bool menus_stay_open(void)
{
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	return [defaults objectForKey:@"MenusStayOpen"] == nil || [defaults boolForKey:@"MenusStayOpen"];
}

// Called 60 times a second
void BeigeBoxLookTick(bool coherence)
{
	@autoreleasepool {
		const NSInteger look = window_look();
		ModernLookSet(look == LOOK_ALWAYS || (look == LOOK_COHERENCE && coherence));
		StickyMenusSet(menus_stay_open());
	}
	HostPrintingTick(ExtFSRootPath());
}


/*
 *  The old program's menus in the host's menu bar, in Coherence (see host_menus.cpp)
 *
 *  Our own menus move into the application menu meanwhile.
 */

static bool host_menus_wanted(void)
{
	return [[NSUserDefaults standardUserDefaults] boolForKey:@"HostMenus"];
}

static NSString *from_mac_roman(const std::string &s)
{
	NSString *t = [[[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSMacOSRomanStringEncoding] autorelease];
	return t ?: @"";
}

@interface GuestMenu : NSMenu
@property int guestID;
@end
@implementation GuestMenu
@end

@interface GuestMenus : NSObject <NSMenuDelegate>
- (void)choose:(NSMenuItem *)sender;
@end

static GuestMenus *guest_menus = nil;
static int guest_menus_open = 0;

@implementation GuestMenus
// The items are made when a menu opens
- (void)menuNeedsUpdate:(NSMenu *)menu
{
	const int guest_id = ((GuestMenu *)menu).guestID;
	[menu removeAllItems];
	const host_menu *m = HostMenuWithID(guest_id);
	if (m == NULL)
		return;
	bool drawn = m->custom;			// By the program, with nothing to copy
	for (const host_menu_item &i : m->items)
		if (!i.separator && i.text.find_first_not_of(' ') != std::string::npos)
			drawn = false;
	if (drawn) {
		[menu addItemWithTitle:@"This menu only works in the old menu bar" action:nil keyEquivalent:@""].enabled = NO;
		return;
	}
	int number = 0;
	for (const host_menu_item &i : m->items) {
		number++;
		if (i.separator) {
			[menu addItem:[NSMenuItem separatorItem]];
			continue;
		}
		NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:from_mac_roman(i.text) action:@selector(choose:) keyEquivalent:@""] autorelease];
		item.target = self;
		item.tag = number;
		item.enabled = i.enabled;
		if (i.key) {
			// Only while the menu is open; otherwise the old Mac gets the keys
			item.keyEquivalent = [from_mac_roman(std::string(1, i.key)) lowercaseString];
			item.keyEquivalentModifierMask = NSEventModifierFlagCommand;
		}
		if (i.mark)
			item.state = NSControlStateValueOn;
		if (i.submenu) {
			GuestMenu *sub = [[[GuestMenu alloc] initWithTitle:item.title] autorelease];
			sub.guestID = i.submenu;
			sub.autoenablesItems = NO;
			sub.delegate = self;
			item.submenu = sub;
		}
		[menu addItem:item];
	}
}

- (BOOL)menuHasKeyEquivalent:(NSMenu *)menu forEvent:(NSEvent *)event target:(id *)target action:(SEL *)action
{
	return NO;
}

- (void)menuWillOpen:(NSMenu *)menu
{
	guest_menus_open++;
}

- (void)menuDidClose:(NSMenu *)menu
{
	guest_menus_open--;
	for (NSMenuItem *i in menu.itemArray)
		i.keyEquivalent = @"";
}

- (void)choose:(NSMenuItem *)sender
{
	HostMenusChoose(((GuestMenu *)sender.menu).guestID, (int)sender.tag);
}
@end

static bool guest_menus_shown = false;
static NSMutableArray<NSMenuItem *> *own_menus = nil;		// Moved into the application menu
static NSMenuItem *own_separator = nil;

static void show_guest_menus(bool on)
{
	NSMenu *bar = [NSApp mainMenu], *app = [bar itemAtIndex:0].submenu;
	if (guest_menus == nil)
		guest_menus = [[GuestMenus alloc] init];
	if (on != guest_menus_shown) {
		if (on) {
			own_menus = [[NSMutableArray alloc] init];
			own_separator = [[NSMenuItem separatorItem] retain];
			NSInteger at = settings_item ? [app indexOfItem:settings_item] + 1 : 1;
			[app insertItem:own_separator atIndex:at++];
			while (bar.numberOfItems > 1) {
				NSMenuItem *i = [bar itemAtIndex:1];
				[own_menus addObject:i];
				[bar removeItemAtIndex:1];
				[app insertItem:i atIndex:at++];
			}
		} else {
			while (bar.numberOfItems > 1)
				[bar removeItemAtIndex:1];
			[app removeItem:own_separator];
			for (NSMenuItem *i in own_menus) {
				[app removeItem:i];
				[bar addItem:i];
			}
			[own_menus release];
			own_menus = nil;
			[own_separator release];
			own_separator = nil;
		}
		guest_menus_shown = on;
	}
	if (!on)
		return;

	// Keep the menus that are the same, so that the menu bar doesn't flicker
	NSInteger at = 1;
	for (const host_menu &m : HostMenus()) {
		NSString *title = m.title == "\x14" ? @"\uF8FF" : from_mac_roman(m.title);
		if (title.length == 0)
			continue;
		NSMenuItem *top = at < bar.numberOfItems ? [bar itemAtIndex:at] : nil;
		if (top == nil) {
			top = [[[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""] autorelease];
			GuestMenu *menu = [[[GuestMenu alloc] initWithTitle:@""] autorelease];
			menu.autoenablesItems = NO;
			menu.delegate = guest_menus;
			top.submenu = menu;
			[bar addItem:top];
		}
		GuestMenu *menu = (GuestMenu *)top.submenu;
		menu.guestID = m.id;
		if (![menu.title isEqualToString:title])
			menu.title = top.title = title;
		top.enabled = m.enabled;
		at++;
	}
	while (bar.numberOfItems > at)
		[bar removeItemAtIndex:at];
}

bool BeigeBoxMenusShown(void)
{
	return guest_menus_shown;
}

// Called 60 times a second
void BeigeBoxMenusTick(bool coherence)
{
	@autoreleasepool {
		const bool on = coherence && host_menus_wanted();
		HostMenusSet(on);
		static int seen = 0;
		if (seen != HostMenusChanges() && guest_menus_open <= 0) {
			seen = HostMenusChanges();
			show_guest_menus(on && !HostMenus().empty());
		}
		if (on && [NSApp isActive]) {
			// The mouse is on its way to the menu bar: bring the menus up to date
			static bool was_near = false;
			static NSTimeInterval refreshed = 0;
			const NSPoint p = [NSEvent mouseLocation];
			bool near_bar = false;
			for (NSScreen *s in [NSScreen screens])
				if (NSPointInRect(p, NSInsetRect(s.frame, 0, -1)) && p.y > NSMaxY(s.frame) - 60)
					near_bar = true;
			const NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
			if (near_bar && (!was_near || now - refreshed > 0.7)) {
				refreshed = now;
				HostMenusRefresh();
			}
			was_near = near_bar;
		}
		HostMenusTick();
	}
}


/*
 *  Menu and button actions
 */

@interface BeigeBoxActions : NSObject
- (void)openSettings:(id)sender;
- (void)openInternetGuide:(id)sender;
- (void)showLauncher:(id)sender;
- (void)mountImage:(id)sender;
- (void)forceQuit:(id)sender;
- (void)forceShutDown:(id)sender;
- (void)forceRestart:(id)sender;
- (void)openShared:(id)sender;
- (void)toggleCoherence:(id)sender;
- (void)toggleDriveIcons:(id)sender;
- (void)chooseLook:(NSMenuItem *)sender;
- (void)toggleMenusStayOpen:(id)sender;
- (void)toggleHostMenus:(id)sender;
- (void)panic:(id)sender;
@end

@implementation BeigeBoxActions
- (void)openSettings:(id)sender
{
	[self openLauncherWith:@[prefs_file ? prefs_file : @"", @"--running"]];
}

- (void)openInternetGuide:(id)sender
{
	[self openLauncherWith:@[@"--internet", prefs_file ? prefs_file : @""]];
}

// Its own copy of the launcher app, showing just one window for this Mac
- (void)openLauncherWith:(NSArray *)arguments
{
	NSString *helper = bundle_resource(@"Beige Box Launcher.app");
	if (helper == nil || ![[NSFileManager defaultManager] fileExistsAtPath:helper] || prefs_file == nil) {
		NSBeep();
		return;
	}
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	config.arguments = arguments;
	config.activates = YES;
	config.createsNewApplicationInstance = YES;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:helper]
										  configuration:config
									  completionHandler:nil];
}

- (void)showLauncher:(id)sender
{
	NSString *helper = bundle_resource(@"Beige Box Launcher.app");
	if (helper == nil || ![[NSFileManager defaultManager] fileExistsAtPath:helper]) {
		NSBeep();
		return;
	}
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	config.activates = YES;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:helper]
										  configuration:config
									  completionHandler:nil];
}

// Command-Option-Escape. macOS keeps it for itself, so it can't be typed in the old Mac.
// The old Mac looks at which keys are down when Escape arrives, so go slowly
- (void)forceQuit:(id)sender
{
	static bool busy = false;
	if (busy)
		return;
	busy = true;
	static const struct { double at; int key; bool down; } steps[] = {
		{0, 0x37, true}, {0.05, 0x3a, true}, {0.15, 0x35, true},
		{0.25, 0x35, false}, {0.35, 0x3a, false}, {0.4, 0x37, false}
	};
	for (const auto &s : steps) {
		const int key = s.key;
		const bool down = s.down, last = &s == &steps[5];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s.at * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			if (down)
				ADBKeyDown(key);
			else
				ADBKeyUp(key);
			if (last)
				busy = false;
		});
	}
}

- (void)forceShutDown:(id)sender { [self forceOff:false]; }
- (void)forceRestart:(id)sender { [self forceOff:true]; }

// Like the power switch: works even when the old Mac is frozen. This Beige Box quits, and
// the launcher starts the Mac again or shows the list of Macs.
- (void)forceOff:(bool)restart
{
	static bool asking = false;
	if (asking)
		return;
	asking = true;
	NSAlert *a = [[[NSAlert alloc] init] autorelease];
	a.messageText = restart ? @"Force the old Mac to restart?" : @"Force the old Mac to shut down?";
	a.informativeText = @"It\u2019s like switching off its power: anything you haven\u2019t saved in the old Mac is lost, "
		"and Mac OS may check its disk the next time it starts. If the old Mac still responds, use Special \u203a "
		"Shut Down or Restart in it instead.";
	[a addButtonWithTitle:restart ? @"Restart" : @"Shut Down"];
	[a addButtonWithTitle:@"Cancel"];
	const bool yes = [a runModal] == NSAlertFirstButtonReturn;
	asking = false;
	if (!yes)
		return;

	NSString *helper = bundle_resource(@"Beige Box Launcher.app");
	if (helper && prefs_file && [[NSFileManager defaultManager] fileExistsAtPath:helper]) {
		NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
		config.arguments = @[restart ? @"--restart-after" : @"--list-after",
							 [NSString stringWithFormat:@"%d", getpid()], prefs_file];
		config.createsNewApplicationInstance = YES;
		dispatch_semaphore_t opened = dispatch_semaphore_create(0);
		[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:helper] configuration:config
			completionHandler:^(NSRunningApplication *, NSError *) { dispatch_semaphore_signal(opened); }];
		dispatch_semaphore_wait(opened, dispatch_time(DISPATCH_TIME_NOW, 5 * (int64_t)NSEC_PER_SEC));
	}
	QuitEmulator();
}

- (void)mountImage:(id)sender
{
	NSOpenPanel *p = [NSOpenPanel openPanel];
	p.canChooseFiles = YES;
	p.canChooseDirectories = NO;
	p.allowsMultipleSelection = YES;
	p.message = @"Choose disk images to mount. CD images (.iso, .toast, .cdr) mount read-only; "
		"modern .dmg and Disk Copy images are converted first.";
	void (^done)(NSModalResponse) = ^(NSModalResponse r) {
		if (r != NSModalResponseOK)
			return;
		for (NSURL *u in p.URLs)
			mount_image(u.path, true);
	};
	if (emulator_window && emulator_window.visible && emulator_window.attachedSheet == nil)
		[p beginSheetModalForWindow:emulator_window completionHandler:done];
	else
		done([p runModal]);
}

- (void)ejectDisk:(NSMenuItem *)sender
{
	for (NSString *path in sender.representedObject)
		DiskEjectImage(path.fileSystemRepresentation);
}

- (void)openShared:(id)sender
{
	NSString *shared = shared_folder();
	if (shared == nil) {
		show_alert(@"No shared folder", @"Choose a shared folder in Beige Box Settings.");
		return;
	}
	[[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:shared]];
}

- (void)toggleCoherence:(id)sender
{
	VideoToggleCoherence();
}

- (void)toggleDriveIcons:(id)sender
{
	DriveIconsSetEnabled(!DriveIconsEnabled());
}

- (void)chooseLook:(NSMenuItem *)sender
{
	[[NSUserDefaults standardUserDefaults] setInteger:sender.tag forKey:@"WindowLook"];
}

- (void)toggleHostMenus:(id)sender
{
	[[NSUserDefaults standardUserDefaults] setBool:!host_menus_wanted() forKey:@"HostMenus"];
}

- (void)toggleMenusStayOpen:(id)sender
{
	[[NSUserDefaults standardUserDefaults] setBool:!menus_stay_open() forKey:@"MenusStayOpen"];
}

- (void)panic:(id)sender
{
	MIDIPanic();
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(panic:))
		return MIDISeen();
	if (item.action == @selector(toggleHostMenus:))
		item.state = host_menus_wanted() ? NSControlStateValueOn : NSControlStateValueOff;
	if (item.action == @selector(toggleMenusStayOpen:))
		item.state = menus_stay_open() ? NSControlStateValueOn : NSControlStateValueOff;
	if (item.action == @selector(chooseLook:))
		item.state = item.tag == window_look() ? NSControlStateValueOn : NSControlStateValueOff;
	if (item.action == @selector(toggleDriveIcons:))
		item.state = DriveIconsEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
	if (item.action == @selector(toggleCoherence:))
		item.state = VideoCoherenceWanted() ? NSControlStateValueOn : NSControlStateValueOff;
	return YES;
}
@end

static BeigeBoxActions *actions = nil;

// The Disks menu ends with the disks that can be ejected
@interface DisksMenuDelegate : NSObject <NSMenuDelegate>
@end

@implementation DisksMenuDelegate
- (void)menuNeedsUpdate:(NSMenu *)menu
{
	static const NSInteger EJECT_TAG = 7;
	for (NSMenuItem *i in [NSArray arrayWithArray:menu.itemArray])
		if (i.tag == EJECT_TAG)
			[menu removeItem:i];
	NSMutableArray *all = [NSMutableArray array];
	NSInteger at = [menu indexOfItemWithTarget:actions andAction:@selector(openShared:)] + 1;
	for (const mounted_disk &d : DiskMountedDisks()) {
		if (!d.can_eject)
			continue;
		NSString *path = [NSString stringWithUTF8String:d.path.c_str()];
		if (all.count == 0) {
			NSMenuItem *line = [NSMenuItem separatorItem];
			line.tag = EJECT_TAG;
			[menu insertItem:line atIndex:at++];
		}
		[all addObject:path];
		NSMenuItem *i = [menu insertItemWithTitle:[NSString stringWithFormat:@"Eject \u201c%@\u201d", from_mac_roman(d.name)]
										   action:@selector(ejectDisk:) keyEquivalent:@"" atIndex:at++];
		i.target = actions;
		i.representedObject = @[path];
		i.toolTip = path;
		i.tag = EJECT_TAG;
	}
	if (all.count > 1) {
		NSMenuItem *i = [menu insertItemWithTitle:@"Eject All" action:@selector(ejectDisk:) keyEquivalent:@"" atIndex:at];
		i.target = actions;
		i.representedObject = all;
		i.tag = EJECT_TAG;
	}
}
@end

// The disk browser is part of the launcher; this opens a copy that shows just this disk
void BeigeBoxBrowseDisk(const char *path)
{
	static NSMutableDictionary *browsers = nil;		// Path -> NSRunningApplication
	NSString *image = [NSString stringWithUTF8String:path];
	NSRunningApplication *app = browsers[image];
	if (app && !app.terminated) {
		[app activateWithOptions:NSApplicationActivateAllWindows];
		return;
	}
	NSString *helper = bundle_resource(@"Beige Box Launcher.app");
	if (helper == nil || ![[NSFileManager defaultManager] fileExistsAtPath:helper]) {
		NSBeep();
		return;
	}
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	config.arguments = @[@"--browse", image];
	config.activates = YES;
	config.createsNewApplicationInstance = YES;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:helper]
										  configuration:config
									  completionHandler:^(NSRunningApplication *started, NSError *error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (browsers == nil)
				browsers = [[NSMutableDictionary alloc] init];
			if (started)
				browsers[image] = started;
		});
	}];
}



/*
 *  Shared folder watcher
 */

static FSEventStreamRef shared_stream = NULL;

// Files arrive in bursts, and may still be downloading: wait until it's been quiet
static void mark_shared_images(double delay)
{
	static std::atomic<int> latest(0);
	const int now = ++latest;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
		dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			@autoreleasepool {
				if (now == latest)
					open_on_host_with_beige_box(shared_folder());
			}
		});
}

static void shared_changed(ConstFSEventStreamRef, void *, size_t count, void *paths, const FSEventStreamEventFlags *flags,
						   const FSEventStreamEventId *)
{
	ExtFSHostChanged();
	// Not for each file the old Mac writes there, only for new names that could be images
	static const char *const extensions[] = {"img", "image", "dsk", "hfv", "iso", "toast", "cdr", "dc42"};
	for (size_t i = 0; i < count; i++) {
		if (flags[i] & kFSEventStreamEventFlagItemIsDir) {
			if (flags[i] & kFSEventStreamEventFlagItemRenamed) {		// A whole folder came in
				mark_shared_images(3);
				return;
			}
			continue;
		}
		if (!(flags[i] & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)))
			continue;
		const char *ext = strrchr(((const char **)paths)[i], '.');
		for (const char *e : extensions)
			if (ext && strcasecmp(ext + 1, e) == 0) {
				mark_shared_images(3);
				return;
			}
	}
}

static void watch_shared_folder(void)
{
	NSString *shared = shared_folder();
	if (shared == nil || shared_stream)
		return;
	CFArrayRef paths = (__bridge CFArrayRef)@[shared];
	shared_stream = FSEventStreamCreate(NULL, shared_changed, NULL, paths, kFSEventStreamEventIdSinceNow, 0.3,
		kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents);
	if (shared_stream) {
		FSEventStreamSetDispatchQueue(shared_stream, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
		FSEventStreamStart(shared_stream);
	}
	mark_shared_images(5);
}


/*
 *  Menus
 */

static NSMenuItem *add_item(NSMenu *menu, NSString *title, SEL action, NSString *key)
{
	NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:key];
	i.target = actions;
	return i;
}

/*
 *  MIDI menu: what the old Mac's ports are (MIDI, a serial adapter, or off), as in the
 *  machine's prefs file, and which of the host's other MIDI ports they're connected to.
 *  Those are in midi.plist, next to the prefs file.
 */

static NSString *const MIDI_KEYS[2][2] = {
	{@"ModemPlaysTo", @"ModemListensTo"}, {@"PrinterPlaysTo", @"PrinterListensTo"}
};

static NSString *midi_file(void)
{
	return [prefs_file.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"midi.plist"];
}

static void load_midi_connections(int port)
{
	NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:midi_file()];
	for (int d = 0; d < 2; d++) {
		NSArray *list = all[MIDI_KEYS[port][d]];
		if (![list isKindOfClass:[NSArray class]])
			continue;
		for (NSDictionary *c in list) {
			if (![c isKindOfClass:[NSDictionary class]] || ![c[@"Name"] isKindOfClass:[NSString class]]
					|| ![c[@"ID"] isKindOfClass:[NSNumber class]])
				continue;
			MIDIBridgeConnect(MIDIPortBridge[port], d, [c[@"ID"] intValue], [c[@"Name"] UTF8String], true);
		}
	}
}

static void save_midi_connections(void)
{
	// A port that isn't set to MIDI now keeps what it had
	NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:midi_file()];
	if (all == nil)
		all = [NSMutableDictionary dictionary];
	for (int port = 0; port < 2; port++) {
		if (MIDIPortBridge[port] == NULL)
			continue;
		for (int d = 0; d < 2; d++) {
			NSMutableArray *list = [NSMutableArray array];
			for (const MIDIHostPort &p : MIDIBridgeHostPorts(MIDIPortBridge[port], d))
				if (p.connected)
					[list addObject:@{@"ID": @(p.id), @"Name": @(p.name.c_str())}];
			all[MIDI_KEYS[port][d]] = list;
		}
	}
	if (![all writeToFile:midi_file() atomically:YES])
		show_alert(@"Could not save the MIDI connections", @"They work until you quit.");
}

/*
 *  What the ports are
 */

static NSString *const PORT_KEYS[2] = {@"seriala", @"serialb"};
static NSString *const PORT_TITLES[2] = {@"Modem Port", @"Printer Port"};
static NSString *const PORTS_NOTIFICATION = @"io.github.brianpeat.beigebox.ports";

static bool is_midi(NSString *device)
{
	return [device isEqualToString:@"midi"] || [device hasPrefix:@"midi:"];
}

// nil = off
static NSString *port_device(int port)
{
	const char *d = SerialDevice(port);
	return d && *d ? [NSString stringWithUTF8String:d] : nil;
}

static void set_port_device(int port, NSString *device)
{
	SerialSetDevice(port, device.length ? device.UTF8String : NULL);
	load_midi_connections(port);
}

static NSString *read_prefs(void)
{
	NSString *s = [NSString stringWithContentsOfFile:prefs_file encoding:NSUTF8StringEncoding error:NULL];
	return s ? s : [NSString stringWithContentsOfFile:prefs_file encoding:NSISOLatin1StringEncoding error:NULL];
}

static NSString *saved_port_device(NSString *prefs, int port)
{
	NSString *key = [PORT_KEYS[port] stringByAppendingString:@" "];
	for (NSString *line in [prefs componentsSeparatedByString:@"\n"])
		if ([line hasPrefix:key])
			return [[line substringFromIndex:key.length] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
	return nil;
}

// Only the port's line changes: the settings window may have saved others since the start
static bool save_port_device(int port, NSString *device)
{
	NSString *prefs = read_prefs();
	if (prefs == nil)
		return false;
	NSMutableArray *lines = [NSMutableArray array];
	NSString *key = [PORT_KEYS[port] stringByAppendingString:@" "];
	if (device)
		[lines addObject:[key stringByAppendingString:device]];
	for (NSString *line in [prefs componentsSeparatedByString:@"\n"])
		if (![line hasPrefix:key] && ![line isEqualToString:PORT_KEYS[port]])
			[lines addObject:line];
	return [[lines componentsJoinedByString:@"\n"] writeToFile:prefs_file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// The settings window saved other ports
static void listen_for_port_changes(void)
{
	[[NSDistributedNotificationCenter defaultCenter] addObserverForName:PORTS_NOTIFICATION object:prefs_file queue:nil
		usingBlock:^(NSNotification *) {
			NSString *prefs = read_prefs();
			if (prefs == nil)
				return;
			NSString *now[2] = {saved_port_device(prefs, 0), saved_port_device(prefs, 1)};
			// Free an adapter before the other port takes it
			for (int port = 0; port < 2; port++)
				if (port_device(port) && ![port_device(port) isEqualToString:now[port]])
					set_port_device(port, nil);
			for (int port = 0; port < 2; port++)
				if (now[port] && ![now[port] isEqualToString:port_device(port)])
					set_port_device(port, now[port]);
		}];
}

@interface MIDIMenus : NSObject <NSMenuDelegate>
@end

static NSMenu *midi_top = nil;
enum { DEVICE_MENU = 2 };		// Next to MIDI_PLAYS_TO and MIDI_LISTENS_TO

@implementation MIDIMenus
- (NSMenu *)add:(NSString *)title to:(NSMenu *)menu tag:(NSInteger)tag
{
	NSMenuItem *i = [menu addItemWithTitle:title action:nil keyEquivalent:@""];
	i.tag = tag;
	i.submenu = [[[NSMenu alloc] initWithTitle:title] autorelease];
	i.submenu.delegate = self;
	return i.submenu;
}

- (void)fillTop:(NSMenu *)menu
{
	for (int port = 0; port < 2; port++) {
		NSString *device = port_device(port);
		NSString *what = is_midi(device) ? @"MIDI" : device ? @"Serial Adapter" : @"Off";
		[self add:[NSString stringWithFormat:@"%@: %@", PORT_TITLES[port], what] to:menu tag:port * 3 + DEVICE_MENU];
		if (is_midi(device))
			for (int d = 0; d < 2; d++) {
				[self add:d == MIDI_PLAYS_TO ? @"Plays To" : @"Listens To" to:menu tag:port * 3 + d];
				menu.itemArray.lastObject.indentationLevel = 1;
			}
		[menu addItem:[NSMenuItem separatorItem]];
	}
	add_item(menu, @"Panic (Stop All Notes)", @selector(panic:), @"");
}

- (void)fillDevices:(NSMenu *)menu port:(int)port
{
	static NSString *midi_names[2] = {nil, nil};		// "midi:<name>" comes back with its name
	NSString *current = port_device(port), *other = port_device(1 - port);
	if (is_midi(current)) {
		[midi_names[port] release];
		midi_names[port] = [current copy];
	}
	__block bool listed = false;
	void (^add)(NSString *, NSString *) = ^(NSString *title, NSString *device) {
		const bool on = device ? [device isEqualToString:current] : current == nil;
		const bool taken = device && !is_midi(device) && ![device isEqualToString:@"usbserial"] && [device isEqualToString:other];
		if (taken)
			title = [title stringByAppendingFormat:@" \u2014 used by the %@", port ? @"modem port" : @"printer port"];
		NSMenuItem *i = [menu addItemWithTitle:title action:taken && !on ? nil : @selector(chooseDevice:) keyEquivalent:@""];
		i.target = self;
		i.state = on ? NSControlStateValueOn : NSControlStateValueOff;
		i.representedObject = device ? @{@"Port": @(port), @"Device": device} : @{@"Port": @(port)};
		listed |= on;
	};
	add(@"MIDI", midi_names[port] ? midi_names[port] : @"midi");
	add(@"Off", nil);
	[menu addItem:[NSMenuItem separatorItem]];
	add(@"Any USB Serial Adapter", @"usbserial");
	for (const SerialAdapter &a : SerialAdapters())
		add(a.path[0] != '/' ? @(a.name.c_str()) : [NSString stringWithFormat:@"%s (%@)", a.name.c_str(),
			[@(a.path.c_str()) stringByReplacingOccurrencesOfString:@"/dev/cu." withString:@""]], @(a.path.c_str()));
	if (!listed)
		add([current hasPrefix:@"/dev/"]
			? [[current stringByReplacingOccurrencesOfString:@"/dev/cu." withString:@""] stringByAppendingString:@" (not connected)"]
			: [current hasPrefix:@"keyspan:"]
			? [NSString stringWithFormat:@"Keyspan USA-28XG, Port %@ (not connected)", [current substringFromIndex:8]]
			: current, current);
}

// Devices can come and go, so the lists are made when they open
- (void)menuNeedsUpdate:(NSMenu *)menu
{
	if (menu == midi_top) {
		[menu removeAllItems];
		[self fillTop:menu];
		return;
	}
	const NSInteger at = [menu.supermenu indexOfItemWithSubmenu:menu];
	if (at < 0)
		return;
	const int tag = (int)[menu.supermenu itemAtIndex:at].tag;
	const int port = tag / 3, direction = tag % 3;
	[menu removeAllItems];
	if (direction == DEVICE_MENU) {
		[self fillDevices:menu port:port];
		return;
	}
	for (const MIDIHostPort &p : MIDIBridgeHostPorts(MIDIPortBridge[port], direction)) {
		NSString *name = @(p.name.c_str());
		NSMenuItem *i = [menu addItemWithTitle:p.present ? name : [name stringByAppendingString:@" (not connected)"]
			action:@selector(toggle:) keyEquivalent:@""];
		i.target = self;
		i.state = p.connected ? NSControlStateValueOn : NSControlStateValueOff;
		i.representedObject = @{@"Port": @(port), @"Direction": @(direction), @"ID": @(p.id), @"Name": name};
	}
	if (menu.numberOfItems == 0)
		[menu addItemWithTitle:@"No MIDI Devices" action:nil keyEquivalent:@""];
}

- (void)toggle:(NSMenuItem *)sender
{
	NSDictionary *c = sender.representedObject;
	MIDIBridgeConnect(MIDIPortBridge[[c[@"Port"] intValue]], [c[@"Direction"] intValue], [c[@"ID"] intValue],
		[c[@"Name"] UTF8String], sender.state != NSControlStateValueOn);
	save_midi_connections();
}

- (void)chooseDevice:(NSMenuItem *)sender
{
	if (sender.state == NSControlStateValueOn)
		return;
	const int port = [sender.representedObject[@"Port"] intValue];
	NSString *device = sender.representedObject[@"Device"];
	set_port_device(port, device);
	if (!save_port_device(port, device))
		show_alert(@"Could not save the port", @"It works until you quit.");
}
@end

static NSMenu *midi_menu(void)
{
	static MIDIMenus *delegate = [[MIDIMenus alloc] init];
	midi_top = [[NSMenu alloc] initWithTitle:@"MIDI"];
	midi_top.delegate = delegate;
	[delegate menuNeedsUpdate:midi_top];
	return midi_top;
}

/*
 *  Opening the old Mac's programs from the host (see BeigeBox/Launcher/MacApp.swift)
 */

static NSString *const OPEN_NOTIFICATION = @"io.github.brianpeat.beigebox.open";

// path is "Volume:Folder:Program"
static void open_program(NSString *path)
{
	std::vector<std::string> parts;
	for (NSString *part in [path componentsSeparatedByString:@":"]) {
		NSData *d = [part dataUsingEncoding:NSMacOSRomanStringEncoding allowLossyConversion:NO];
		if (d.length == 0)
			return;
		parts.push_back(std::string((const char *)d.bytes, d.length));
	}
	GuestFileOpen(parts);
}

void GuestFileNotFound(const std::string &name)
{
	NSString *n = [[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSMacOSRomanStringEncoding] autorelease];
#ifdef SHEEPSHAVER
	show_alert([NSString stringWithFormat:@"Could not open %@", n],
		@"Mac apps for old programs only work with a 68K Mac for now. Open it in the old Mac instead.");
	return;
#endif
	show_alert([NSString stringWithFormat:@"Could not find %@", n],
		@"It may have been moved or renamed, or its disk isn\u2019t mounted. Make a new Mac app for it in the disk browser.");
}

static void listen_for_programs(void)
{
	// Started by such an app?
	const char *first = getenv("BEIGEBOX_OPEN");
	if (first && *first)
		open_program([NSString stringWithUTF8String:first]);
	// Already running: the starter tells us
	[[NSDistributedNotificationCenter defaultCenter] addObserverForName:OPEN_NOTIFICATION object:prefs_file queue:nil
		usingBlock:^(NSNotification *note) {
			NSString *path = note.userInfo[@"path"];
			if ([path isKindOfClass:[NSString class]]) {
				BeigeBoxBringForward();
				open_program(path);
			}
		}];
}

/*
 *  Disk images opened in the host's Finder (see BeigeBox/Launcher/HostOpen.swift)
 */

static NSString *const MOUNT_NOTIFICATION = @"io.github.brianpeat.beigebox.mount";

static void mount_from_host(NSString *path)
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		@autoreleasepool {
			mount_image(path, true);
		}
	});
}

static void listen_for_images(void)
{
	// Started for one?
	const char *first = getenv("BEIGEBOX_MOUNT");
	if (first && *first)
		mount_from_host([NSString stringWithUTF8String:first]);
	[[NSDistributedNotificationCenter defaultCenter] addObserverForName:MOUNT_NOTIFICATION object:prefs_file queue:nil
		usingBlock:^(NSNotification *note) {
			NSArray *paths = note.userInfo[@"paths"];
			if (![paths isKindOfClass:[NSArray class]])
				return;
			BeigeBoxBringForward();
			for (NSString *path in paths)
				if ([path isKindOfClass:[NSString class]])
					mount_from_host(path);
		}];
}

void BeigeBoxInstallMenu(const char *prefs_path)
{
	@autoreleasepool {
		if (actions == nil)
			actions = [[BeigeBoxActions alloc] init];
		if (prefs_path && *prefs_path)
			prefs_file = [[NSString alloc] initWithUTF8String:prefs_path];
		DiskSetInsertFailedCallback(insert_failed);
		DiskSetAlreadyMountedCallback(already_mounted);
		DiskSetEjectFailedCallback(eject_failed);
		listen_for_programs();
		listen_for_images();
		watch_shared_folder();

		NSMenu *main_menu = [NSApp mainMenu];
		if (main_menu == nil || [main_menu numberOfItems] == 0)
			return;
		NSMenu *app_menu = [[main_menu itemAtIndex:0] submenu];

		// Settings: take over SDL's "Settings..."/"Preferences..." item if there is one
		if (app_menu) {
			NSMenuItem *item = nil;
			for (NSMenuItem *i in [app_menu itemArray]) {
				if ([[i keyEquivalent] isEqualToString:@","] || [[i title] hasPrefix:@"Settings"] ||
					[[i title] hasPrefix:@"Preferences"]) {
					item = i;
					break;
				}
			}
			if (item == nil) {
				item = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@","];
				NSInteger at = [app_menu numberOfItems] > 0 ? 1 : 0;
				[app_menu insertItem:[NSMenuItem separatorItem] atIndex:at];
				[app_menu insertItem:item atIndex:at + 1];
			}
			[item setTitle:@"Settings\u2026"];
			[item setKeyEquivalent:@","];
			[item setKeyEquivalentModifierMask:NSEventModifierFlagCommand];
			[item setTarget:actions];
			[item setAction:@selector(openSettings:)];
			[item setEnabled:YES];
			settings_item = item;

			NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Force Quit in the Old Mac\u2026"
				action:@selector(forceQuit:) keyEquivalent:@""];
			quit.target = actions;
			[app_menu insertItem:quit atIndex:[app_menu indexOfItem:item] + 1];
			NSMenuItem *restart = [[NSMenuItem alloc] initWithTitle:@"Force the Old Mac to Restart\u2026"
				action:@selector(forceRestart:) keyEquivalent:@""];
			restart.target = actions;
			[app_menu insertItem:restart atIndex:[app_menu indexOfItem:quit] + 1];
			NSMenuItem *off = [[NSMenuItem alloc] initWithTitle:@"Force the Old Mac to Shut Down\u2026"
				action:@selector(forceShutDown:) keyEquivalent:@""];
			off.target = actions;
			[app_menu insertItem:off atIndex:[app_menu indexOfItem:restart] + 1];

			NSMenuItem *internet = [[NSMenuItem alloc] initWithTitle:@"Internet Setup Guide\u2026"
				action:@selector(openInternetGuide:) keyEquivalent:@""];
			internet.target = actions;
			[app_menu insertItem:internet atIndex:[app_menu indexOfItem:item] + 1];
		}

		// Disks menu (no key equivalents: Command keys belong to the emulated Mac)
		if ([main_menu indexOfItemWithTitle:@"Disks"] < 0) {
			NSMenu *disks = [[NSMenu alloc] initWithTitle:@"Disks"];
			add_item(disks, @"Mount Disk Image\u2026", @selector(mountImage:), @"");
			add_item(disks, @"Open Shared Folder", @selector(openShared:), @"");
			[disks addItem:[NSMenuItem separatorItem]];
			add_item(disks, @"Show Beige Box Launcher", @selector(showLauncher:), @"");
			NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Disks" action:nil keyEquivalent:@""];
			top.submenu = disks;
			static DisksMenuDelegate *disks_delegate = [[DisksMenuDelegate alloc] init];
			disks.delegate = disks_delegate;
			[main_menu insertItem:top atIndex:MIN((NSInteger)1, [main_menu numberOfItems])];

			NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
			add_item(view, @"Coherence", @selector(toggleCoherence:), @"");
#ifndef SHEEPSHAVER		// These change the old Mac's 68K code
			add_item(view, @"Drive Icons on the Desktop in Coherence", @selector(toggleDriveIcons:), @"");
			add_item(view, @"Old Menus in the Mac Menu Bar in Coherence", @selector(toggleHostMenus:), @"");
			[view addItem:[NSMenuItem separatorItem]];
			NSMenu *look = [[NSMenu alloc] initWithTitle:@"OS X Windows"];
			add_item(look, @"Off", @selector(chooseLook:), @"").tag = LOOK_OFF;
			add_item(look, @"Only in Coherence", @selector(chooseLook:), @"").tag = LOOK_COHERENCE;
			add_item(look, @"Always", @selector(chooseLook:), @"").tag = LOOK_ALWAYS;
			NSMenuItem *look_item = [[NSMenuItem alloc] initWithTitle:@"OS X Windows" action:nil keyEquivalent:@""];
			look_item.submenu = look;
			[view addItem:look_item];
			add_item(view, @"Menus Stay Open After a Click", @selector(toggleMenusStayOpen:), @"");
#endif
			top = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
			top.submenu = view;
			[main_menu insertItem:top atIndex:MIN((NSInteger)2, [main_menu numberOfItems])];

			top = [[NSMenuItem alloc] initWithTitle:@"Printing" action:nil keyEquivalent:@""];
			top.submenu = HostPrintingMenu();
			[main_menu insertItem:top atIndex:MIN((NSInteger)3, [main_menu numberOfItems])];

			for (int port = 0; port < 2; port++)
				load_midi_connections(port);
			listen_for_port_changes();
			top = [[NSMenuItem alloc] initWithTitle:@"MIDI" action:nil keyEquivalent:@""];
			top.submenu = midi_menu();
			[main_menu insertItem:top atIndex:MIN((NSInteger)4, [main_menu numberOfItems])];
		}
	}

	// AppKit or SDL may add their own "Settings..." item after this point; drop extras
	for (double delay : {0.5, 2.0}) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			NSMenu *app_menu = [[[NSApp mainMenu] itemAtIndex:0] submenu];
			for (NSMenuItem *i in [[app_menu itemArray] copy]) {
				if (i != settings_item && ([[i title] hasPrefix:@"Settings"] || [[i title] hasPrefix:@"Preferences"]))
					[app_menu removeItem:i];
			}
		});
	}
}


/*
 *  Title bar buttons
 */

static NSButton *titlebar_button(NSString *symbol, NSString *tip, SEL action)
{
	NSImage *img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip];
	NSButton *b = [NSButton buttonWithImage:img target:actions action:action];
	b.bordered = NO;
	b.toolTip = tip;
	b.imageScaling = NSImageScaleProportionallyDown;
	[b.widthAnchor constraintEqualToConstant:26].active = YES;
	[b.heightAnchor constraintEqualToConstant:22].active = YES;
	return b;
}

/*
 *  MIDI: a light for each direction and a button that stops all notes. They show
 *  up when the old Mac first uses MIDI, in the title bar, or in the menu bar in
 *  Coherence mode (where there is no title bar).
 */

static bool midi_lit[2] = {false, false};		// Out, in

static void draw_midi_light(NSString *label, NSColor *text, bool lit, NSColor *color, CGFloat x, CGFloat height)
{
	NSDictionary *a = @{NSFontAttributeName: [NSFont systemFontOfSize:9 weight:NSFontWeightMedium],
		NSForegroundColorAttributeName: text};
	const NSSize size = [label sizeWithAttributes:a];
	[label drawAtPoint:NSMakePoint(x, (height - size.height) / 2) withAttributes:a];
	const NSRect r = NSMakeRect(x + size.width + 3, (height - 7) / 2, 7, 7);
	NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:r];
	[(lit ? color : [text colorWithAlphaComponent:0.25]) setFill];
	[dot fill];
}

static const CGFloat MIDI_LIGHTS_WIDTH = 60;

static void draw_midi_lights(NSColor *text, CGFloat height)
{
	draw_midi_light(@"IN", text, midi_lit[1], [NSColor systemGreenColor], 2, height);
	draw_midi_light(@"OUT", text, midi_lit[0], [NSColor systemOrangeColor], 27, height);
}

@interface MIDILights : NSView
@end

@implementation MIDILights
- (NSSize)intrinsicContentSize
{
	return NSMakeSize(MIDI_LIGHTS_WIDTH, 22);
}

- (void)drawRect:(NSRect)dirty
{
	draw_midi_lights([NSColor secondaryLabelColor], self.bounds.size.height);
}

- (BOOL)mouseDownCanMoveWindow
{
	return YES;
}

- (BOOL)isAccessibilityElement
{
	return YES;
}

- (NSString *)accessibilityLabel
{
	return @"MIDI activity";
}
@end

static MIDILights *midi_lights = nil;		// In the title bar
static NSStatusItem *midi_status = nil;		// In the menu bar
static bool midi_buttons_shown = false;

static NSArray<NSView *> *midi_buttons(void)
{
	[midi_lights release];
	midi_lights = [[MIDILights alloc] initWithFrame:NSMakeRect(0, 0, MIDI_LIGHTS_WIDTH, 22)];
	midi_lights.toolTip = @"MIDI coming into and going out of the old Mac";
	[midi_lights setAccessibilityRole:NSAccessibilityImageRole];
	NSButton *b = [NSButton buttonWithTitle:@"Panic" target:actions action:@selector(panic:)];
	b.controlSize = NSControlSizeSmall;
	b.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
	b.toolTip = @"Stop all MIDI notes, even if the old Mac has crashed";
	b.refusesFirstResponder = YES;		// Or the space bar would press it
	NSTextField *label = [NSTextField labelWithString:@"MIDI"];
	label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
	label.textColor = [NSColor secondaryLabelColor];
	return @[label, midi_lights, b];
}

static NSImage *midi_status_image(void)
{
	NSImage *stop = [NSImage imageWithSystemSymbolName:@"stop.circle" accessibilityDescription:nil];
	return [NSImage imageWithSize:NSMakeSize(MIDI_LIGHTS_WIDTH + 18, 18) flipped:NO drawingHandler:^BOOL(NSRect r) {
		NSColor *text = [NSColor labelColor];
		draw_midi_lights(text, r.size.height);
		const NSRect at = NSMakeRect(MIDI_LIGHTS_WIDTH + 2, 2, 14, 14);
		[stop drawInRect:at];
		[text set];
		NSRectFillUsingOperation(at, NSCompositingOperationSourceIn);
		return YES;
	}];
}

static void show_midi_status(bool on)
{
	if (on == (midi_status != nil))
		return;
	if (on) {
		midi_status = [[[NSStatusBar systemStatusBar] statusItemWithLength:MIDI_LIGHTS_WIDTH + 26] retain];
		midi_status.button.target = actions;
		midi_status.button.action = @selector(panic:);
		midi_status.button.toolTip = @"MIDI Panic: click to stop all MIDI notes, even if the old Mac has crashed";
		midi_status.button.image = midi_status_image();
		[midi_status.button setAccessibilityLabel:@"MIDI Panic"];
	} else {
		[[NSStatusBar systemStatusBar] removeStatusItem:midi_status];
		[midi_status release];
		midi_status = nil;
	}
}

static void add_titlebar_buttons(NSWindow *w);
static void remove_titlebar_buttons(NSWindow *w);

// Called 60 times a second
void BeigeBoxMIDITick(bool coherence)
{
	if (!MIDISeen())
		return;
	@autoreleasepool {
		static unsigned count[2] = {0, 0};
		static NSTimeInterval changed[2] = {0, 0};
		const NSTimeInterval t = [NSProcessInfo processInfo].systemUptime;
		const unsigned now[2] = {MIDICountOut(), MIDICountIn()};
		bool redraw = false;
		for (int i = 0; i < 2; i++) {
			if (now[i] != count[i]) {
				count[i] = now[i];
				changed[i] = t;
			}
			const bool lit = t - changed[i] < 0.12;
			redraw |= lit != midi_lit[i];
			midi_lit[i] = lit;
		}
		if (!midi_buttons_shown) {
			midi_buttons_shown = true;
			if (emulator_window && !coherence_window && (emulator_window.styleMask & NSWindowStyleMaskTitled)) {
				remove_titlebar_buttons(emulator_window);
				add_titlebar_buttons(emulator_window);
			}
		}
		show_midi_status(coherence);
		if (redraw) {
			midi_lights.needsDisplay = YES;
			if (midi_status)
				midi_status.button.image = midi_status_image();
		}
	}
}

/*
 *  Window position: the top left corner is saved for each prefs file, so each
 *  machine opens where it was. The emulator makes a new window when the screen
 *  size changes, so this also keeps the window in place then.
 */

static id move_observer = nil;

extern std::string UserPrefsPath;	// from prefs_unix.cpp (set before the window is made)

static NSString *position_key(void)
{
	NSString *path = UserPrefsPath.empty() ? @"default" : [NSString stringWithUTF8String:UserPrefsPath.c_str()];
	return [@"WindowTopLeft " stringByAppendingString:path];
}

static void restore_position(NSWindow *w)
{
	if (w.styleMask & NSWindowStyleMaskFullScreen)
		return;
	NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:position_key()];
	if (saved) {
		NSPoint top_left = NSPointFromString(saved);
		NSRect frame = w.frame;
		frame.origin = NSMakePoint(top_left.x, top_left.y - frame.size.height);
		// Only if the title bar ends up on a screen
		NSRect title_bar = NSMakeRect(frame.origin.x + 40, NSMaxY(frame) - 24, MAX(frame.size.width - 80, 20), 20);
		for (NSScreen *screen in [NSScreen screens]) {
			if (NSIntersectsRect(screen.visibleFrame, title_bar)) {
				[w setFrameTopLeftPoint:top_left];
				return;
			}
		}
	}
	[w center];
}

static void watch_position(NSWindow *w)
{
	if (move_observer) {
		[[NSNotificationCenter defaultCenter] removeObserver:move_observer];
		[move_observer release];
	}
	move_observer = [[[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidMoveNotification
		object:w queue:nil usingBlock:^(NSNotification *note) {
			NSWindow *win = (NSWindow *)note.object;
			if (win == nil || coherence_window || (win.styleMask & NSWindowStyleMaskFullScreen) || !win.visible)
				return;
			NSPoint top_left = NSMakePoint(NSMinX(win.frame), NSMaxY(win.frame));
			[[NSUserDefaults standardUserDefaults] setObject:NSStringFromPoint(top_left) forKey:position_key()];
		}] retain];
}

/*
 *  Coherence mode
 */

// SDL makes its layers opaque, on a black background it puts back whenever the
// view is redrawn, so this is also called for every frame
static void set_view_opaque(NSView *v, bool opaque)
{
	CALayer *layer = v.layer;
	if (layer.opaque != opaque)
		layer.opaque = opaque;
	const bool has_background = layer.backgroundColor != NULL && CGColorGetAlpha(layer.backgroundColor) > 0;
	if (has_background != opaque)
		layer.backgroundColor = opaque ? CGColorGetConstantColor(kCGColorBlack) : CGColorGetConstantColor(kCGColorClear);
	for (NSView *s in v.subviews)
		set_view_opaque(s, opaque);
}

void BeigeBoxKeepSeeThrough(void)
{
	@autoreleasepool {
		set_view_opaque(emulator_window.contentView, false);
	}
}

void BeigeBoxSetCoherenceWindow(bool on)
{
	@autoreleasepool {
		NSWindow *w = emulator_window;
		if (w == nil)
			return;
		coherence_window = on;
		if (!(w.styleMask & NSWindowStyleMaskTitled)) {
			// No title bar, and asking about its buttons is an error
		} else if (on) {
			// A window without a title bar can't have buttons in it
			remove_titlebar_buttons(w);
		} else
			add_titlebar_buttons(w);
		w.opaque = !on;
		w.backgroundColor = on ? [NSColor clearColor] : [NSColor windowBackgroundColor];
		w.hasShadow = !on;
		set_view_opaque(w.contentView, !on);
	}
}

void BeigeBoxSetClickThrough(bool on)
{
	emulator_window.ignoresMouseEvents = on;
}

void BeigeBoxUpdateDriveIcons(bool show)
{
	if (show)
		DriveIconsUpdate(emulator_window);
	else
		DriveIconsRemove();
}

void BeigeBoxBringForward(void)
{
	[NSApp activateIgnoringOtherApps:YES];
	[emulator_window makeKeyAndOrderFront:nil];
}

std::string BeigeBoxSoundOutput(void)
{
	@autoreleasepool {
		NSString *name = [[NSUserDefaults standardUserDefaults] stringForKey:@"SoundOutput"];
		return name ? name.UTF8String : "";
	}
}

void BeigeBoxBeep(void)
{
	NSBeep();
}

void BeigeBoxWindowCreated(void *nswindow)
{
	@autoreleasepool {
		NSWindow *w = (__bridge NSWindow *)nswindow;
		if (w == nil)
			return;
		if (actions == nil)
			actions = [[BeigeBoxActions alloc] init];
		if (w != emulator_window) {
			restore_position(w);
			watch_position(w);
		}
		[w retain];
		[emulator_window release];
		emulator_window = w;
		add_titlebar_buttons(w);
	}
}

static void remove_titlebar_buttons(NSWindow *w)
{
	for (NSInteger i = (NSInteger)w.titlebarAccessoryViewControllers.count - 1; i >= 0; i--)
		[w removeTitlebarAccessoryViewControllerAtIndex:i];
}

static void add_titlebar_buttons(NSWindow *w)
{
	if (!(w.styleMask & NSWindowStyleMaskTitled))
		return;		// Full screen: it can't have any, and asking is an error
	@autoreleasepool {
		for (NSTitlebarAccessoryViewController *c in w.titlebarAccessoryViewControllers)
			if ([c.identifier isEqualToString:@"beigebox"])
				return;

		NSArray<NSView *> *views = @[
			titlebar_button(@"externaldrive.badge.plus", @"Mount Disk Image", @selector(mountImage:)),
			titlebar_button(@"folder", @"Open Shared Folder", @selector(openShared:)),
			titlebar_button(@"gearshape", @"Settings", @selector(openSettings:)),
		];
		if (midi_buttons_shown)
			views = [midi_buttons() arrayByAddingObjectsFromArray:views];
		NSStackView *stack = [NSStackView stackViewWithViews:views];
		stack.spacing = 4;
		if (midi_buttons_shown)
			[stack setCustomSpacing:28 afterView:views[2]];		// Set the MIDI things apart
		stack.edgeInsets = NSEdgeInsetsMake(0, 0, 0, 8);
		NSTitlebarAccessoryViewController *acc = [[NSTitlebarAccessoryViewController alloc] init];
		acc.identifier = @"beigebox";
		acc.view = stack;
		[stack setFrameSize:stack.fittingSize];
		acc.layoutAttribute = NSLayoutAttributeTrailing;
		[w addTitlebarAccessoryViewController:acc];
	}
}
