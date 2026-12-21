/*
 *  midimac_menu.mm - "Settings..." item in Midi Mac's application menu (macOS)
 *
 *  Midi Mac (Basilisk II) is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  The item opens "Midi Mac Settings.app" from the bundle's Resources folder on
 *  the prefs file this emulator was started with. Settings take effect the next
 *  time Midi Mac starts.
 */

#import <Cocoa/Cocoa.h>
#include <mach-o/dyld.h>
#include <string>

#include "midimac_menu.h"

static NSString *prefs_file = nil;

@interface MidiMacMenuTarget : NSObject
- (void)openSettings:(id)sender;
@end

@implementation MidiMacMenuTarget
- (void)openSettings:(id)sender
{
	char exe[4096];
	uint32_t size = sizeof(exe);
	if (_NSGetExecutablePath(exe, &size) != 0)
		return;
	NSString *macos = [[NSString stringWithUTF8String:exe] stringByDeletingLastPathComponent];
	NSString *helper = [[[macos stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"Resources"]
		stringByAppendingPathComponent:@"Midi Mac Settings.app"];
	if (![[NSFileManager defaultManager] fileExistsAtPath:helper]) {
		NSBeep();
		return;
	}
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	config.arguments = @[prefs_file, @"--running"];
	config.activates = YES;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:helper]
										  configuration:config
									  completionHandler:nil];
}
@end

static MidiMacMenuTarget *menu_target = nil;
static NSMenuItem *settings_item = nil;

void MidiMacInstallMenu(const char *prefs_path)
{
	if (prefs_path == NULL || *prefs_path == 0)
		return;
	@autoreleasepool {
		prefs_file = [[NSString alloc] initWithUTF8String:prefs_path];
		if (menu_target == nil)
			menu_target = [[MidiMacMenuTarget alloc] init];

		NSMenu *main_menu = [NSApp mainMenu];
		if (main_menu == nil || [main_menu numberOfItems] == 0)
			return;
		NSMenu *app_menu = [[main_menu itemAtIndex:0] submenu];
		if (app_menu == nil)
			return;

		// Take over SDL's "Settings..."/"Preferences..." item if it made one, else add our own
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
		[item setTarget:menu_target];
		[item setAction:@selector(openSettings:)];
		[item setEnabled:YES];
		settings_item = item;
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
