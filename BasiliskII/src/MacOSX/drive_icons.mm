/*
 *  drive_icons.mm - The old Mac's drives as icons on the host's desktop
 *
 *  Each icon is a small window just above the host's own desktop icons. They open
 *  in the old Mac's Finder, or from their menu on the host: disks in the disk
 *  browser, the shared folder in the Finder.
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 */

#import <Cocoa/Cocoa.h>
#include <string>
#include <vector>

#include "sysdeps.h"
#include "guest_drives.h"
#include "beigebox_ui.h"
#include "drive_icons.h"

static NSString *const ENABLED_KEY = @"CoherenceDriveIcons";
static const CGFloat ICON_SIZE = 64, BADGE_SIZE = 26, WIDTH = 120, HEIGHT = 104, MARGIN = 16;

bool DriveIconsEnabled(void)
{
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	return [defaults objectForKey:ENABLED_KEY] == nil || [defaults boolForKey:ENABLED_KEY];
}

void DriveIconsSetEnabled(bool on)
{
	[[NSUserDefaults standardUserDefaults] setBool:on forKey:ENABLED_KEY];
}


/*
 *  One icon
 */

@interface DriveIconView : NSView {
	guest_drive _drive;
	NSString *_name, *_path;
	NSImage *_icon;
	BOOL _shared, _selected, _dropping;
	NSPoint _grabbed;		// Where in the window the mouse went down
}
- (instancetype)initWithDrive:(const guest_drive &)drive name:(NSString *)name path:(NSString *)path;
- (NSString *)positionKey;
@end

@implementation DriveIconView

- (instancetype)initWithDrive:(const guest_drive &)drive name:(NSString *)name path:(NSString *)path
{
	self = [super initWithFrame:NSMakeRect(0, 0, WIDTH, HEIGHT)];
	if (self) {
		_drive = drive;
		_name = [name copy];
		_path = [path copy];
		_shared = drive.shared;
		const OSType type = _shared ? 'srvr' : 'hdsk';	// The system's file server and hard disk icons
		_icon = [[[NSWorkspace sharedWorkspace] iconForFileType:NSFileTypeForHFSTypeCode(type)] retain];
		self.toolTip = @"Double-click to open in the old Mac";
		if (_shared)
			[self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
		self.accessibilityElement = YES;
		self.accessibilityRole = NSAccessibilityButtonRole;
		self.accessibilityLabel = name;
	}
	return self;
}

- (void)dealloc
{
	[_name release];
	[_path release];
	[_icon release];
	[super dealloc];
}

- (NSString *)positionKey
{
	return [NSString stringWithFormat:@"DriveIcon %@", _path];
}

- (void)drawRect:(NSRect)dirty
{
	const NSRect icon = NSMakeRect((WIDTH - ICON_SIZE) / 2, HEIGHT - ICON_SIZE - 4, ICON_SIZE, ICON_SIZE);
	if (_selected || _dropping) {
		[[NSColor colorWithWhite:0 alpha:0.3] setFill];
		[[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(icon, -4, -4) xRadius:8 yRadius:8] fill];
	}
	[_icon drawInRect:icon];
	// Beige Box's own icon in the corner tells it from the host's drives
	[[NSApp applicationIconImage] drawInRect:NSMakeRect(NSMaxX(icon) - BADGE_SIZE + 4, NSMinY(icon) - 2,
														BADGE_SIZE, BADGE_SIZE)];

	NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
	style.alignment = NSTextAlignmentCenter;
	style.lineBreakMode = NSLineBreakByTruncatingMiddle;
	NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
	shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.8];
	shadow.shadowBlurRadius = 3;
	shadow.shadowOffset = NSMakeSize(0, -1);
	NSDictionary *attributes = @{
		NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
		NSForegroundColorAttributeName: [NSColor whiteColor],
		NSParagraphStyleAttributeName: style,
		NSShadowAttributeName: shadow,
	};
	const CGFloat width = MIN(ceil([_name sizeWithAttributes:attributes].width) + 12, WIDTH);
	const NSRect label = NSMakeRect((WIDTH - width) / 2, 8, width, 18);
	if (_selected) {
		[[NSColor selectedContentBackgroundColor] setFill];
		[[NSBezierPath bezierPathWithRoundedRect:label xRadius:4 yRadius:4] fill];
	}
	[_name drawInRect:NSInsetRect(label, 2, 1) withAttributes:attributes];
}

- (void)setSelected:(BOOL)selected
{
	_selected = selected;
	self.needsDisplay = YES;
}

- (void)open
{
	GuestDriveOpen(_drive);
	BeigeBoxBringForward();
}

- (void)openOnHost
{
	if (_shared)
		[[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:_path]];
	else
		BeigeBoxBrowseDisk(_path.fileSystemRepresentation);
}

- (BOOL)accessibilityPerformPress
{
	[self open];
	return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
	return YES;
}

- (void)mouseDown:(NSEvent *)event
{
	[self.window makeKeyWindow];	// To notice when something else is clicked
	[self setSelected:YES];
	_grabbed = event.locationInWindow;
	if (event.clickCount == 2)
		[self open];
}

- (void)mouseDragged:(NSEvent *)event
{
	const NSPoint mouse = [NSEvent mouseLocation];
	[self.window setFrameOrigin:NSMakePoint(mouse.x - _grabbed.x, mouse.y - _grabbed.y)];
}

- (void)mouseUp:(NSEvent *)event
{
	[[NSUserDefaults standardUserDefaults] setObject:NSStringFromPoint(self.window.frame.origin)
											  forKey:[self positionKey]];
}

- (NSMenu *)menuForEvent:(NSEvent *)event
{
	[self setSelected:YES];
	NSMenu *menu = [[[NSMenu alloc] init] autorelease];
	[menu addItemWithTitle:@"Open in the Old Mac" action:@selector(open) keyEquivalent:@""].target = self;
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:_shared ? @"Open Shared Folder in Finder" : @"Browse Disk" action:@selector(openOnHost) keyEquivalent:@""].target = self;
	if (!_shared)
		[menu addItemWithTitle:@"Show Disk Image in Finder" action:@selector(showInFinder) keyEquivalent:@""].target = self;
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:@"Use the Old Mac\u2019s Drive Icons" action:@selector(useOldIcons) keyEquivalent:@""].target = self;
	return menu;
}

- (void)showInFinder
{
	[[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:_path]]];
}

- (void)useOldIcons
{
	DriveIconsSetEnabled(false);
}

// Files dropped on the shared folder's icon are copied into it

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
	_dropping = YES;
	self.needsDisplay = YES;
	return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)info
{
	_dropping = NO;
	self.needsDisplay = YES;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
	[self draggingExited:info];
	NSArray *urls = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
		options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
	for (NSURL *u in urls)
		BeigeBoxCopyToShared(u.fileSystemRepresentation);
	return urls.count > 0;
}
@end


// A window that can notice clicks without bringing the whole app forward
@interface DriveIconPanel : NSPanel
@end

@implementation DriveIconPanel
- (BOOL)canBecomeKeyWindow
{
	return YES;
}

- (void)resignKeyWindow
{
	[super resignKeyWindow];
	[(DriveIconView *)self.contentView setSelected:NO];
}
@end


/*
 *  All of them
 */

struct shown_icon {
	guest_drive drive;
	DriveIconPanel *panel;
};
static std::vector<shown_icon> shown;
static int shown_changes = -1;		// GuestDrivesChanges() they were made for

static void close_icon(const shown_icon &i)
{
	[i.panel orderOut:nil];
	[i.panel release];
}

void DriveIconsRemove(void)
{
	@autoreleasepool {
		for (size_t i = 0; i < shown.size(); i++)
			close_icon(shown[i]);
		shown.clear();
		shown_changes = -1;
	}
}

// Where it was left, or the first free place going up from the bottom left corner
static NSPoint icon_origin(NSString *key, NSScreen *screen)
{
	NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:key];
	if (saved) {
		const NSPoint p = NSPointFromString(saved);
		for (NSScreen *s in [NSScreen screens])
			if (NSPointInRect(NSMakePoint(p.x + WIDTH / 2, p.y + HEIGHT / 2), s.visibleFrame))
				return p;
	}
	const NSRect area = screen.visibleFrame;
	NSRect place = NSMakeRect(NSMinX(area) + MARGIN, NSMinY(area) + MARGIN, WIDTH, HEIGHT);
	for (size_t i = 0; i < shown.size(); i++) {
		if (NSIntersectsRect(shown[i].panel.frame, place)) {
			place.origin.y = NSMaxY(shown[i].panel.frame) + 8;
			i = (size_t)-1;		// Look at all of them again
			if (NSMaxY(place) > NSMaxY(area))
				break;
		}
	}
	return place.origin;
}

static DriveIconPanel *new_icon(const guest_drive &d, NSScreen *screen)
{
	NSString *name = [[[NSString alloc] initWithBytes:d.name.data() length:d.name.size()
											 encoding:NSMacOSRomanStringEncoding] autorelease];
	NSString *path = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:d.path.data() length:d.path.size()];
	DriveIconView *view = [[[DriveIconView alloc] initWithDrive:d name:name path:path] autorelease];
	DriveIconPanel *p = [[DriveIconPanel alloc]
		initWithContentRect:view.frame
				  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
					backing:NSBackingStoreBuffered defer:NO];
	p.releasedWhenClosed = NO;
	p.opaque = NO;
	p.backgroundColor = [NSColor clearColor];
	p.hasShadow = NO;
	p.hidesOnDeactivate = NO;
	p.level = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) + 1;
	p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
		NSWindowCollectionBehaviorIgnoresCycle;
	p.title = name;
	p.contentView = view;
	[p setFrameOrigin:icon_origin([view positionKey], screen)];
	[p orderFrontRegardless];
	return p;
}

void DriveIconsUpdate(void *nswindow)
{
	if (shown_changes == GuestDrivesChanges())
		return;
	shown_changes = GuestDrivesChanges();

	@autoreleasepool {
		const std::vector<guest_drive> &drives = GuestDrives();
		// Take away the ones that are gone, keep the ones still there
		std::vector<shown_icon> keep;
		for (size_t i = 0; i < shown.size(); i++) {
			bool found = false;
			for (size_t j = 0; j < drives.size(); j++)
				found = found || (drives[j] == shown[i].drive);
			if (found)
				keep.push_back(shown[i]);
			else
				close_icon(shown[i]);
		}
		shown.swap(keep);

		NSScreen *screen = ((NSWindow *)nswindow).screen ?: [NSScreen mainScreen];
		for (size_t j = 0; j < drives.size(); j++) {
			bool found = false;
			for (size_t i = 0; i < shown.size(); i++)
				found = found || (drives[j] == shown[i].drive);
			if (!found) {
				const shown_icon icon = {drives[j], new_icon(drives[j], screen)};
				shown.push_back(icon);
			}
		}
	}
}
