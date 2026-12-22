/*
 *  modern_look.cpp - Beige Box: an OS X look for the old Mac's windows, controls and menus
 *
 *  The old Mac draws its windows with a small routine, the resource 'WDEF' 0; buttons, scroll
 *  bars and menus have others. When one is loaded, its first instruction becomes a call to
 *  our own code (in slot_rom.cpp), which runs the original with ModernLookBefore() and
 *  ModernLookAfter() around it. Those draw over what it drew, or instead of it, with pictures
 *  made here that QuickDraw copies to the screen, so windows in front are handled as usual.
 *  Where things are and what a click does is still up to the original. Nothing on the old
 *  Mac's disk is changed.
 */

#include "sysdeps.h"

#include <math.h>
#include <string.h>

#include <algorithm>
#include <atomic>
#include <set>
#include <string>
#include <vector>

#include "cpu_emulation.h"
#include "emul_op.h"
#include "main.h"
#include "macos_util.h"
#include "modern_look.h"
#include "slot_rom.h"


// Low memory
static const uint32 CurrentA5 = 0x904;
static const uint32 WMgrCPort = 0xd2c;

// Offsets into a window record
static const int portClip = 28, windowVisible = 110, windowHilited = 111, windowGoAway = 112, windowZoom = 113;
static const int windowStruc = 114, windowCont = 118, windowData = 130, windowTitle = 134, windowTitleWidth = 138;

// Messages to a WDEF, and what it answers to a hit
enum { wDraw = 0, wHit = 1, wCalcRgns = 2, wDrawGIcon = 6 };
enum { wInDrag = 2, wInGoAway = 4, wInZoomIn = 5, wInZoomOut = 6 };

static const int BUTTON_X = 9, BUTTON_SIZE = 12, BUTTON_STEP = 20;
static const int LEFT = 64;						// Width of the picture with the buttons
static const int MAX_HEIGHT = 40;

// Our memory in the old Mac's system heap
static const uint32 CODE = 0, CODE_SIZE = 0x1800, DATA = CODE_SIZE, PIXELS = 0x2800, PIXELS_SIZE = 0x4000;
static const uint32 BLOCK_SIZE = PIXELS + PIXELS_SIZE;
static uint32 block = 0;
static uint32 saved_clip = 0, corner = 0, shape = 0, desk_clip = 0;		// Regions

static std::atomic<bool> wanted(false);			// Set by the host
static bool active = false;						// What the old Mac's windows look like now
static int redraws = 0;							// How often everything still has to be redrawn

// How far the rows of the title bar are cut off at the top corners
static const int CORNER[] = {5, 3, 2, 1, 1};
static const int CORNER_ROWS = sizeof(CORNER) / sizeof(CORNER[0]);

static uint32 round_rect = 0;					// The original FrameRoundRect
static std::set<uint32> buttons;				// Push buttons there are,
static std::set<uint32> default_buttons;		// and those that had a ring around them

struct color { uint8 r, g, b; };
struct rect { int top, left, bottom, right; };


void ModernLookReset(void)
{
	block = saved_clip = corner = shape = desk_clip = 0;
	active = false;
	redraws = 0;
	buttons.clear();
	default_buttons.clear();
}

void ModernLookSet(bool on)
{
	wanted = on;
}

bool ModernLookPending(void)
{
	return wanted != active || redraws > 0;
}

void ModernLookResource(uint32 type, int16 id, uint8 *p, uint32 size)
{
	int kind;
	if (type == FOURCC('W','D','E','F') && id == 0)
		kind = LOOK_WINDOW;
	else if (type == FOURCC('W','D','E','F') && id == 124)
		kind = LOOK_PALETTE;
	else if (type == FOURCC('C','D','E','F') && id == 0)
		kind = LOOK_BUTTON;
	else if (type == FOURCC('C','D','E','F') && id == 1)
		kind = LOOK_SCROLL_BAR;
	else if (type == FOURCC('C','D','E','F') && id == 63)
		kind = LOOK_POPUP;
	else if (type == FOURCC('M','D','E','F') && id == 0)
		kind = LOOK_MENU;
	else if (type == FOURCC('M','B','D','F') && id == 0)
		kind = LOOK_MENU_BAR;
	else
		return;
	// Apple's start with a branch over a 12 byte header; small ones belong to a theme program
	static const uint8 head[] = {0x60, 0x0a, 0x00};
	static const uint8 palette_head[] = {0x4e, 0x56, 0xff, 0xa4, 0x48, 0xe7, 0x13, 0x18};
	if (size < 1000)
		return;
	if (kind == LOOK_PALETTE) {
		if (memcmp(p, palette_head, sizeof(palette_head)) != 0)
			return;
		p[6] = 0x4e; p[7] = 0x71;		// nop
	} else if (memcmp(p, head, sizeof(head)) != 0 || ntohl(*(uint32 *)(p + 4)) != type)
		return;
	const uint32 to = SlotROMLookProcs[kind];
	const uint8 call[] = {0x4e, 0xb9, uint8(to >> 24), uint8(to >> 16), uint8(to >> 8), uint8(to)};	// jsr
	memcpy(p, call, sizeof(call));
	FlushCodeCache(p, 8);
}

// Put our code in front of FrameRoundRect
void ModernLookInstall(void)
{
	M68kRegisters r;
	memset(&r, 0, sizeof(r));
	r.d[0] = 0xa8b0;
	Execute68kTrap(0xa746, &r);		// GetToolTrapAddress()
	if (r.a[0] == SlotROMLookProcs[LOOK_RING])
		return;
	round_rect = r.a[0];
	r.a[0] = SlotROMLookProcs[LOOK_RING];
	r.d[0] = 0xa8b0;
	Execute68kTrap(0xa647, &r);		// SetToolTrapAddress()
}

// The system can move memory here, so it's the place to ask for some
static void get_memory(const M68kRegisters *caller)
{
	M68kRegisters r;
	memset(&r, 0, sizeof(r));
	r.d[0] = BLOCK_SIZE;
	Execute68kTrap(0xa71e, &r);		// NewPtrSysClear()
	if (r.a[0] == 0)
		return;
	const uint32 p = r.a[0];
	static const uint16 make[] = {0x42a7, 0xa8d8, 0x241f, 0x4e75};	// NewRgn, to d2
	for (int i = 0; i < 4; i++)
		WriteMacInt16(p + i * 2, make[i]);
	FlushCodeCache(Mac2HostAddr(p), 8);
	uint32 *const regions[] = {&saved_clip, &corner, &shape, &desk_clip};
	for (uint32 *region : regions) {
		r = *caller;
		Execute68k(p, &r);
		*region = r.d[2];
		if (*region == 0)
			return;
	}
	block = p;
}

void ModernLookGNEFilter(const M68kRegisters *caller)
{
	if (block == 0 && wanted)
		get_memory(caller);
	if (wanted != active && (block || !wanted)) {
		active = wanted;
		// The first time gives the windows their new shape; the second also draws
		// what is behind their corners
		redraws = 2;
	}
	if (redraws == 0)
		return;
	redraws--;
	if (block == 0)
		return;
	static const uint16 redraw[] = {
		0x2f38, 0x09d6, 0x2f38, 0x09ee, 0xa90a,		// CalcVBehind(WindowList, GrayRgn)
		0x42a7, 0x2f38, 0x09ee, 0xa90c,				// PaintOne(NULL, GrayRgn): the desktop
		0x2f38, 0x09d6, 0x2f38, 0x09ee, 0xa90d,		// PaintBehind(WindowList, GrayRgn)
		0xa937, 0x4e75								// DrawMenuBar
	};
	const uint32 p = block + CODE + CODE_SIZE - sizeof(redraw);	// Windows are drawn meanwhile
	for (size_t i = 0; i < sizeof(redraw) / 2; i++)
		WriteMacInt16(p + i * 2, redraw[i]);
	M68kRegisters r = *caller;
	Execute68k(p, &r);
}


/*
 *  Code for the old Mac, made as it's needed
 */


static uint32 code, data;

static void w(uint16 v) { WriteMacInt16(code, v); code += 2; }
static void l(uint32 v) { WriteMacInt32(code, v); code += 4; }
static void push(uint32 v) { w(0x2f3c); l(v); }					// move.l #v,-(sp)
static void push_word(int v) { w(0x3f3c); w(v); }				// move.w #v,-(sp)

static uint32 put_rect(const rect &r)
{
	const uint32 p = data;
	WriteMacInt16(p, r.top); WriteMacInt16(p + 2, r.left); WriteMacInt16(p + 4, r.bottom); WriteMacInt16(p + 6, r.right);
	data += 8;
	return p;
}

static void set_color(const color &c, uint16 trap = 0xaa14)		// RGBForeColor
{
	WriteMacInt16(data, c.r * 0x101); WriteMacInt16(data + 2, c.g * 0x101); WriteMacInt16(data + 4, c.b * 0x101);
	push(data); w(trap);
	data += 6;
}

static void paint(const rect &r, const color &c)
{
	if (r.right <= r.left || r.bottom <= r.top)
		return;
	set_color(c);
	push(put_rect(r)); w(0xa8a2);								// PaintRect
}


/*
 *  Pictures
 */

static const color WHITE = {255, 255, 255}, BLACK = {0, 0, 0};

static color mix(const color &a, const color &b, float t)
{
	return {uint8(a.r + (b.r - a.r) * t + .5f), uint8(a.g + (b.g - a.g) * t + .5f), uint8(a.b + (b.b - a.b) * t + .5f)};
}

static color bar_color(int y, int h, bool active, bool smooth)
{
	if (y == h - 1)
		return active ? color{190, 190, 190} : color{216, 216, 216};
	if (!active)
		return {246, 246, 246};
	return smooth ? mix({246, 246, 246}, {226, 226, 226}, float(y) / h) : color{238, 238, 238};
}

static void dot(color *pixels, int h, int left, const color &fill, const color &edge)
{
	const float cx = left + BUTTON_SIZE / 2.f, cy = (h - 1) / 2.f, radius = BUTTON_SIZE / 2.f;
	for (int y = 0; y < h; y++)
		for (int x = std::max(left - 1, 0); x < std::min(left + BUTTON_SIZE + 1, LEFT); x++) {
			const float d = hypotf(x + .5f - cx, y + .5f - cy);
			const float outer = std::min(std::max(radius - d + .5f, 0.f), 1.f);
			const float inner = std::min(std::max(radius - 1 - d + .5f, 0.f), 1.f);
			color &p = pixels[y * LEFT + x];
			p = mix(p, mix(edge, fill, inner), outer);
		}
}


/*
 *  Windows
 */

struct window {
	uint32 p;
	rect struc, bar;			// The whole window; its title bar
	bool active, go_away, zoom;
	bool dialog;				// A box with a thick frame, maybe with a title
};

static rect region_box(uint32 handle)
{
	const uint32 p = ReadMacInt32(handle);
	return {(int16)ReadMacInt16(p + 2), (int16)ReadMacInt16(p + 4), (int16)ReadMacInt16(p + 6), (int16)ReadMacInt16(p + 8)};
}

// Returns false for windows without a normal title bar
static bool get_window(uint32 p, uint16 variant, window &win)
{
	win.dialog = (variant & 7) == 1 || (variant & 7) == 5;			// The second kind has a title and can be moved
	if ((variant & 3) && !win.dialog)
		return false;			// Plain boxes
	win.p = p;
	win.struc = region_box(ReadMacInt32(p + windowStruc));
	const rect cont = region_box(ReadMacInt32(p + windowCont));
	win.active = ReadMacInt8(p + windowHilited) != 0;
	win.go_away = ReadMacInt8(p + windowGoAway) != 0;
	win.zoom = (variant & 8) != 0 && ReadMacInt8(p + windowZoom) != 0;
	if (win.dialog) {
		win.bar = win.struc;
		win.bar.bottom = win.bar.top;
		return cont.top - win.struc.top >= 5 && cont.top - win.struc.top <= MAX_HEIGHT && cont.bottom - cont.top >= 10;
	}
	win.struc.right--;			// Its shadow
	win.struc.bottom--;
	win.bar = win.struc;
	// Rolled up, it has no contents
	win.bar.bottom = cont.bottom > cont.top ? cont.top : win.struc.bottom;
	const int h = win.bar.bottom - win.bar.top;
	return h >= 14 && h <= MAX_HEIGHT && win.bar.right - win.bar.left >= 20;
}

static void draw_window(const window &win, int pressed, const M68kRegisters *caller)
{
	code = block + CODE;
	data = block + DATA;
	const rect &b = win.bar, &s = win.struc;
	const int h = b.bottom - b.top, left_width = std::min(LEFT, b.right - b.left);

	// With 256 colors or fewer, a gradient would be a few broad stripes
	const uint32 screen = ReadMacInt32(ReadMacInt32(WMgrCPort) + 2);		// portPixMap
	const bool smooth = ReadMacInt16(ReadMacInt32(screen) + 32) > 8;		// pixelSize

	// The picture with the buttons
	static color pixels[LEFT * MAX_HEIGHT];
	for (int y = 0; y < h; y++)
		for (int x = 0; x < LEFT; x++)
			pixels[y * LEFT + x] = bar_color(y, h, win.active, smooth);
	const color edge = win.active ? color{150, 150, 150} : color{196, 196, 196}, shadow = {120, 120, 120};
	int x = BUTTON_X;
	const color off = {214, 214, 214}, off_edge = {192, 192, 192};
	if (win.go_away) {
		color fill = {255, 95, 87}, edge = {224, 68, 62};
		if (pressed == wInGoAway) { fill = {191, 64, 58}; edge = {150, 45, 41}; }
		dot(pixels, h, x, win.active ? fill : off, win.active ? edge : off_edge);
		x += BUTTON_STEP;
	}
	if (win.zoom) {
		color fill = {40, 200, 64}, edge = {26, 171, 41};
		if (pressed == wInZoomIn || pressed == wInZoomOut) { fill = {29, 145, 46}; edge = {18, 115, 29}; }
		dot(pixels, h, x, win.active ? fill : off, win.active ? edge : off_edge);
		x += BUTTON_STEP;
	}
	for (int i = 0; i < LEFT * h; i++)
		WriteMacInt32(block + PIXELS + i * 4, pixels[i].r << 16 | pixels[i].g << 8 | pixels[i].b);

	// A PixMap for it. QuickDraw wants a color table even where there is none
	const uint32 table = data; data += 16;
	for (int i = 0; i < 16; i += 4)
		WriteMacInt32(table + i, 0);
	const uint32 table_handle = data; data += 4;
	WriteMacInt32(table_handle, table);
	const uint32 map = data; data += 50;
	for (int i = 0; i < 50; i += 2)
		WriteMacInt16(map + i, 0);
	WriteMacInt32(map, block + PIXELS);
	WriteMacInt16(map + 4, 0x8000 | LEFT * 4);
	WriteMacInt16(map + 10, h);
	WriteMacInt16(map + 12, LEFT);
	WriteMacInt32(map + 22, 72 << 16);
	WriteMacInt32(map + 26, 72 << 16);
	WriteMacInt16(map + 30, 16);			// Direct colors
	WriteMacInt16(map + 32, 32);
	WriteMacInt16(map + 34, 3);
	WriteMacInt16(map + 36, 8);
	WriteMacInt32(map + 42, table_handle);

	// Draw in the desktop's color port, where the caller may draw in its black and white one
	const uint32 port = ReadMacInt32(ReadMacInt32(caller->a[5])), desk = ReadMacInt32(WMgrCPort);
	push(desk); w(0xa873);								// SetPort
	if (port != desk) {
		push(ReadMacInt32(port + portClip)); w(0xa879);	// SetClip
	}
	w(0xa89e);											// PenNormal

	set_color(BLACK);
	set_color(WHITE, 0xaa15);							// RGBBackColor
	const rect from[2] = {{0, 0, h, left_width}, {0, 0, h, 1}};
	const rect to[2] = {{b.top, b.left, b.bottom, b.left + left_width}, {b.top, b.left + left_width, b.bottom, b.right}};
	for (int i = 0; i < 2; i++) {
		if (to[i].right <= to[i].left)
			continue;
		push(map);
		push(desk + 2);									// Its portPixMap, as CopyBits expects it
		push(put_rect(from[i]));
		push(put_rect(to[i]));
		push_word(0);									// srcCopy
		push(0);
		w(0xa8ec);										// CopyBits
	}

	// Frame
	paint({s.top, s.left, s.top + 1, s.right}, edge);
	paint({s.top, s.left, s.bottom, s.left + 1}, edge);
	paint({s.top, s.right - 1, s.bottom, s.right}, edge);
	paint({s.bottom - 1, s.left, s.bottom, s.right}, edge);
	paint({s.top + 1, s.right, s.bottom + 1, s.right + 1}, shadow);
	paint({s.bottom, s.left + 1, s.bottom + 1, s.right + 1}, shadow);

	for (int y = 1; y < CORNER_ROWS; y++) {
		const int from = CORNER[y], to = std::max(CORNER[y - 1], from + 1);
		paint({s.top + y, s.left + from, s.top + y + 1, s.left + to}, edge);
		paint({s.top + y, s.right - to, s.top + y + 1, s.right - from}, edge);
	}

	// Title, in the middle if there is room
	const uint32 title = ReadMacInt32(win.p + windowTitle);
	const int width = (int16)ReadMacInt16(win.p + windowTitleWidth);
	const int least = b.left + (x == BUTTON_X ? 8 : x + 2), most = b.right - 8;
	if (title && ReadMacInt32(title) && ReadMacInt8(ReadMacInt32(title)) && (most - least >= width || most - least >= 40)) {
		const uint32 text = data; data += 256;
		for (int i = 0; i < 256; i++)
			WriteMacInt8(text + i, ReadMacInt8(ReadMacInt32(title) + i));
		// Long titles are cut off at the end of the bar
		push(0); w(0xa8d8);								// NewRgn (the pushed 0 becomes the result)
		w(0x2417);										// move.l (sp),d2
		w(0x2f02); w(0xa87a);							// GetClip
		push(put_rect({b.top, least, b.bottom, most}));
		w(0xa87b);										// ClipRect
		w(0x2f38); w(WMgrCPort);						// move.l WMgrCPort,-(sp)
		w(0x205f);										// movea.l (sp)+,a0
		w(0x2028); w(portClip);							// move.l clipRgn(a0),d0
		w(0x2f17);										// move.l (sp),-(sp)
		w(0x2f00); w(0x2f00);							// both, into the clip
		w(0xa8e4);										// SectRgn
		push_word(0); w(0xa887);						// TextFont
		push_word(0); w(0xa88a);						// TextSize
		push_word(0); w(0xa888);						// TextFace
		push_word(1); w(0xa889);						// TextMode srcOr
		set_color(win.active ? color{50, 50, 50} : color{160, 160, 160});
		push_word(std::max((b.left + b.right - width) / 2, least));
		push_word(b.top + (h + 9) / 2);
		w(0xa893);										// MoveTo
		push(text); w(0xa884);							// DrawString
		w(0x2f17); w(0xa879);							// SetClip
		w(0xa8d9);										// DisposeRgn
	}
	set_color(BLACK);
	push(port); w(0xa873);								// SetPort
	push(saved_clip); push(ReadMacInt32(port + portClip)); w(0xa8dc);	// CopyRgn: as it was before ModernLookBefore()
	w(0x4e75);											// rts

	M68kRegisters r = *caller;
	Execute68k(block + CODE, &r);
}

static int hit(const window &win, int v, int h, int original)
{
	if (win.dialog || v < win.bar.top || v >= win.bar.bottom || h < win.bar.left || h >= win.bar.right || original == 0)
		return original;
	if (!win.active)
		return wInDrag;
	int x = win.bar.left + BUTTON_X;
	if (win.go_away) {
		if (h >= x - 2 && h < x + BUTTON_SIZE + 2)
			return wInGoAway;
		x += BUTTON_STEP;
	}
	const uint32 state = ReadMacInt32(win.p + windowData);
	if (win.zoom && state && h >= x - 2 && h < x + BUTTON_SIZE + 2) {
		// Zoomed out already? Its contents are where the "standard state" says
		const rect cont = region_box(ReadMacInt32(win.p + windowCont));
		const uint32 std = ReadMacInt32(state) + 8;
		const bool out = (int16)ReadMacInt16(std) == cont.top && (int16)ReadMacInt16(std + 2) == cont.left
			&& (int16)ReadMacInt16(std + 4) == cont.bottom && (int16)ReadMacInt16(std + 6) == cont.right;
		return out ? wInZoomIn : wInZoomOut;
	}
	return wInDrag;
}

// Cut the top corners out of the window's shape, or put them back
static void round_corners(const window &win, const M68kRegisters *caller)
{
	code = block + CODE;
	data = block + DATA;
	const uint32 struc = ReadMacInt32(win.p + windowStruc);
	const rect &s = win.struc;
	const uint16 change = active ? 0xa8e6 : 0xa8e5;							// DiffRgn or UnionRgn
	for (int side = 0; side < (win.dialog ? 4 : 2); side++)
		for (int i = 0; i < CORNER_ROWS; i++) {
			// The right side has the shadow too
			const int y = side < 2 ? s.top + i : s.bottom - 1 - i;
			const rect r = (side & 1) ? rect{y, s.right - CORNER[i], y + 1, s.right + (i > 0 && !win.dialog)}
			                          : rect{y, s.left, y + 1, s.left + CORNER[i]};
			push(corner); push(put_rect(r)); w(0xa8df);						// RectRgn
			push(struc); push(corner); push(struc); w(change);
		}
	w(0x4e75);
	M68kRegisters r = *caller;
	Execute68k(block + CODE, &r);
}

// Does the window's shape have the top left corner?
static bool has_corner(const window &win, const M68kRegisters *caller)
{
	code = block + CODE;
	w(0x4267);																// clr.w -(sp)
	push(win.struc.top << 16 | (win.struc.left & 0xffff));
	push(ReadMacInt32(win.p + windowStruc)); w(0xa8e8);						// PtInRgn
	w(0x341f);																// move.w (sp)+,d2
	w(0x4e75);
	M68kRegisters r = *caller;
	Execute68k(block + CODE, &r);
	return (r.d[2] & 0xffff) != 0;
}

static bool is_drawing(uint32 sp, window &win)
{
	const uint32 p = ReadMacInt32(sp + 10);
	return block && (int16)ReadMacInt16(sp + 8) == wDraw && ReadMacInt32(WMgrCPort) && ReadMacInt8(p + windowVisible)
		&& get_window(p, ReadMacInt16(sp + 14), win);
}

// Keep the original drawing out of the corners (the stack is as below)
static void before_window(M68kRegisters *r)
{
	window win;
	if (!is_drawing(r->a[7], win))
		return;
	if (has_corner(win, r) == active)
		round_corners(win, r);		// It got its shape before the look changed
	if (!active)
		return;
	const uint32 clip = ReadMacInt32(ReadMacInt32(ReadMacInt32(r->a[5])) + portClip);
	code = block + CODE;
	push(clip); push(saved_clip); w(0xa8dc);												// CopyRgn
	push(clip); push(ReadMacInt32(win.p + windowStruc)); push(clip); w(0xa8e4);				// SectRgn
	w(0x4e75);
	M68kRegisters copy = *r;
	Execute68k(block + CODE, &copy);
}

/*
 *  Drawing for controls and menus
 */

enum { portVisRgn = 24, portFont = 68, portFace = 70, portSize = 74 };

static M68kRegisters context;		// The caller's, for its a5
static uint32 pixel_data;			// Free room for pictures
static int origin_x, origin_y;		// Where the port's coordinates start on the screen
static uint32 old_port;
static color background;			// The port's

// Run what has been made so far, and start again
static uint32 run(void)
{
	w(0x4e75);
	FlushCodeCache(Mac2HostAddr(block + CODE), code - block);
	M68kRegisters r = context;
	Execute68k(block + CODE, &r);
	code = block + CODE;
	data = block + DATA;
	pixel_data = block + PIXELS;
	return r.d[2];
}

static bool is_color_port(uint32 port)
{
	return (ReadMacInt16(port + 6) & 0xc000) == 0xc000;
}

static color port_background(uint32 port)
{
	if (!is_color_port(port))
		return WHITE;
	return {(uint8)ReadMacInt8(port + 42), (uint8)ReadMacInt8(port + 44), (uint8)ReadMacInt8(port + 46)};
}

static uint32 desk_pixmap(void)
{
	return ReadMacInt32(ReadMacInt32(ReadMacInt32(WMgrCPort) + 2));
}

// There's room and enough colors
static bool can_draw(void)
{
	return active && block && ReadMacInt32(WMgrCPort) && ReadMacInt16(desk_pixmap() + 32) >= 8;
}

// Draw in the desktop's port, which has all the colors, but only where this port could.
// Not for ports that aren't on the screen. 0 = anywhere on the screen, or in the region "clip"
static bool begin(uint32 port, const M68kRegisters *caller, uint32 clip = 0)
{
	const uint32 desk = ReadMacInt32(WMgrCPort), screen = desk_pixmap();
	origin_x = origin_y = 0;
	background = WHITE;
	if (port) {
		const uint32 map = is_color_port(port) ? ReadMacInt32(ReadMacInt32(port + 2)) : port + 2;
		if (ReadMacInt32(map) != ReadMacInt32(screen))
			return false;
		origin_y = -(int16)ReadMacInt16(map + 6);
		origin_x = -(int16)ReadMacInt16(map + 8);
		background = port_background(port);
	}
	context = *caller;
	code = block + CODE;
	data = block + DATA;
	pixel_data = block + PIXELS;
	old_port = ReadMacInt32(ReadMacInt32(caller->a[5]));
	push(desk); w(0xa873);											// SetPort
	push(ReadMacInt32(desk + portClip)); push(desk_clip); w(0xa8dc);	// CopyRgn
	if (port) {
		push(ReadMacInt32(port + portVisRgn)); push(ReadMacInt32(port + portClip)); push(corner);
		w(0xa8e4);													// SectRgn
		push(corner); push_word(origin_x); push_word(origin_y); w(0xa8e0);	// OffsetRgn
	} else if (clip) {
		push(clip); push(corner); w(0xa8dc);						// CopyRgn
	} else {
		push(put_rect({(int16)ReadMacInt16(screen + 6), (int16)ReadMacInt16(screen + 8),
			(int16)ReadMacInt16(screen + 10), (int16)ReadMacInt16(screen + 12)}));
		push(corner); w(0x205f); w(0x225f);							// movea.l (sp)+,a0 and a1
		w(0x2f08); w(0x2f09); w(0xa8df);							// RectRgn
	}
	push(corner); w(0xa879);										// SetClip
	w(0xa89e);														// PenNormal
	set_color(BLACK);
	set_color(WHITE, 0xaa15);										// RGBBackColor
	run();
	return true;
}

static void end(void)
{
	w(0xa89e);														// PenNormal
	set_color(BLACK);
	set_color(WHITE, 0xaa15);
	push_word(0); w(0xa887);										// TextFont
	push_word(0); w(0xa88a);										// TextSize
	push_word(0); w(0xa888);										// TextFace
	push_word(1); w(0xa889);										// TextMode
	push(desk_clip); w(0xa879);										// SetClip
	push(old_port); w(0xa873);										// SetPort
	run();
}

// A picture made here
struct canvas {
	int w, h;
	std::vector<color> pixels;
	canvas(int width, int height, const color &c) : w(width), h(height), pixels(width * height, c) {}
	color &at(int x, int y) { return pixels[y * w + x]; }
};

// Copy a picture to the screen, only inside a region if there's one. If the place is wider, the
// middle column is repeated
static void show(const canvas &c, const rect &to, uint32 region = 0)
{
	const uint32 bytes = c.w * c.h * 4;
	if (pixel_data + bytes > block + PIXELS + PIXELS_SIZE)
		run();
	if (bytes > PIXELS_SIZE)
		return;
	const uint32 base = pixel_data;
	for (size_t i = 0; i < c.pixels.size(); i++)
		WriteMacInt32(base + i * 4, c.pixels[i].r << 16 | c.pixels[i].g << 8 | c.pixels[i].b);
	pixel_data += bytes;

	const uint32 table = data; data += 16;
	for (int i = 0; i < 16; i += 4)
		WriteMacInt32(table + i, 0);
	const uint32 table_handle = data; data += 4;
	WriteMacInt32(table_handle, table);
	const uint32 map = data; data += 50;
	Mac_memset(map, 0, 50);
	WriteMacInt32(map, base);
	WriteMacInt16(map + 4, 0x8000 | c.w * 4);
	WriteMacInt16(map + 10, c.h);
	WriteMacInt16(map + 12, c.w);
	WriteMacInt32(map + 22, 72 << 16);
	WriteMacInt32(map + 26, 72 << 16);
	WriteMacInt16(map + 30, 16);
	WriteMacInt16(map + 32, 32);
	WriteMacInt16(map + 34, 3);
	WriteMacInt16(map + 36, 8);
	WriteMacInt32(map + 42, table_handle);

	const int half = c.w / 2, wide = to.right - to.left;
	rect from[3] = {{0, 0, c.h, c.w}}, place[3] = {to};
	int parts = 1;
	set_color(BLACK);												// CopyBits would mix in another one
	if (wide > c.w) {
		from[0].right = half; place[0].right = to.left + half;
		from[1] = {0, half, c.h, half + 1}; place[1] = {to.top, to.left + half, to.bottom, to.right - (c.w - half - 1)};
		from[2] = {0, half + 1, c.h, c.w}; place[2] = {to.top, to.right - (c.w - half - 1), to.bottom, to.right};
		parts = 3;
	}
	for (int i = 0; i < parts; i++) {
		push(map); push(ReadMacInt32(WMgrCPort) + 2);
		push(put_rect(from[i])); push(put_rect(place[i]));
		push_word(0); push(region); w(0xa8ec);						// CopyBits, srcCopy
	}
}

// Make a rounded rectangle the region "shape"
static void make_shape(const rect &r, int oval)
{
	w(0xa8da);														// OpenRgn
	push(put_rect(r)); push_word(oval); push_word(oval); w(0xa8b0);	// FrameRoundRect
	push(shape); w(0xa8db);											// CloseRgn
}

// How much of a pixel is inside a rounded rectangle
static float inside(float x, float y, float left, float top, float right, float bottom, float radius)
{
	const float dx = fabsf(x - (left + right) / 2) - (right - left) / 2 + radius;
	const float dy = fabsf(y - (top + bottom) / 2) - (bottom - top) / 2 + radius;
	const float d = hypotf(std::max(dx, 0.f), std::max(dy, 0.f)) + std::min(std::max(dx, dy), 0.f) - radius;
	return std::min(std::max(.5f - d, 0.f), 1.f);
}

// A rounded box, shaded from top to bottom
static void box(canvas &c, float radius, const color &top, const color &bottom, const color &edge)
{
	for (int y = 0; y < c.h; y++)
		for (int x = 0; x < c.w; x++) {
			const color fill = mix(top, bottom, c.h > 1 ? float(y) / (c.h - 1) : 0);
			const float outer = inside(x + .5f, y + .5f, 0, 0, c.w, c.h, radius);
			const float inner = inside(x + .5f, y + .5f, 1, 1, c.w - 1, c.h - 1, radius - 1);
			c.at(x, y) = mix(c.at(x, y), mix(edge, fill, inner), outer);
		}
}

// A line with round ends
static void line(canvas &c, float x0, float y0, float x1, float y1, float width, const color &ink)
{
	for (int y = 0; y < c.h; y++)
		for (int x = 0; x < c.w; x++) {
			const float px = x + .5f - x0, py = y + .5f - y0, lx = x1 - x0, ly = y1 - y0;
			const float t = std::min(std::max((px * lx + py * ly) / (lx * lx + ly * ly), 0.f), 1.f);
			const float d = hypotf(px - t * lx, py - t * ly) - width / 2;
			c.at(x, y) = mix(c.at(x, y), ink, std::min(std::max(.5f - d, 0.f), 1.f));
		}
}


/*
 *  Controls
 */

enum { ctlOwner = 4, ctlRect = 8, ctlVisible = 16, ctlHilite = 17, ctlValue = 18, ctlMin = 20, ctlMax = 22, ctlTitle = 40 };
enum { cDraw = 0, cInit = 3, cDispose = 4, cPosition = 5, cThumbRgn = 11 };		// Messages to a CDEF
enum { inThumb = 129 };

static const color BLUE_TOP = {92, 168, 252}, BLUE_BOTTOM = {24, 118, 242}, BLUE_EDGE = {20, 98, 208};
static const color TEXT = {38, 38, 38}, TEXT_OFF = {165, 165, 165};
static const color LINE = {200, 200, 200}, TRACK = {246, 246, 246};

struct control {
	uint32 p, window;
	rect r;						// On the screen, after begin()
	int hilite, value, min, max;
	bool off, pressed;
};

static bool get_control(uint32 handle, control &c)
{
	c.p = ReadMacInt32(handle);
	c.window = ReadMacInt32(c.p + ctlOwner);
	c.hilite = ReadMacInt8(c.p + ctlHilite);
	c.value = (int16)ReadMacInt16(c.p + ctlValue);
	c.min = (int16)ReadMacInt16(c.p + ctlMin);
	c.max = (int16)ReadMacInt16(c.p + ctlMax);
	c.off = c.hilite >= 254;
	c.pressed = c.hilite > 0 && !c.off;
	return ReadMacInt8(c.p + ctlVisible) != 0 && c.window;
}

static bool begin(control &c, const M68kRegisters *caller)
{
	const uint32 p = c.p + ctlRect;
	c.r = {(int16)ReadMacInt16(p), (int16)ReadMacInt16(p + 2), (int16)ReadMacInt16(p + 4), (int16)ReadMacInt16(p + 6)};
	if (c.r.right - c.r.left < 4 || c.r.bottom - c.r.top < 4 || !begin(c.window, caller))
		return false;
	c.r.top += origin_y; c.r.bottom += origin_y;
	c.r.left += origin_x; c.r.right += origin_x;
	return true;
}

// The lines of a control's title, in the middle of r from top to bottom, and also from left to right
static void draw_title(const control &c, bool window_font, const rect &r, bool centered, const color &ink)
{
	std::vector<std::string> lines(1);
	const int length = ReadMacInt8(c.p + ctlTitle);
	for (int i = 1; i <= length; i++) {
		const char ch = ReadMacInt8(c.p + ctlTitle + i);
		if (ch == '\r')
			lines.push_back("");
		else
			lines.back() += ch;
	}
	if (length == 0)
		return;
	push_word(window_font ? ReadMacInt16(c.window + portFont) : 0); w(0xa887);		// TextFont
	push_word(window_font ? ReadMacInt16(c.window + portSize) : 0); w(0xa88a);		// TextSize
	push_word(window_font ? ReadMacInt8(c.window + portFace) : 0); w(0xa888);		// TextFace
	push_word(1); w(0xa889);								// TextMode srcOr
	const uint32 info = block + DATA + 0x800;
	push(info); w(0xa88b);									// GetFontInfo
	run();
	const int ascent = (int16)ReadMacInt16(info);
	const int height = ascent + (int16)ReadMacInt16(info + 2) + (int16)ReadMacInt16(info + 6);
	int y = r.top + (r.bottom - r.top - height * (int)lines.size() + 1) / 2 + ascent;
	for (const std::string &s : lines) {
		const auto put_text = [&]() {
			const uint32 p = data;
			WriteMacInt8(p, s.size());
			for (size_t i = 0; i < s.size(); i++)
				WriteMacInt8(p + 1 + i, s[i]);
			data += (s.size() + 2) & ~1;
			return p;
		};
		int x = r.left;
		if (centered) {
			push_word(0); push(put_text()); w(0xa88c);		// StringWidth
			w(0x341f);										// move.w (sp)+,d2
			x = (r.left + r.right - (int16)run()) / 2;
		}
		set_color(ink);
		push_word(x); push_word(y); w(0xa893);				// MoveTo
		push(put_text()); w(0xa884);						// DrawString
		run();
		y += height;
	}
}

static bool draw_button(uint32 handle, int variant, const M68kRegisters *caller)
{
	control c;
	if (!can_draw() || !get_control(handle, c))
		return false;
	const int h = (int16)ReadMacInt16(c.p + ctlRect + 4) - (int16)ReadMacInt16(c.p + ctlRect);
	const int kind = variant & 7;
	if (kind > 2 || (kind == 0 && h > 60) || !begin(c, caller))
		return false;

	if (kind == 0) {
		const bool is_default = default_buttons.count(handle) != 0 && !c.off;
		const int width = std::min(c.r.right - c.r.left, 17);
		const float radius = std::min(5.f, h / 2.f);
		canvas face(width, h, background);
		if (is_default)
			box(face, radius, c.pressed ? BLUE_BOTTOM : BLUE_TOP, c.pressed ? BLUE_EDGE : BLUE_BOTTOM, BLUE_EDGE);
		else if (c.pressed)
			box(face, radius, {214, 214, 214}, {204, 204, 204}, {160, 160, 160});
		else
			box(face, radius, WHITE, c.off ? WHITE : color{243, 243, 243}, c.off ? color{214, 214, 214} : color{182, 182, 182});
		make_shape(c.r, 8);
		show(face, c.r, shape);
		draw_title(c, variant & 8, c.r, true, c.off ? TEXT_OFF : is_default ? WHITE : TEXT);
	} else {
		static const int SIZE = 12, INDENT = 2, TITLE = 18;
		canvas face(SIZE, SIZE, background);
		const bool on = c.value != 0;
		color ink = WHITE;
		if (on && !c.off)
			box(face, kind == 1 ? 3 : 6, c.pressed ? BLUE_BOTTOM : BLUE_TOP, c.pressed ? BLUE_EDGE : BLUE_BOTTOM, BLUE_EDGE);
		else {
			const color fill = c.pressed ? color{214, 214, 214} : c.off ? color{246, 246, 246} : WHITE;
			box(face, kind == 1 ? 3 : 6, fill, fill, c.off ? color{208, 208, 208} : color{160, 160, 160});
			ink = {170, 170, 170};
		}
		if (on && kind == 2)
			for (int y = 0; y < SIZE; y++)
				for (int x = 0; x < SIZE; x++)
					face.at(x, y) = mix(face.at(x, y), ink, inside(x + .5f, y + .5f, 3.75f, 3.75f, 8.25f, 8.25f, 2.25f));
		else if (on && c.value == 2)
			line(face, 3.5f, 6, 8.5f, 6, 1.7f, ink);
		else if (on) {
			line(face, 3.2f, 6.3f, 5.2f, 8.4f, 1.6f, ink);
			line(face, 5.2f, 8.4f, 8.8f, 3.6f, 1.6f, ink);
		}
		rect at;
		at.left = c.r.left + INDENT; at.right = at.left + SIZE;
		at.top = c.r.top + (h - SIZE) / 2; at.bottom = at.top + SIZE;
		make_shape(at, kind == 1 ? 4 : SIZE);
		show(face, at, shape);
		draw_title(c, variant & 8, {c.r.top, c.r.left + TITLE, c.r.bottom, c.r.right}, false, c.off ? TEXT_OFF : TEXT);
	}
	end();
	return true;
}

// Ask the original where the thumb is, in the port's coordinates
static rect thumb_rect(uint32 handle, uint32 original, int variant)
{
	push(corner); w(0xa8dd);								// SetEmptyRgn
	w(0x42a7);												// clr.l -(sp)
	push_word(variant); push(handle); push_word(cThumbRgn); push(corner);
	w(0x4eb9); l(original);									// jsr
	w(0x588f);												// addq.l #4,sp
	run();
	return region_box(corner);
}

static bool draw_scroll_bar(uint32 handle, uint32 original, int variant, int part, const M68kRegisters *caller)
{
	control c;
	if (!can_draw() || !get_control(handle, c))
		return false;
	rect r = {(int16)ReadMacInt16(c.p + 8), (int16)ReadMacInt16(c.p + 10), (int16)ReadMacInt16(c.p + 12), (int16)ReadMacInt16(c.p + 14)};
	const bool vertical = r.bottom - r.top > r.right - r.left;
	const int length = vertical ? r.bottom - r.top : r.right - r.left, across = vertical ? r.right - r.left : r.bottom - r.top;
	if (length < 3 * across || across < 10 || across > 40)
		return false;
	const bool usable = !c.off && c.max > c.min;
	rect thumb = {0, 0, 0, 0};
	if (usable) {
		context = *caller;
		code = block + CODE;
		data = block + DATA;
		thumb = thumb_rect(handle, original, variant);
	}
	if (!begin(c, caller))
		return false;
	r = c.r;
	// From one end to the other: an arrow, the track, the thumb, more track, an arrow
	const int start = vertical ? r.top : r.left, stop = vertical ? r.bottom : r.right;
	const auto part_rect = [&](int from, int to) {
		return vertical ? rect{from, r.left + 1, to, r.right - 1} : rect{r.top + 1, from, r.bottom - 1, to};
	};
	int thumb_start = start + across, thumb_stop = thumb_start;
	if (usable) {
		const int from = vertical ? thumb.top + origin_y : thumb.left + origin_x, to = vertical ? thumb.bottom + origin_y : thumb.right + origin_x;
		if (to > from && from >= start + across - 2 && to <= stop - across + 2) {
			thumb_start = std::max(from, start + across);
			thumb_stop = std::min(to, stop - across);
		}
	}
	paint(part_rect(start + across, thumb_start), TRACK);
	paint(part_rect(thumb_stop, stop - across), TRACK);
	if (thumb_stop > thumb_start) {
		const rect at = part_rect(thumb_start, thumb_stop);
		canvas knob(at.right - at.left, at.bottom - at.top, TRACK);
		const color ink = c.hilite == inThumb ? color{125, 125, 125} : color{178, 178, 178};
		const int margin = std::max((across - 2 - 8) / 2, 1);
		const float left = vertical ? margin : 0, top = vertical ? 0 : margin;
		for (int y = 0; y < knob.h; y++)
			for (int x = 0; x < knob.w; x++)
				knob.at(x, y) = mix(TRACK, ink, inside(x + .5f, y + .5f, left, top, knob.w - left, knob.h - top, 4));
		show(knob, at);
	}
	if (part != inThumb) {
		for (int i = 0; i < 2; i++) {
			const rect at = i == 0 ? part_rect(start + 1, start + across) : part_rect(stop - across, stop - 1);
			const bool pressed = c.hilite == 20 + i;
			canvas arrow(at.right - at.left, at.bottom - at.top, pressed ? color{222, 222, 222} : TRACK);
			const color ink = !usable ? color{205, 205, 205} : pressed ? color{70, 70, 70} : color{125, 125, 125};
			const float cx = arrow.w / 2.f, cy = arrow.h / 2.f, tip = i == 0 ? -1.5f : 1.5f;
			if (vertical) {
				line(arrow, cx - 3, cy - tip, cx, cy + tip, 1.5f, ink);
				line(arrow, cx, cy + tip, cx + 3, cy - tip, 1.5f, ink);
			} else {
				line(arrow, cx - tip, cy - 3, cx + tip, cy, 1.5f, ink);
				line(arrow, cx + tip, cy, cx - tip, cy + 3, 1.5f, ink);
			}
			show(arrow, at);
		}
		paint({r.top, r.left, r.top + 1, r.right}, LINE);
		paint({r.bottom - 1, r.left, r.bottom, r.right}, LINE);
		paint({r.top, r.left, r.bottom, r.left + 1}, LINE);
		paint({r.top, r.right - 1, r.bottom, r.right}, LINE);
	}
	end();
	return true;
}


// A window's title, in the middle of its bar
static void draw_window_title(const window &win, const rect &bar, int font, int size, int face)
{
	const uint32 handle = ReadMacInt32(win.p + windowTitle);
	if (handle == 0 || ReadMacInt32(handle) == 0 || ReadMacInt8(ReadMacInt32(handle)) == 0)
		return;
	const auto put_text = [&]() {
		const uint32 p = data;
		for (int i = 0; i < 256; i++)
			WriteMacInt8(p + i, ReadMacInt8(ReadMacInt32(handle) + i));
		data += 256;
		return p;
	};
	push_word(font); w(0xa887);								// TextFont
	push_word(size); w(0xa88a);								// TextSize
	push_word(face); w(0xa888);								// TextFace
	push_word(1); w(0xa889);								// TextMode srcOr
	push_word(0); push(put_text()); w(0xa88c);				// StringWidth
	w(0x341f);												// move.w (sp)+,d2
	const int width = (int16)run(), height = bar.bottom - bar.top, room = bar.right - bar.left;
	if (width > room)
		return;
	set_color(win.active ? color{50, 50, 50} : color{160, 160, 160});
	push_word((bar.left + bar.right - width) / 2); push_word(bar.top + (height + (size ? 7 : 9)) / 2); w(0xa893);	// MoveTo
	push(put_text()); w(0xa884);							// DrawString
	run();
}

static void draw_bar(const window &win, const rect &bar)
{
	const int h = bar.bottom - bar.top;
	canvas c(1, h, WHITE);
	const bool smooth = ReadMacInt16(desk_pixmap() + 32) > 8;
	for (int y = 0; y < h; y++)
		c.at(0, y) = bar_color(y, h, win.active, smooth);
	show(c, {bar.top, bar.left, bar.bottom, bar.left + 1});
	for (int x = bar.left + 1, step = 1; x < bar.right; x += step) {		// QuickDraw stretches it
		step = bar.right - x;
		show(c, {bar.top, x, bar.bottom, x + step});
	}
}

// A small window with tools. Its title bar can be at the top or the left
static void draw_palette(uint32 p, int variant, int pressed, const M68kRegisters *caller)
{
	const uint32 port = ReadMacInt32(ReadMacInt32(caller->a[5]));
	window win;
	win.p = p;
	win.struc = region_box(ReadMacInt32(p + windowStruc));
	win.active = ReadMacInt8(p + windowHilited) != 0 || !(variant & 1);		// Those always look active
	win.go_away = ReadMacInt8(p + windowGoAway) != 0;
	win.zoom = (variant & 4) != 0;
	const rect c = region_box(ReadMacInt32(p + windowCont));
	rect s = win.struc;
	s.right--; s.bottom--;									// Its shadow
	const int top = c.top - s.top, side = c.left - s.left;
	if (c.bottom <= c.top || std::max(top, side) < 8 || std::max(top, side) > 24 || !begin(0, caller, ReadMacInt32(port + portClip)))
		return;
	const color edge = win.active ? color{150, 150, 150} : color{196, 196, 196}, shadow = {120, 120, 120};
	const bool at_top = top >= side;
	const rect bar = at_top ? rect{s.top, s.left, c.top, s.right} : rect{s.top, s.left, s.bottom, c.left};
	if (at_top)
		draw_bar(win, bar);
	else {
		paint(bar, win.active ? color{238, 238, 238} : color{246, 246, 246});
		paint({bar.top, bar.right - 1, bar.bottom, bar.right}, {200, 200, 200});
	}
	paint({s.top, s.left, s.top + 1, s.right}, edge);
	paint({s.top, s.left, s.bottom, s.left + 1}, edge);
	paint({s.top, s.right - 1, s.bottom, s.right}, edge);
	paint({s.bottom - 1, s.left, s.bottom, s.right}, edge);
	paint({s.top + 1, s.right, s.bottom + 1, s.right + 1}, shadow);
	paint({s.bottom, s.left + 1, s.bottom + 1, s.right + 1}, shadow);
	if (win.active)
		for (int i = 0; i < 2; i++) {						// Where the original has its boxes
			if (!(i ? win.zoom : win.go_away))
				continue;
			const int size = 9;
			rect at;
			if (at_top) {
				at.top = bar.top + (top - size) / 2;
				at.left = i ? bar.right - 4 - size : bar.left + 3;
			} else {
				at.left = bar.left + (side - size) / 2;
				at.top = i ? bar.bottom - 4 - size : bar.top + 4;
			}
			at.bottom = at.top + size; at.right = at.left + size;
			const bool down = i ? pressed == wInZoomIn || pressed == wInZoomOut : pressed == wInGoAway;
			const color fill = i ? down ? color{29, 145, 46} : color{40, 200, 64} : down ? color{191, 64, 58} : color{255, 95, 87};
			canvas button(size, size, {238, 238, 238});
			box(button, size / 2.f, fill, fill, i ? color{26, 171, 41} : color{224, 68, 62});
			show(button, at);
		}
	if (at_top)
		draw_window_title(win, {bar.top, bar.left + 16, bar.bottom, bar.right - 16}, 3, 9, 1);		// Geneva, bold
	end();
}

// The frame of a dialog, in the color of what's inside
static void draw_dialog(const window &win, const M68kRegisters *caller)
{
	const uint32 port = ReadMacInt32(ReadMacInt32(caller->a[5])), clip = ReadMacInt32(port + portClip);
	if (begin(0, caller, clip)) {
		const color fill = port_background(win.p), edge = {150, 150, 150};
		const rect &s = win.struc, c = region_box(ReadMacInt32(win.p + windowCont));
		paint({s.top + 1, s.left + 1, c.top, s.right - 1}, fill);
		paint({c.bottom, s.left + 1, s.bottom - 1, s.right - 1}, fill);
		paint({c.top, s.left + 1, c.bottom, c.left}, fill);
		paint({c.top, c.right, c.bottom, s.right - 1}, fill);
		if (c.top - s.top >= 16) {
			const rect bar = {s.top, s.left + 1, c.top - 3, s.right - 1};
			draw_bar(win, bar);
			draw_window_title(win, {bar.top, bar.left + 10, bar.bottom, bar.right - 10}, 0, 0, 0);
		}
		paint({s.top, s.left, s.top + 1, s.right}, edge);
		paint({s.bottom - 1, s.left, s.bottom, s.right}, edge);
		paint({s.top, s.left, s.bottom, s.left + 1}, edge);
		paint({s.top, s.right - 1, s.bottom, s.right}, edge);
		for (int i = 1; i < CORNER_ROWS; i++) {
			const int from = CORNER[i], to = std::max(CORNER[i - 1], from + 1);
			for (const int y : {s.top + i, s.bottom - 1 - i}) {
				paint({y, s.left + from, y + 1, s.left + to}, edge);
				paint({y, s.right - to, y + 1, s.right - from}, edge);
			}
		}
		end();
	}
	context = *caller;
	code = block + CODE;
	push(saved_clip); push(clip); w(0xa8dc);						// CopyRgn: as it was before before_window()
	run();
}

// The corner to resize a window with, and the lines where its scroll bars would be
static bool draw_grow_icon(uint32 p, int variant, const M68kRegisters *caller)
{
	window win;
	if (!can_draw() || !ReadMacInt8(p + windowVisible) || !get_window(p, variant, win) || win.dialog || !begin(p, caller))
		return false;
	const rect r = region_box(ReadMacInt32(p + windowCont));
	const int x = r.right - 15, y = r.bottom - 15;
	paint({r.top, x - 1, r.bottom, x}, LINE);
	paint({y - 1, r.left, y, r.right}, LINE);
	canvas grow(15, 15, win.active ? TRACK : WHITE);
	if (win.active)
		for (int i = 0; i < 3; i++)
			line(grow, 13, 3.5f + i * 3.5f, 3.5f + i * 3.5f, 13, 1, {150, 150, 150});
	show(grow, {y, x, r.bottom, r.right});
	end();
	return true;
}


/*
 *  What's on the screen
 */

struct screen_reader {
	uint32 base, row, table;
	int depth, left, top, w, h;

	screen_reader()
	{
		const uint32 map = desk_pixmap();
		base = ReadMacInt32(map);
		row = ReadMacInt16(map + 4) & 0x3fff;
		top = (int16)ReadMacInt16(map + 6); left = (int16)ReadMacInt16(map + 8);
		h = (int16)ReadMacInt16(map + 10) - top; w = (int16)ReadMacInt16(map + 12) - left;
		depth = ReadMacInt16(map + 32);
		table = ReadMacInt32(ReadMacInt32(map + 42));
	}
	bool black(int x, int y) const
	{
		x -= left; y -= top;
		if (x < 0 || y < 0 || x >= w || y >= h)
			return false;
		const uint32 p = base + y * row;
		if (depth == 32)
			return (ReadMacInt32(p + x * 4) & 0xffffff) == 0;
		if (depth == 16)
			return (ReadMacInt16(p + x * 2) & 0x7fff) == 0;
		if (depth != 8)
			return false;
		const uint32 entry = table + 8 + ReadMacInt8(p + x) * 8;
		return ReadMacInt16(entry + 2) == 0 && ReadMacInt16(entry + 4) == 0 && ReadMacInt16(entry + 6) == 0;
	}
};

// Turn black into blue, and leave white as it is
static void black_to_blue(const rect &r)
{
	push_word(37); w(0xa89c);								// PenMode addMax
	paint(r, {28, 116, 240});
	w(0xa89e);												// PenNormal
}


/*
 *  Menus
 */

static void after_menu(const M68kRegisters *r)
{
	const uint32 sp = r->a[7];
	const int message = (int16)ReadMacInt16(sp + 20);
	const uint32 p = ReadMacInt32(sp + 12);
	if (message > 1 || !can_draw() || !p)					// Draw, choose
		return;
	const rect m = {(int16)ReadMacInt16(p), (int16)ReadMacInt16(p + 2), (int16)ReadMacInt16(p + 4), (int16)ReadMacInt16(p + 6)};
	if (m.right - m.left < 16 || m.bottom <= m.top)
		return;
	// The highlighted item is black at both sides. The mouse pointer can be in front of one
	const screen_reader screen;
	int from = -1, to = -1;
	for (int y = std::max(m.top, 0); y < m.bottom; y++)
		if (screen.black(m.left + 1, y) || screen.black(m.right - 2, y)) {
			if (from < 0)
				from = y;
			to = y + 1;
		}
	const bool found = to - from >= 8;
	if (message == 1 && !found)
		return;
	if (!begin(0, r))
		return;
	if (found)
		black_to_blue({from, m.left, to, m.right});
	if (message == 0) {
		const color edge = {188, 188, 188}, shadow = {150, 150, 150};
		paint({m.top - 1, m.left - 1, m.top, m.right + 1}, edge);
		paint({m.bottom, m.left - 1, m.bottom + 1, m.right + 1}, edge);
		paint({m.top - 1, m.left - 1, m.bottom + 1, m.left}, edge);
		paint({m.top - 1, m.right, m.bottom + 1, m.right + 1}, edge);
		paint({m.top + 2, m.right + 1, m.bottom + 2, m.right + 2}, shadow);
		paint({m.bottom + 1, m.left + 2, m.bottom + 2, m.right + 2}, shadow);
	}
	end();
}

static void after_menu_bar(const M68kRegisters *r)
{
	const int message = (int16)ReadMacInt16(r->a[7] + 10), height = (int16)ReadMacInt16(0xbaa);		// MBarHeight
	if ((message != 0 && message != 5) || height < 10 || !can_draw())		// Draw, highlight a title
		return;
	const screen_reader screen;
	int from = -1, to = -1;
	for (int x = 8; x < screen.w - 8; x++)
		if (screen.black(x, 1) || screen.black(x, height - 2)) {
			if (from < 0)
				from = x;
			to = x + 1;
		}
	if (!begin(0, r))
		return;
	if (to - from >= 8)
		black_to_blue({1, from, height - 1, to});
	paint({height - 1, 0, height, screen.w}, {196, 196, 196});
	end();
}

static void after_popup(uint32 handle, const M68kRegisters *r)
{
	control c;
	if (!can_draw() || !get_control(handle, c) || !begin(c, r))
		return;
	// The box starts after the title; its frame is still the original's
	const screen_reader screen;
	rect b = c.r;
	const int middle = (b.top + b.bottom) / 2;
	int top = -1;
	for (int y = b.top; y < b.top + 4 && top < 0; y++)
		if (screen.black(b.right - 12, y) && screen.black(b.right - 20, y))
			top = y;
	if (top >= 0) {
		int left = b.right - 12, right = b.right - 12, bottom = middle;
		while (left > b.left && screen.black(left - 1, top))
			left--;
		while (right < b.right - 1 && screen.black(right + 1, top))
			right++;
		while (bottom < b.bottom && !screen.black(left + 4, bottom))
			bottom++;
		if (right - left >= 30 && bottom - top >= 12) {
			const color edge = c.off ? color{214, 214, 214} : color{182, 182, 182}, soft = {225, 225, 225};
			paint({top, left, top + 1, right + 1}, edge);
			paint({bottom, left, bottom + 1, right + 1}, edge);
			paint({top, left, bottom + 1, left + 1}, edge);
			paint({top, right, bottom + 1, right + 1}, edge);
			paint({top + 2, right + 1, bottom + 2, right + 2}, soft);		// The shadow
			paint({bottom + 1, left + 2, bottom + 2, right + 2}, soft);
			// The arrows, on a blue square
			const int size = bottom - top - 1, width = std::min(size, 18);
			canvas arrows(width, size, WHITE);
			if (c.off)
				box(arrows, 3, {240, 240, 240}, {240, 240, 240}, {225, 225, 225});
			else
				box(arrows, 3, BLUE_TOP, BLUE_BOTTOM, BLUE_EDGE);
			const color ink = c.off ? color{170, 170, 170} : WHITE;
			const float cx = width / 2.f, cy = size / 2.f;
			line(arrows, cx - 2.5f, cy - 2, cx, cy - 4.5f, 1.4f, ink);
			line(arrows, cx, cy - 4.5f, cx + 2.5f, cy - 2, 1.4f, ink);
			line(arrows, cx - 2.5f, cy + 2, cx, cy + 4.5f, 1.4f, ink);
			line(arrows, cx, cy + 4.5f, cx + 2.5f, cy + 2, 1.4f, ink);
			show(arrows, {top + 1, right - width, bottom, right});
		}
	}
	end();
}


/*
 *  The calls from the old Mac
 */

// Is this the ring around a default button? Then the button becomes blue instead
static bool is_ring(const M68kRegisters *r)
{
	if (!can_draw() || buttons.empty())
		return false;
	const uint32 port = ReadMacInt32(ReadMacInt32(r->a[5])), p = ReadMacInt32(r->a[7] + 8);
	if ((int16)ReadMacInt16(port + 52) != 3 || (int16)ReadMacInt16(port + 54) != 3)			// pnSize
		return false;
	for (uint32 handle : buttons) {
		const uint32 c = ReadMacInt32(handle);
		if (c == 0 || ReadMacInt32(c + ctlOwner) != port)
			continue;
		bool same = true;
		for (int i = 0; i < 4; i++)
			same &= (int16)ReadMacInt16(p + i * 2) == (int16)ReadMacInt16(c + ctlRect + i * 2) + (i < 2 ? -4 : 4);
		if (!same)
			continue;
		if (default_buttons.insert(handle).second)
			draw_button(handle, 0, r);
		return true;
	}
	return false;
}

// a7: return address, param (long), message, window or control (long), variant, result (long).
// If this leaves something in d0, the original doesn't run
void ModernLookBefore(M68kRegisters *r)
{
	const int kind = r->d[0];
	r->d[0] = 0;
	const uint32 sp = r->a[7];
	if (kind == LOOK_RING) {
		r->a[0] = round_rect;
		r->d[0] = is_ring(r);
		return;
	}
	const uint32 param = ReadMacInt32(sp + 4), p = ReadMacInt32(sp + 10);
	const int message = (int16)ReadMacInt16(sp + 8), variant = ReadMacInt16(sp + 14);
	if (kind == LOOK_WINDOW) {
		if (message == wDrawGIcon)
			r->d[0] = draw_grow_icon(p, variant, r);
		else
			before_window(r);
	} else if (kind == LOOK_BUTTON) {
		if (message == cInit || message == cDispose) {
			buttons.erase(p);
			default_buttons.erase(p);
		}
		if ((variant & 7) == 0 && message != cDispose)
			buttons.insert(p);
		if (message == cDraw)
			r->d[0] = draw_button(p, variant, r);
	} else if (kind == LOOK_SCROLL_BAR && message == cDraw)
		r->d[0] = draw_scroll_bar(p, r->a[0] + 6, variant, param & 0xffff, r);
	if (r->d[0])
		WriteMacInt32(sp + 16, 0);
}

void ModernLookAfter(M68kRegisters *r)
{
	const int kind = r->d[0];
	const uint32 sp = r->a[7];
	if (!active || !block)
		return;
	if (kind == LOOK_MENU) {
		after_menu(r);
		return;
	}
	if (kind == LOOK_MENU_BAR) {
		after_menu_bar(r);
		return;
	}
	const uint32 param = ReadMacInt32(sp + 4), p = ReadMacInt32(sp + 10);
	const int message = (int16)ReadMacInt16(sp + 8), variant = ReadMacInt16(sp + 14);
	if (kind == LOOK_SCROLL_BAR && message == cPosition)
		draw_scroll_bar(p, ReadMacInt32(ReadMacInt32(ReadMacInt32(p) + 24)) + 12, variant, 0, r);
	else if (kind == LOOK_POPUP && message == cDraw)
		after_popup(p, r);
	else if (kind == LOOK_PALETTE && message == wDraw && ReadMacInt8(p + windowVisible) && can_draw())
		draw_palette(p, variant, param & 0xffff, r);
	if (kind != LOOK_WINDOW)
		return;
	window win;
	if (is_drawing(sp, win) && win.dialog)
		draw_dialog(win, r);
	else if (is_drawing(sp, win))
		draw_window(win, param & 0xffff, r);
	else if (message == wHit && get_window(p, variant, win))
		WriteMacInt32(sp + 16, hit(win, (int16)(param >> 16), (int16)param, ReadMacInt32(sp + 16)));
	else if (message == wCalcRgns && get_window(p, variant, win))
		round_corners(win, r);
}
