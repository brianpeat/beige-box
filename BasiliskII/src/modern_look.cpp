/*
 *  modern_look.cpp - Beige Box: an OS X look for the old Mac's windows
 *
 *  The old Mac draws its windows with a small routine, the resource 'WDEF' 0. When it is
 *  loaded, its first instruction becomes a call to our own code (in slot_rom.cpp), which
 *  runs the original and then ModernLookWindow(). That draws over the title bar and frame,
 *  with pictures made here that QuickDraw copies to the screen, so windows in front
 *  and other screen depths are handled as usual. Nothing on the old Mac's disk is changed.
 */

#include "sysdeps.h"

#include <math.h>
#include <string.h>

#include <algorithm>
#include <atomic>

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
enum { wDraw = 0, wHit = 1, wCalcRgns = 2 };
enum { wInDrag = 2, wInGoAway = 4, wInZoomIn = 5, wInZoomOut = 6 };

static const int BUTTON_X = 9, BUTTON_SIZE = 12, BUTTON_STEP = 20;
static const int LEFT = 64;						// Width of the picture with the buttons
static const int MAX_HEIGHT = 40;

// Our memory in the old Mac's system heap
static const uint32 CODE = 0, CODE_SIZE = 0x800, DATA = 0x800, PIXELS = 0x1000;
static const uint32 BLOCK_SIZE = PIXELS + LEFT * MAX_HEIGHT * 4;
static uint32 block = 0;
static uint32 saved_clip = 0, corner = 0;		// Regions

static std::atomic<bool> wanted(false);			// Set by the host
static bool active = false;						// What the old Mac's windows look like now
static int redraws = 0;							// How often everything still has to be redrawn

// How far the rows of the title bar are cut off at the top corners
static const int CORNER[] = {5, 3, 2, 1, 1};
static const int CORNER_ROWS = sizeof(CORNER) / sizeof(CORNER[0]);

struct color { uint8 r, g, b; };
struct rect { int top, left, bottom, right; };


void ModernLookReset(void)
{
	block = saved_clip = corner = 0;
	active = false;
	redraws = 0;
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
	if (type != FOURCC('W','D','E','F') || id != 0)
		return;
	// Apple's start with a branch over a 12 byte header; small ones belong to a theme program
	static const uint8 head[] = {0x60, 0x0a, 0x00, 0x00};
	if (size < 1000 || memcmp(p, head, sizeof(head)) != 0)
		return;
	const uint32 to = SlotROMWindowProc;
	const uint8 call[] = {0x4e, 0xb9, uint8(to >> 24), uint8(to >> 16), uint8(to >> 8), uint8(to)};	// jsr
	memcpy(p, call, sizeof(call));
	FlushCodeCache(p, sizeof(call));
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
	static const uint16 make[] = {0x42a7, 0xa8d8, 0x42a7, 0xa8d8, 0x241f, 0x261f, 0x4e75};	// NewRgn twice, d2 and d3
	for (int i = 0; i < 7; i++)
		WriteMacInt16(p + i * 2, make[i]);
	r = *caller;
	Execute68k(p, &r);
	saved_clip = r.d[2];
	corner = r.d[3];
	if (saved_clip && corner)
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
};

static rect region_box(uint32 handle)
{
	const uint32 p = ReadMacInt32(handle);
	return {(int16)ReadMacInt16(p + 2), (int16)ReadMacInt16(p + 4), (int16)ReadMacInt16(p + 6), (int16)ReadMacInt16(p + 8)};
}

// Returns false for windows without a normal title bar
static bool get_window(uint32 p, uint16 variant, window &win)
{
	if (variant & 3)
		return false;			// Dialogs and plain boxes
	win.p = p;
	win.struc = region_box(ReadMacInt32(p + windowStruc));
	const rect cont = region_box(ReadMacInt32(p + windowCont));
	win.active = ReadMacInt8(p + windowHilited) != 0;
	win.go_away = ReadMacInt8(p + windowGoAway) != 0;
	win.zoom = (variant & 8) != 0 && ReadMacInt8(p + windowZoom) != 0;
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
	if (v < win.bar.top || v >= win.bar.bottom || h < win.bar.left || h >= win.bar.right || original == 0)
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
	for (int side = 0; side < 2; side++)
		for (int y = 0; y < CORNER_ROWS; y++) {
			// The right side has the shadow too
			const rect r = side ? rect{s.top + y, s.right - CORNER[y], s.top + y + 1, s.right + (y > 0)}
			                    : rect{s.top + y, s.left, s.top + y + 1, s.left + CORNER[y]};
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
void ModernLookBefore(M68kRegisters *r)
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

// a7: return address, param (long), message, window (long), variant, result (long)
void ModernLookWindow(M68kRegisters *r)
{
	const uint32 sp = r->a[7];
	const uint32 param = ReadMacInt32(sp + 4), p = ReadMacInt32(sp + 10);
	const int message = (int16)ReadMacInt16(sp + 8);
	window win;
	if (!active)
		return;
	if (is_drawing(sp, win))
		draw_window(win, param & 0xffff, r);
	else if (block && message == wHit && get_window(p, ReadMacInt16(sp + 14), win))
		WriteMacInt32(sp + 16, hit(win, (int16)(param >> 16), (int16)param, ReadMacInt32(sp + 16)));
	else if (block && message == wCalcRgns && get_window(p, ReadMacInt16(sp + 14), win))
		round_corners(win, r);
}
