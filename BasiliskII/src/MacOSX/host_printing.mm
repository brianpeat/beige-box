/*
 *  host_printing.mm - Beige Box: printing from the old Mac
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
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
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

/*
 *  The old Mac's printer driver saves what it prints in the folder "Print" on the Shared
 *  disk: PrintToPDF makes PDF files, LaserWriter 8 makes PostScript files (Destination:
 *  File). When a file is complete, we take it from there and give it to the launcher
 *  app (BeigeBox/Launcher/PrintJob.swift), which saves it as a PDF, shows the host's print
 *  window or sends it to a printer.
 *
 *  Some programs (Deluxe Music) print every page as a document of its own. Those
 *  pages are kept until the program has finished printing, and joined.
 */

#import <Cocoa/Cocoa.h>
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <string>

#include "sysdeps.h"
#include "guest_printing.h"
#include "host_printing.h"

static NSString *const ACTION_KEY = @"PrintAction";		// "off", "pdf" (the default), "window" or "printer"
static NSString *const PRINTER_KEY = @"PrintPrinter";	// The printer's name, for "printer"

static NSString *print_folder = nil;		// "Print" on the Shared disk, or nil

static NSString *print_action(void)
{
	NSString *a = [[NSUserDefaults standardUserDefaults] stringForKey:ACTION_KEY];
	return [@[@"off", @"window", @"printer"] containsObject:a ?: @""] ? a : @"pdf";
}


/*
 *  Finished files
 */

@interface PrintedFile : NSObject
@property (copy) NSString *path;
@property (copy) NSString *title;
@property off_t size;
@property int steady;			// Seconds since it last grew
@property bool complete;
@property int pages;
@end
@implementation PrintedFile
- (void)dealloc
{
	[_path release];
	[_title release];
	[super dealloc];
}
@end

static NSMutableDictionary<NSString *, PrintedFile *> *files = nil;		// In the folder, by path
static NSMutableArray<PrintedFile *> *pages = nil;						// Complete, waiting for more pages
static NSString *printing_title = nil;

static bool is_postscript(NSString *path)
{
	return [path.pathExtension caseInsensitiveCompare:@"ps"] == NSOrderedSame;
}

// Has it been written to its end?
static bool has_end(NSString *path)
{
	NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
	const unsigned long long size = [f seekToEndOfFile];
	[f seekToFileOffset:size > 1024 ? size - 1024 : 0];
	NSData *end = [f readDataToEndOfFile];
	[f closeFile];
	return [end rangeOfData:[NSData dataWithBytes:"%%EOF" length:5] options:0
					  range:NSMakeRange(0, end.length)].location != NSNotFound;
}

static int count_pages(NSString *path)
{
	if (is_postscript(path)) {
		NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
		NSData *key = [NSData dataWithBytes:"%%Pages: " length:9];
		NSRange all = NSMakeRange(0, d.length), r = [d rangeOfData:key options:0 range:all];
		int n = 0;
		if (r.location != NSNotFound) {
			for (NSUInteger i = NSMaxRange(r); i < d.length && n < 100000; i++) {
				const char c = ((const char *)d.bytes)[i];
				if (c < '0' || c > '9')
					break;
				n = n * 10 + c - '0';
			}
			if (n == 0 && NSMaxRange(r) < d.length && ((const char *)d.bytes)[NSMaxRange(r)] == '(')	// "(atend)"
				n = 2;		// Not known: never joined
		}
		return n;
	}
	CGPDFDocumentRef doc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path]);
	const int n = doc ? (int)CGPDFDocumentGetNumberOfPages(doc) : 0;
	CGPDFDocumentRelease(doc);
	return n;
}

static NSString *launcher_program(void)
{
	char exe[4096];
	uint32_t size = sizeof(exe);
	if (_NSGetExecutablePath(exe, &size) != 0)
		return nil;
	NSString *macos = [[NSString stringWithUTF8String:exe] stringByDeletingLastPathComponent];
	return [[macos stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"Resources/Beige Box Launcher.app"];
}

// Give files that are one document to the launcher app
static void hand_over(NSArray<PrintedFile *> *job)
{
	if (job.count == 0)
		return;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *app = launcher_program();
	if (app == nil || ![fm fileExistsAtPath:app]) {
		NSLog(@"Beige Box: can't print without the launcher app; the files stay in %@", print_folder);
		return;
	}
	// Out of the old Mac's sight, so that nothing changes them
	NSString *temp = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[@"BeigeBoxPrint-" stringByAppendingString:[NSUUID UUID].UUIDString]];
	if (![fm createDirectoryAtPath:temp withIntermediateDirectories:YES attributes:nil error:nil])
		return;
	NSMutableArray *args = [NSMutableArray arrayWithObjects:@"--print-job", print_action(),
		[[NSUserDefaults standardUserDefaults] stringForKey:PRINTER_KEY] ?: @"", job[0].title,
		[print_folder stringByAppendingPathComponent:@"Finished"], temp, nil];
	int n = 0;
	for (PrintedFile *f in job) {
		NSString *to = [temp stringByAppendingPathComponent:
			[NSString stringWithFormat:@"%04d.%@", n++, is_postscript(f.path) ? @"ps" : @"pdf"]];
		if ([fm moveItemAtPath:f.path toPath:to error:nil])
			[args addObject:to];
	}
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	config.arguments = args;
	config.activates = ![print_action() isEqualToString:@"printer"];
	config.createsNewApplicationInstance = YES;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:app]
										  configuration:config
									  completionHandler:^(NSRunningApplication *, NSError *error) {
		if (error)
			NSLog(@"Beige Box: can't start the launcher app to print (%@); the files are in %@", error, temp);
	}];
}

static void hand_over_pages(void)
{
	NSArray *job = [[pages copy] autorelease];
	[pages removeAllObjects];
	hand_over(job);
}

// A name for the document. PrintToPDF doesn't always know one
static NSString *document_title(NSString *path)
{
	NSString *name = path.lastPathComponent.stringByDeletingPathExtension;
	if ([name hasPrefix:@"Untitled"] && printing_title.length)
		return printing_title;
	return name;
}

static void look_at_files(bool printing)
{
	NSFileManager *fm = [NSFileManager defaultManager];
	NSMutableSet *gone = [NSMutableSet setWithArray:files.allKeys];
	NSArray *names = [[fm contentsOfDirectoryAtPath:print_folder error:nil]
		sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
	for (NSString *name in names) {
		NSString *ext = name.pathExtension.lowercaseString;
		if ([name hasPrefix:@"."] || !([ext isEqualToString:@"pdf"] || [ext isEqualToString:@"ps"]))
			continue;
		NSString *path = [print_folder stringByAppendingPathComponent:name];
		struct stat st;
		if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode))
			continue;
		[gone removeObject:path];
		PrintedFile *f = files[path];
		if (f == nil) {
			f = [[[PrintedFile alloc] init] autorelease];
			f.path = path;
			f.size = -1;
			files[path] = f;
		}
		if (f.title == nil || !f.complete)
			f.title = document_title(path);
		if (f.complete)
			continue;
		if (f.size != st.st_size) {
			f.size = st.st_size;
			f.steady = 0;
			continue;
		}
		if (++f.steady < 1 || !has_end(path))
			continue;
		f.complete = true;
		f.pages = count_pages(path);
		PrintedFile *last = pages.lastObject;
		if (last && (f.pages != 1 || ![last.title isEqualToString:f.title] || is_postscript(last.path) != is_postscript(path)))
			hand_over_pages();
		[pages addObject:f];
		if (f.pages != 1)
			hand_over_pages();
	}
	for (NSString *path in gone)
		[files removeObjectForKey:path];
	if (!printing)
		hand_over_pages();
}

void HostPrintingTick(const char *shared_folder)
{
	static int ticks = 0, idle = 0;
	std::string title, program;
	// Other programs get their turn between the pages, so look more often than at the files
	if (++ticks % 6)
		return;
	@autoreleasepool {
		if (GuestIsPrinting(title, program)) {
			idle = 0;
			if (title.empty())
				title = program;
			NSString *t = [[[NSString alloc] initWithBytes:title.data() length:title.size()
												  encoding:NSMacOSRomanStringEncoding] autorelease];
			if (t.length && ![t isEqualToString:printing_title]) {
				[printing_title release];
				printing_title = [t copy];
			}
		} else if (idle < 1000)
			idle++;
		if (ticks < 60)
			return;
		ticks = 0;

		if ([print_action() isEqualToString:@"off"] || shared_folder == NULL || *shared_folder == 0) {
			if (pages.count)
				hand_over_pages();
			[print_folder release];
			print_folder = nil;
			return;
		}
		if (print_folder == nil) {
			print_folder = [[[NSString stringWithUTF8String:shared_folder] stringByAppendingPathComponent:@"Print"] copy];
			if (files == nil) {
				files = [[NSMutableDictionary alloc] init];
				pages = [[NSMutableArray alloc] init];
			}
		}
		// The driver needs it there (mkdir does nothing if it is, and makes no shared folder)
		mkdir(print_folder.fileSystemRepresentation, 0755);
		look_at_files(idle < 30);
	}
}


/*
 *  The Printing menu
 */

@interface PrintingMenu : NSObject <NSMenuDelegate>
- (void)chooseAction:(NSMenuItem *)sender;
- (void)choosePrinter:(NSMenuItem *)sender;
- (void)showFinished:(id)sender;
- (void)showHelp:(id)sender;
@end

@implementation PrintingMenu
- (void)chooseAction:(NSMenuItem *)sender
{
	[[NSUserDefaults standardUserDefaults] setObject:sender.representedObject forKey:ACTION_KEY];
}

- (void)choosePrinter:(NSMenuItem *)sender
{
	[[NSUserDefaults standardUserDefaults] setObject:sender.representedObject forKey:PRINTER_KEY];
	[[NSUserDefaults standardUserDefaults] setObject:@"printer" forKey:ACTION_KEY];
}

- (void)showFinished:(id)sender
{
	NSString *f = [print_folder stringByAppendingPathComponent:@"Finished"];
	if (![[NSFileManager defaultManager] fileExistsAtPath:f ?: @""])
		f = print_folder;
	if (f)
		[[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:f]];
}

- (void)showHelp:(id)sender
{
	NSAlert *a = [[[NSAlert alloc] init] autorelease];
	a.messageText = @"Printing from the old Mac";
	a.informativeText = @"Whatever the old Mac saves in the Print folder on its Shared disk is printed here.\n\n"
		"With PrintToPDF (free): choose it in the Chooser. In a program, choose Print, then Preferences, Output, "
		"Specified Folder, and set the Print folder. After that, just print. For music, check the music fonts under Fonts first.\n\n"
		"With Apple\u2019s LaserWriter 8: choose it in the Chooser. When you print, choose File as the destination, "
		"save in the Print folder, and set Font Inclusion to All. To make PDFs from these, this Mac needs the free "
		"program Ghostscript. PostScript printers can print them without it. Fine for text; use PrintToPDF for music.";
	[a runModal];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(chooseAction:))
		item.state = [item.representedObject isEqualToString:print_action()] ? NSControlStateValueOn : NSControlStateValueOff;
	if (item.action == @selector(showFinished:))
		return print_folder != nil;
	return YES;
}

// The printers
- (void)menuNeedsUpdate:(NSMenu *)menu
{
	[menu removeAllItems];
	NSString *chosen = [print_action() isEqualToString:@"printer"]
		? [[NSUserDefaults standardUserDefaults] stringForKey:PRINTER_KEY] : nil;
	for (NSString *name in [NSPrinter printerNames]) {
		NSMenuItem *i = [menu addItemWithTitle:name action:@selector(choosePrinter:) keyEquivalent:@""];
		i.target = self;
		i.representedObject = name;
		i.state = [name isEqualToString:chosen] ? NSControlStateValueOn : NSControlStateValueOff;
	}
	if (menu.numberOfItems == 0)
		[menu addItemWithTitle:@"No Printers" action:nil keyEquivalent:@""].enabled = NO;
}
@end

NSMenu *HostPrintingMenu(void)
{
	static PrintingMenu *target = nil;
	if (target == nil)
		target = [[PrintingMenu alloc] init];
	NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Printing"] autorelease];
	NSMenuItem *(^add)(NSString *, SEL, NSString *) = ^(NSString *title, SEL action, NSString *value) {
		NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:@""];
		i.target = target;
		i.representedObject = value;
		return i;
	};
	add(@"Off", @selector(chooseAction:), @"off");
	add(@"Save as PDF and Open It", @selector(chooseAction:), @"pdf");
	add(@"Show This Mac\u2019s Print Window", @selector(chooseAction:), @"window");
	NSMenuItem *send = add(@"Send Straight to a Printer", nil, nil);
	send.submenu = [[[NSMenu alloc] initWithTitle:send.title] autorelease];
	send.submenu.delegate = target;
	[menu addItem:[NSMenuItem separatorItem]];
	add(@"Show Finished Documents", @selector(showFinished:), nil);
	add(@"How to Print from the Old Mac\u2026", @selector(showHelp:), nil);
	return menu;
}
