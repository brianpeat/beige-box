#!/usr/bin/env python3
"""Makes "Beige Box Modern", a Kaleidoscope theme for System 7 that looks a bit
more like today's macOS.

    python3 make_theme.py "Beige Box Modern.bin" [preview.png]

The result is a MacBinary file: copy it to the old Mac, or decode it with
StuffIt Expander, and put the theme in the Kaleidoscope Schemes folder.

Needs Pillow. Everything is drawn here; nothing comes from another theme. The
resources follow the "K2 Scheme Reference" that comes with Kaleidoscope.
"""

import struct
import sys
from PIL import Image, ImageDraw

NAME = 'Beige Box Modern'

# Colors
WINDOW = (236, 236, 236)        # Dialogs, and the frames around them
TITLE = (246, 246, 246)
TITLE_INACTIVE = (240, 240, 240)
EDGE = (176, 176, 176)
EDGE_INACTIVE = (204, 204, 204)
LINE = (216, 216, 216)
WHITE = (255, 255, 255)
TEXT = (30, 30, 30)
TEXT_INACTIVE = (160, 160, 160)
BLUE = (10, 122, 255)
BLUE_DARK = (0, 92, 204)
TRACK = (250, 250, 250)         # Behind scroll bars
CLEAR = (0, 0, 0, 0)

SYSTEM_HEAP = 0x40 << 24        # Resource attribute that every part of a theme needs
SCALE = 8                       # Shapes are drawn this much larger, then reduced

resources = {}                  # (type, id): bytes
pictures = {}                   # id: Image, for the preview


# --- Drawing ---------------------------------------------------------------

class Canvas:
    """A small picture; coordinates are in points between the pixels."""

    def __init__(self, w, h, background=CLEAR):
        self.image = Image.new('RGBA', (w, h), background)

    def shape(self, draw):
        w, h = self.image.size
        layer = Image.new('L', (w * SCALE, h * SCALE), 0)
        draw(ImageDraw.Draw(layer))
        return layer.resize((w, h), Image.BOX)

    def paint(self, coverage, color):
        base = self.image.load()
        cover = coverage.load()
        for y in range(self.image.height):
            for x in range(self.image.width):
                a = cover[x, y] / 255
                if a == 0:
                    continue
                r, g, b, old = base[x, y]
                old /= 255
                total = a + old * (1 - a)
                mix = [round((c * a + d * old * (1 - a)) / total) for c, d in zip(color, (r, g, b))]
                base[x, y] = (*mix, round(total * 255))
        return self

    def rect(self, x0, y0, x1, y1, color):
        ImageDraw.Draw(self.image).rectangle((x0, y0, x1 - 1, y1 - 1), fill=color)
        return self

    def rounded(self, x0, y0, x1, y1, radius, color, corners=(True,) * 4):
        s = SCALE
        return self.paint(self.shape(lambda d: d.rounded_rectangle(
            (x0 * s, y0 * s, x1 * s - 1, y1 * s - 1), radius * s, fill=255, corners=corners)), color)

    def framed(self, x0, y0, x1, y1, radius, edge, fill, width=1, corners=(True,) * 4):
        self.rounded(x0, y0, x1, y1, radius, edge, corners)
        return self.rounded(x0 + width, y0 + width, x1 - width, y1 - width,
                            max(radius - width, 0), fill, corners)

    def line(self, points, width, color):
        s = SCALE

        def draw(d):
            scaled = [(x * s, y * s) for x, y in points]
            d.line(scaled, fill=255, width=round(width * s))
            r = width * s / 2
            for x, y in scaled:
                d.ellipse((x - r, y - r, x + r, y + r), fill=255)
        return self.paint(self.shape(draw), color)

    def cut(self, x0, y0, x1, y1, radius):
        """Makes a hole."""
        s = SCALE
        hole = self.shape(lambda d: d.rounded_rectangle((x0 * s, y0 * s, x1 * s - 1, y1 * s - 1),
                                                        radius * s, fill=255)).load()
        for y in range(self.image.height):
            for x in range(self.image.width):
                if hole[x, y] >= 128:
                    self.image.putpixel((x, y), CLEAR)
        return self

    def dot(self, x, y, color):
        self.image.putpixel((x, y), (*color, 255))
        return self

    def paste(self, other, x, y):
        self.image.alpha_composite(other.image, (x, y))
        return self


# --- Resources -------------------------------------------------------------

def color_table(colors):
    out = struct.pack('>IHH', 0, 0, len(colors) - 1)
    for i, (r, g, b) in enumerate(colors):
        out += struct.pack('>4H', i, r * 257, g * 257, b * 257)
    return out


def indexed(image):
    """Color list, bits per pixel, bytes per row and pixels of a picture."""
    pixels = [p[:3] if p[3] >= 128 else WHITE for p in zip(*[iter(image.tobytes())] * 4)]
    colors = [WHITE] + sorted(set(pixels) - {WHITE}, reverse=True)
    if len(colors) > 256:
        raise ValueError('too many colors')
    bits = next(b for b in (1, 2, 4, 8) if len(colors) <= 1 << b)
    index = {c: i for i, c in enumerate(colors)}
    w, h = image.size
    row_bytes = (w * bits + 15) // 16 * 2
    data = b''
    for y in range(h):
        value = 0
        for x in range(w):
            value = value << bits | index[pixels[y * w + x]]
        data += (value << (row_bytes * 8 - w * bits)).to_bytes(row_bytes, 'big')
    return colors, bits, row_bytes, data


def bitmap(image, test):
    w, h = image.size
    row_bytes = (w + 15) // 16 * 2
    data = b''
    for y in range(h):
        value = 0
        for x in range(w):
            value = value << 1 | bool(test(image.getpixel((x, y))))
        data += (value << (row_bytes * 8 - w)).to_bytes(row_bytes, 'big')
    return row_bytes, data


def pix_map(row_bytes, w, h, bits, table=0):
    return struct.pack('>IH4hHHIIIHHHHIII', 0, row_bytes | 0x8000, 0, 0, h, w, 0, 0, 0,
                       0x480000, 0x480000, 0, bits, 1, bits, 0, table, 0)


def cicn(rid, canvas):
    image = canvas.image
    w, h = image.size
    colors, bits, row_bytes, data = indexed(image)
    mask_bytes, mask = bitmap(image, lambda p: p[3] >= 128)
    _, black = bitmap(image, lambda p: p[3] >= 128 and sum(p[:3]) < 480)
    bounds = struct.pack('>IH4h', 0, mask_bytes, 0, 0, h, w)
    resources['cicn', rid] = (pix_map(row_bytes, w, h, bits) + bounds + bounds + bytes(4) +
                              mask + black + color_table(colors) + data)
    pictures[rid] = image


def ppat(rid, canvas):
    image = canvas.image
    w, h = image.size
    colors, bits, row_bytes, data = indexed(image)
    table = 28 + 50 + len(data)
    resources['ppat', rid] = (struct.pack('>HIIIHI8s', 1, 28, 78, 0, 0, 0, b'\xaa\x55' * 4) +
                              pix_map(row_bytes, w, h, bits, table) + data + color_table(colors))


def cinf(rid, corner, side, fill, text, tile=0):
    """fill and text are (x, y) of the pixels that hold those colors."""
    resources['cinf', rid] = struct.pack('>4B7h', corner, side, tile, 0, 0,
                                         fill[1], fill[0], text[1], text[0], 0, 0)


def control(rid, canvas, corner, side, text, fill=None):
    """A stretchable control. The middle is one color; a pixel there holds the
    text color, which is never seen."""
    w, h = canvas.image.size
    x, y = w // 2, h // 2
    if fill:
        canvas.dot(x, y, fill)
    canvas.dot(x + 1, y, text)
    cicn(rid, canvas)
    cinf(rid, corner, side, (x, y), (x + 1, y))


CONTENT, CLOSE, ZOOM, COLLAPSE, TITLE_TEXT, GROW_LEFT, GROW_RIGHT = range(7)
EDGE_PART, CAP, CLOSE_PART, ZOOM_PART, COLLAPSE_PART, TITLE_PART, TITLE_CAP = range(7)
STRETCH, CRUMPLE, STRETCH_BACK = 8, 10, 11


def stretch(start, end):
    """One pixel to stretch, which is the fastest, and the rest left out."""
    return [(STRETCH, start + 1), (EDGE_PART, end)]


def wnd(rid, rects, top, bottom, left, right):
    """rects: {code: (x0, y0, x1, y1)}; the sides: [(part, where it ends)]."""
    out = struct.pack('>h', len(rects) - 1)
    for code, (x0, y0, x1, y1) in rects.items():
        out += struct.pack('>h4h', code, y0, x0, y1, x1)
    for side in (top, bottom, left, right):
        out += struct.pack('>h', len(side) - 1)
        for part, border in side:
            out += struct.pack('>hh', part, border)
    resources['wnd#', rid] = out


# --- Windows ---------------------------------------------------------------

RED, YELLOW, GREEN = (255, 95, 87), (254, 188, 46), (40, 200, 64)
LIGHTS = {CLOSE: (RED, (226, 70, 62), (112, 10, 6)),
          COLLAPSE: (YELLOW, (223, 160, 35), (125, 78, 0)),
          ZOOM: (GREEN, (28, 170, 44), (0, 84, 12))}


def light(kind, w, h, size, state='active', background=TITLE):
    """One of the three round buttons, centered in a w x h box."""
    c = Canvas(w, h, (*background, 255))
    x0, y0 = (w - size) / 2, (h - size) / 2
    fill, edge, glyph = LIGHTS[kind]
    if state == 'inactive':
        fill, edge = (214, 214, 214), (196, 196, 196)
    if state == 'pressed':
        fill = tuple(v * 4 // 5 for v in fill)
        edge = tuple(v * 4 // 5 for v in edge)
    c.framed(x0, y0, x0 + size, y0 + size, size / 2, edge, fill)
    if state == 'pressed':
        x, y, r = w / 2, h / 2, size / 5
        if kind == CLOSE:
            c.line([(x - r, y - r), (x + r, y + r)], 1.3, glyph)
            c.line([(x - r, y + r), (x + r, y - r)], 1.3, glyph)
        else:
            c.line([(x - r * 1.4, y), (x + r * 1.4, y)], 1.3, glyph)
            if kind == ZOOM:
                c.line([(x, y - r * 1.4), (x, y + r * 1.4)], 1.3, glyph)
    return c


def light_states(rid, alternate_rid, w, h, size):
    row = Canvas(w * 3, h)
    for i, kind in enumerate((CLOSE, ZOOM, COLLAPSE)):
        row.paste(light(kind, w, h, size, 'pressed'), i * w, 0)
    cicn(rid, row)
    grid = Canvas(w * 2, h * 2)
    for i in range(2):
        grid.paste(light(ZOOM, w, h, size), i * w, 0)
        grid.paste(light(ZOOM, w, h, size, 'pressed'), i * w, h)
    cicn(alternate_rid, grid)


def content(canvas, x0, y0, x1, y1, active, title):
    """The content area is never drawn: Kaleidoscope takes the color of the title
    from its first pixel, and that of the embossing from the others."""
    canvas.rect(x0, y0, x1, y1, (*title, 255))
    canvas.dot(x0, y0, TEXT if active else TEXT_INACTIVE)


def frame(w, h, bar, radius, active, bottom=1, bottom_radius=1):
    """A window: title bar, thin edge, content."""
    edge = EDGE if active else EDGE_INACTIVE
    title = TITLE if active else TITLE_INACTIVE
    c = Canvas(w, h)
    c.rounded(0, 0, w, h / 2 + 1, radius, edge, (True, True, False, False))
    c.rounded(0, h / 2, w, h, bottom_radius, edge, (False, False, True, True))
    c.rounded(1, 1, w - 1, h / 2 + 1, radius - 1, title, (True, True, False, False))
    c.rounded(1, h / 2, w - 1, h - 1, max(bottom_radius - 1, 0), title, (False, False, True, True))
    content(c, 1, bar, w - 1, h - bottom, active, title)
    return c


def document(rid, collapsed):
    bar, w, cell, step = 23, 148, 15, 20
    foot = 5 if collapsed else 1
    h = bar + 6 + foot
    first = 8
    boxes = {kind: (first + i * step, 4, first + i * step + cell, 4 + cell)
             for i, kind in enumerate((CLOSE, COLLAPSE, ZOOM))}
    for active in (False, True):
        c = frame(w, h, bar, 9, active, bottom=foot, bottom_radius=5 if collapsed else 1)
        if not collapsed:
            c.rect(1, bar - 1, w - 1, bar, (*LINE, 255))
        for kind, (x0, y0, _, _) in boxes.items():
            c.paste(light(kind, cell, cell, 12, 'active' if active else 'inactive',
                          TITLE if active else TITLE_INACTIVE), x0, y0)
        cicn(rid + active, c)
    start = first + 3 * step                        # 68
    wnd(rid, {CONTENT: (1, bar, w - 1, h - foot), **boxes, TITLE_TEXT: (start + 9, 4, start + 10, 20)},
        [(EDGE_PART, 0), (CAP, first), (CLOSE_PART, first + step), (COLLAPSE_PART, first + 2 * step),
         (ZOOM_PART, start), (STRETCH, start + 1), (TITLE_CAP, start + 9), (TITLE_PART, start + 10),
         (TITLE_CAP, start + 18), (STRETCH_BACK, start + 19), (CRUMPLE, w - 9), (CAP, w)],
        [(EDGE_PART, 0), (CAP, 9), *stretch(9, w - 9), (CAP, w)],
        [(EDGE_PART, bar), *stretch(bar, h - foot)], [(EDGE_PART, bar), *stretch(bar, h - foot)])


def dialog(rid):
    w, h, b = 36, 36, 8
    for active in (False, True):
        c = Canvas(w, h).framed(0, 0, w, h, 8, EDGE if active else EDGE_INACTIVE, WINDOW)
        cicn(rid + active, c)
    ends = [(EDGE_PART, 0), (CAP, 9), *stretch(9, w - 9), (CAP, w)]
    sides = [(EDGE_PART, b), *stretch(b, h - b)]
    wnd(rid, {CONTENT: (b, b, w - b, h - b)}, ends, ends, sides, sides)


def movable(rid):
    w, h, b, bar = 50, 42, 8, 26
    for active in (False, True):
        c = Canvas(w, h).framed(0, 0, w, h, 9, EDGE if active else EDGE_INACTIVE, WINDOW)
        content(c, b, bar, w - b, h - b, active, WINDOW)
        cicn(rid + active, c)
    middle = w // 2
    sides = [(EDGE_PART, bar), *stretch(bar, h - b)]
    wnd(rid, {CONTENT: (b, bar, w - b, h - b), TITLE_TEXT: (middle, 5, middle + 1, 21)},
        [(EDGE_PART, 0), (CAP, 10), (STRETCH, 11), (TITLE_CAP, middle), (TITLE_PART, middle + 1),
         (TITLE_CAP, w - 11), (STRETCH_BACK, w - 10), (CAP, w)],
        [(EDGE_PART, 0), (CAP, 10), *stretch(10, w - 10), (CAP, w)], sides, sides)


def utility(rid, titled):
    bar, cw, ch, step, first = 16, 11, 12, 14, 4
    start = first + 3 * step                        # 46
    w = start + 12 + 5 if titled else start + 1 + 5
    h = bar + 5
    boxes = {kind: (first + i * step, 2, first + i * step + cw, 2 + ch)
             for i, kind in enumerate((CLOSE, COLLAPSE, ZOOM))}
    for active in (False, True):
        c = frame(w, h, bar, 5, active)
        c.rect(1, bar - 1, w - 1, bar, (*LINE, 255))
        for kind, (x0, y0, _, _) in boxes.items():
            c.paste(light(kind, cw, ch, 9, 'active' if active else 'inactive',
                          TITLE if active else TITLE_INACTIVE), x0, y0)
        cicn(rid + active, c)
    top = [(EDGE_PART, 0), (CAP, first), (CLOSE_PART, first + step), (COLLAPSE_PART, first + 2 * step),
           (ZOOM_PART, start), (STRETCH, start + 1)]
    rects = {CONTENT: (1, bar, w - 1, h - 1), **boxes}
    if titled:
        rects[TITLE_TEXT] = (start + 6, 2, start + 7, 14)
        top += [(TITLE_CAP, start + 6), (TITLE_PART, start + 7), (TITLE_CAP, start + 11),
                (STRETCH_BACK, start + 12)]
    top.append((CAP, w))
    sides = [(EDGE_PART, bar), *stretch(bar, h - 1)]
    wnd(rid, rects, top, [(EDGE_PART, 0), (CAP, 5), *stretch(5, w - 5), (CAP, w)], sides, sides)


def side_utility(rid):
    bar, cw, ch, step, first = 16, 12, 11, 14, 4
    start = first + 3 * step
    w, h = bar + 5, start + 1 + 5
    boxes = {kind: (2, first + i * step, 2 + cw, first + i * step + ch)
             for i, kind in enumerate((CLOSE, COLLAPSE, ZOOM))}
    for active in (False, True):
        title = TITLE if active else TITLE_INACTIVE
        c = Canvas(w, h).framed(0, 0, w, h, 5, EDGE if active else EDGE_INACTIVE, title,
                                corners=(True, False, False, True))
        c.rect(bar - 1, 1, bar, h - 1, (*LINE, 255))
        content(c, bar, 1, w - 1, h - 1, active, title)
        for kind, (x0, y0, _, _) in boxes.items():
            c.paste(light(kind, cw, ch, 9, 'active' if active else 'inactive', title), x0, y0)
        cicn(rid + active, c)
    ends = [(EDGE_PART, bar), *stretch(bar, w - 1)]
    wnd(rid, {CONTENT: (bar, 1, w - 1, h - 1), **boxes}, ends, ends,
        [(EDGE_PART, 0), (CAP, first), (CLOSE_PART, first + step), (COLLAPSE_PART, first + 2 * step),
         (ZOOM_PART, start), (STRETCH, start + 1), (CAP, h)],
        [(EDGE_PART, 0), (CAP, 1), *stretch(1, h - 1), (CAP, h)])


def popup_window(rid):
    w, h, bar = 64, 60, 24
    c = Canvas(w, h)
    c.framed(16, 0, 48, bar, 7, EDGE, TITLE, corners=(True, True, False, False))
    c.framed(0, bar - 4, w, h, 0, EDGE, TITLE)
    c.rect(17, bar - 5, 47, bar - 2, (*TITLE, 255))
    content(c, 1, bar, w - 1, h, True, TITLE)
    for i in (5, 9):
        c.line([(2, bar + i), (1 + i, bar + 1)], 1, EDGE)
        c.line([(w - 2, bar + i), (w - 1 - i, bar + 1)], 1, EDGE)
    cicn(rid, c)
    sides = [(EDGE_PART, bar), *stretch(bar, h)]
    wnd(rid, {CONTENT: (1, bar, w - 1, h), TITLE_TEXT: (31, 3, 32, 19),
              GROW_LEFT: (1, bar, 16, bar + 15), GROW_RIGHT: (w - 16, bar, w - 1, bar + 15)},
        [(EDGE_PART, 0), (CAP, 14), (STRETCH, 15), (TITLE_CAP, 31), (TITLE_PART, 32),
         (TITLE_CAP, 49), (STRETCH_BACK, 50), (CAP, w)],
        [(EDGE_PART, 0), *stretch(0, w)], sides, sides)


def grow_box(rid, size, background=TRACK):
    for active in (False, True):
        c = Canvas(size, size, (*background, 255))
        if background == WINDOW:                    # A triangle, clear of any button
            for y in range(size):
                for x in range(size - y - 1):
                    c.image.putpixel((x, y), CLEAR)
        elif size > 12:
            c.rect(0, 0, size, 1, (*LINE, 255)).rect(0, 0, 1, size, (*LINE, 255))
        if active:
            for i in ((4, 8) if size > 12 else (4,)):
                c.line([(size - 4 - i, size - 3), (size - 3, size - 4 - i)], 1, (150, 150, 150))
        cicn(rid + active, c)


def windows():
    document(-14336, False)
    document(-14332, True)
    light_states(-14330, -14329, 15, 15, 12)
    grow_box(-14334, 17)
    dialog(-14328)
    dialog(-14326)
    movable(-14324)
    movable(-14322)
    grow_box(-14310, 16, WINDOW)
    utility(-14304, True)
    utility(-14300, True)
    light_states(-14298, -14297, 11, 12, 9)
    grow_box(-14302, 16)
    side_utility(-14296)
    side_utility(-14292)
    light_states(-14290, -14289, 12, 11, 9)
    grow_box(-14294, 16)
    utility(-14288, False)
    utility(-14284, False)
    grow_box(-14286, 11)
    grow_box(-14278, 11)
    popup_window(-12320)


# --- Menus -----------------------------------------------------------------

def menus():
    menu = (248, 248, 248)

    def bar(rid, highlight, text):
        c = Canvas(16, 16, (*TITLE, 255))
        if highlight:
            c.rounded(0, 1, 16, 15, 4, (214, 214, 214))
        c.rect(0, 15, 16, 16, (*LINE, 255))
        control(rid, c, 5, 2, text)
    bar(-12240, False, TEXT)
    bar(-12239, False, TEXT)
    bar(-12238, True, TEXT)
    # System 7 adds its own black shadow on the right, whatever the theme
    for rid in (-12237, -12234):            # Pulled down from the menu bar, elsewhere
        control(rid, Canvas(24, 24).framed(0, 0, 24, 24, 6, EDGE, menu), 7, 1, TEXT)
        control(rid + 1, Canvas(24, 16, (*menu, 255)).rounded(3, 0, 21, 16, 4, BLUE), 7, 3, WHITE)
        control(rid + 2, Canvas(24, 5, (*menu, 255)).rect(8, 2, 16, 3, (*LINE, 255)), 9, 0, LINE, menu)
    for rid, color in ((-12231, EDGE), (-12230, BLUE), (-12229, LINE)):
        c = Canvas(6, 20)
        for y in (5, 9, 13):
            c.rect(2, y, 4, y + 2, (*color, 255))
        cicn(rid, c)


# --- Buttons, check boxes and so on ----------------------------------------

STATES = ('inactive', 'normal', 'pressed')


def buttons():
    look = {'inactive': (LINE, (243, 243, 243), TEXT_INACTIVE),
            'normal': ((190, 190, 190), WHITE, TEXT),
            'pressed': (BLUE_DARK, BLUE, WHITE)}
    on = {'inactive': (LINE, (214, 226, 242), TEXT_INACTIVE),
          'normal': (BLUE_DARK, (74, 156, 255), WHITE),
          'pressed': (BLUE_DARK, BLUE_DARK, WHITE)}
    for i, state in enumerate(STATES):
        edge, fill, text = look[state]
        control(-10240 + i, Canvas(51, 20).framed(0, 0, 51, 20, 6, edge, fill), 7, 2, text)
        for base, h in ((-10176, 19), (-10167, 32), (-10158, 32)):
            control(base + i, Canvas(32, h).framed(0, 0, 32, h, 4, edge, fill), 5, 2, text)
            e, f, t = on[state]
            control(base + 3 + i, Canvas(32, h).framed(0, 0, 32, h, 4, e, f), 5, 2, t)
    for rid, color in ((-10232, (200, 200, 200)), (-10231, (90, 165, 255))):
        c = Canvas(24, 24).rounded(0, 0, 24, 24, 9, color)
        c.cut(3, 3, 21, 21, 6.5)
        cicn(rid, c)
        cinf(rid, 9, 3, (0, 12), (0, 12))

    def box(round_shape, state, mark):
        """A 13-point check box or radio button; mark: None, 'on', 'mixed', 'cross'."""
        c = Canvas(15, 17)
        radius = 6.5 if round_shape else 3.5
        if mark and state != 'inactive':
            fill = BLUE_DARK if state == 'pressed' else BLUE
            c.rounded(1, 2, 14, 15, radius, fill)
            ink = WHITE
        else:
            fill = {'inactive': (243, 243, 243), 'normal': WHITE, 'pressed': (214, 214, 214)}[state]
            c.framed(1, 2, 14, 15, radius, LINE if state == 'inactive' else (160, 160, 160), fill)
            ink = TEXT_INACTIVE
        if mark == 'on' and round_shape:
            c.rounded(5, 6, 10, 11, 2.5, ink)
        elif mark == 'on':
            c.line([(4.3, 8.8), (6.6, 11.2), (10.7, 5.6)], 1.7, ink)
        elif mark == 'mixed':
            c.line([(5, 8.5), (10, 8.5)], 1.9, ink)
        elif mark == 'cross':
            c.line([(5, 6), (10, 11)], 1.6, ink).line([(5, 11), (10, 6)], 1.6, ink)
        return c
    for i, state in enumerate(STATES):
        for j, mark in enumerate((None, 'on', 'mixed', 'cross')):
            cicn(-9504 + 3 * j + i, box(False, state, mark))
        for j, mark in enumerate((None, 'on', 'mixed')):
            cicn(-9492 + 3 * j + i, box(True, state, mark))


def chevron(canvas, x, y, size, direction, color, width=1.5):
    """An arrow head around (x, y)."""
    a, b = size, size / 2
    points = {'up': [(-a, b), (0, -b), (a, b)], 'down': [(-a, -b), (0, b), (a, -b)],
              'left': [(b, -a), (-b, 0), (b, a)], 'right': [(-b, -a), (b, 0), (-b, a)]}[direction]
    return canvas.line([(x + dx, y + dy) for dx, dy in points], width, color)


def small_controls():
    # Disclosure triangles: rightward, downward, leftward, with the steps between
    shades = {'inactive': (200, 200, 200), 'normal': (110, 110, 110), 'pressed': (50, 50, 50)}

    def triangle(rid, direction, state):
        cicn(rid, chevron(Canvas(12, 12), 6, 6, 3.2, direction, shades[state], 1.8))
    for i, state in enumerate(STATES):
        triangle(-10112 + i, 'right', state)
        triangle(-10104 + i, 'down', state)
        triangle(-10096 + i, 'left', state)
        triangle(-10088 + i, 'down', state)
    for i in range(5):
        triangle(-10109 + i, 'right' if i < 2 else 'down', 'pressed')
        triangle(-10101 + i, 'down' if i < 2 else 'right', 'pressed')
        triangle(-10093 + i, 'left' if i < 2 else 'down', 'pressed')
    for i in range(3):
        triangle(-10085 + i, 'down' if i < 2 else 'left', 'pressed')

    # Little arrows
    for rid, up, down in ((-10048, None, None), (-10047, WHITE, WHITE),
                          (-10046, BLUE, WHITE), (-10045, WHITE, BLUE)):
        c = Canvas(13, 23).framed(0, 0, 13, 23, 4, LINE if up is None else (180, 180, 180),
                                  up and WHITE or (243, 243, 243))
        if up == BLUE:
            c.rounded(1, 1, 12, 11, 3, BLUE, (True, True, False, False))
        if down == BLUE:
            c.rounded(1, 12, 12, 22, 3, BLUE, (False, False, True, True))
        c.rect(2, 11, 11, 12, (*LINE, 255))
        ink = (lambda b: (200, 200, 200) if b is None else WHITE if b == BLUE else (90, 90, 90))
        chevron(c, 6.5, 6.5, 2.4, 'up', ink(up))
        chevron(c, 6.5, 16.5, 2.4, 'down', ink(down))
        cicn(rid, c)

    # Pop-up menus: a white field with a blue end
    for i, state in enumerate(STATES):
        edge = LINE if state == 'inactive' else (190, 190, 190)
        fill = {'inactive': (243, 243, 243), 'normal': WHITE, 'pressed': (226, 226, 226)}[state]
        text = TEXT_INACTIVE if state == 'inactive' else TEXT
        control(-8208 + i, Canvas(18, 19).framed(0, 0, 19, 19, 5, edge, fill,
                                                 corners=(True, False, False, True)), 6, 1, text)
        blue = {'inactive': (214, 214, 214), 'normal': BLUE, 'pressed': BLUE_DARK}[state]
        control(-8205 + i, Canvas(18, 19).rounded(0, 0, 18, 19, 5, blue, (False, True, True, False)),
                6, 1, WHITE, blue)
        control(-8202 + i, Canvas(19, 19).rounded(0, 0, 19, 19, 5, blue), 6, 1, WHITE, blue)
        c = Canvas(12, 12)
        chevron(c, 6, 3.4, 2.4, 'up', WHITE)
        chevron(c, 6, 8.6, 2.4, 'down', WHITE)
        cicn(-8199 + i, c)
        cicn(-8196 + i, chevron(Canvas(7, 5), 3.5, 2.5, 2.2, 'down', WHITE))

    # Sliders: a thin gray track and a white knob
    def knobs(across):
        c = Canvas(64, 16) if across else Canvas(16, 64)
        for i, (edge, fill) in enumerate(((LINE, (243, 243, 243)), ((165, 165, 165), WHITE),
                                          ((130, 130, 130), (222, 222, 222)), ((190, 190, 190), WHITE))):
            x, y = (i * 16, 0) if across else (0, i * 16)
            c.framed(x + 1, y + 1, x + 15, y + 15, 7, edge, fill)
        return c
    for base, upright in ((-10144, False), (-10138, False), (-10132, False),
                          (-10128, True), (-10122, True), (-10116, True)):
        for i, color in enumerate(((222, 222, 222), (190, 190, 190), (170, 170, 170))):
            c = Canvas(6, 16) if upright else Canvas(16, 6)
            w, h = c.image.size
            c.rounded(1 if upright else 0, 0 if upright else 1, w - upright, h - (not upright), 2, color)
            cicn(base + i, c)
            cinf(base + i, 3, 1, (w // 2, h // 2), (w // 2, h // 2))
        cicn(base + 3, knobs(upright))
        if base not in (-10132, -10116):
            for i, color in enumerate(((222, 222, 222), (170, 170, 170))):
                c = Canvas(8, 3) if upright else Canvas(3, 8)
                c.rect(*((2, 1, 6, 2) if upright else (1, 2, 2, 6)), (*color, 255))
                cicn(base + 4 + i, c)

    # Progress bars
    for base, blue in ((-10080, BLUE), (-10077, (176, 200, 232))):
        ring = Canvas(14, 14).framed(0, 0, 14, 14, 3, (190, 190, 190), (226, 226, 226))
        for i, c in enumerate((ring, Canvas(8, 10, (*blue, 255)), Canvas(8, 10, (226, 226, 226, 255)))):
            cicn(base + i, c)
            cinf(base + i, 3 if i == 0 else 1, 2 if i == 0 else 0, (4, 5), (4, 5))
    for base, dark, pale in ((-10080, BLUE, (110, 178, 255)), (-10072, (176, 200, 232), (206, 220, 240))):
        for step in range(4):
            c = Canvas(16, 16)
            for y in range(16):
                for x in range(16):
                    c.dot(x, y, dark if (x + y - step * 4) % 16 < 8 else pale)
            ppat(base + step, c)

    # Tabs
    for base, h in ((-9984, 22), (-9976, 17)):
        for i, (fill, text) in enumerate((((228, 228, 228), TEXT_INACTIVE), ((222, 222, 222), TEXT),
                                          ((200, 200, 200), TEXT), (WINDOW, TEXT_INACTIVE), (WINDOW, TEXT))):
            c = Canvas(28, h).framed(0, 0, 28, h + 2, 5, (190, 190, 190), fill, corners=(True, True, False, False))
            if i < 3:
                c.rect(0, h - 1, 28, h, (190, 190, 190, 255))
            control(base + i, c, 7, 1, text)
        for i in (6, 7):
            control(base + i, Canvas(32, 32).framed(0, 0, 32, 32, 0, (190, 190, 190), WINDOW), 2, 1, TEXT)

    # Placards
    for i, (fill, text) in enumerate(((TITLE_INACTIVE, TEXT_INACTIVE), (TITLE, TEXT), ((214, 214, 214), TEXT))):
        control(-9792 + i, Canvas(16, 16).framed(0, 0, 16, 16, 0, LINE, fill), 2, 1, text)

    # Backgrounds
    for rid in (-9776, -9775, -9774, -9773):
        control(rid, Canvas(16, 16, (*WINDOW, 255)), 1, 0, TEXT if rid % 2 == 0 else TEXT_INACTIVE)
    for rid, fill, text in ((-9568, TITLE_INACTIVE, TEXT_INACTIVE), (-9567, TITLE, TEXT)):
        control(rid, Canvas(20, 20, (*fill, 255)).rect(0, 19, 20, 20, (*LINE, 255)), 2, 1, text)
    for rid, fill, text in ((-9552, WHITE, TEXT), (-9551, WHITE, TEXT), (-9550, WHITE, TEXT),
                            (-9549, (244, 247, 252), TEXT), (-9548, (238, 238, 238), TEXT)):
        control(rid, Canvas(8, 8, (*fill, 255)), 1, 0, text)


# --- Scroll bars -----------------------------------------------------------

def scroll_bars():
    ink = (140, 140, 140)

    def bar(rid, breadth, length, upright, arrows, pressed=False):
        """Drawn upright; turned for the horizontal ones."""
        c = Canvas(breadth, length, (*(TRACK if not pressed else (238, 238, 238)), 255))
        c.rect(0, 0, 1, length, (*LINE, 255)).rect(breadth - 1, 0, breadth, length, (*LINE, 255))
        c.rect(0, 0, breadth, 1, (*LINE, 255)).rect(0, length - 1, breadth, length, (*LINE, 255))
        if arrows:
            size = 2.8 if breadth > 12 else 2
            color = (40, 40, 40) if pressed else ink
            chevron(c, breadth / 2, breadth / 2 + 0.5, size, 'up', color)
            chevron(c, breadth / 2, length - breadth / 2 - 0.5, size, 'down', color)
        if not upright:
            c.image = c.image.transpose(Image.TRANSPOSE)
        cicn(rid, c)

    def thumb(rid, breadth, length, upright, color):
        width = 8 if breadth > 12 else 7
        x = (breadth - width) / 2
        c = Canvas(breadth, length).rounded(x, 1, x + width, length - 1, width / 2, color)
        if not upright:
            c.image = c.image.transpose(Image.TRANSPOSE)
        cicn(rid, c)

    for base, upright in ((-8288, False), (-8280, True)):
        for i, (arrows, pressed) in enumerate(((False, False), (False, False), (True, False), (True, True))):
            bar(base + i, 16, 65, upright, arrows, pressed)
    for base, upright in ((-8270, False), (-8262, True)):
        for i, (arrows, pressed) in enumerate(((False, False), (False, False), (True, False), (True, True))):
            bar(base + i, 11, 45, upright, arrows, pressed)
    normal, pressed, ghost = (186, 186, 186), (128, 128, 128), (222, 222, 222)
    for rid, upright, color in ((-10208, True, normal), (-10207, True, pressed), (-10206, False, normal),
                                (-10205, False, pressed), (-8272, True, ghost), (-8271, False, ghost)):
        thumb(rid, 16, 19, upright, color)
    for rid, upright, color in ((-8252, True, normal), (-8251, True, pressed), (-8250, False, normal),
                                (-8249, False, pressed), (-8254, True, ghost), (-8253, False, ghost)):
        thumb(rid, 11, 15, upright, color)


# --- The theme file --------------------------------------------------------

def pascal(text):
    data = text.encode('mac_roman')
    return bytes([len(data)]) + data


def information():
    flags = (False,         # Has accent colors
             True,          # Stretch scroll bar thumbs from the center
             False,         # Menu highlight goes over the normal menu
             True,          # Unified scroll bar track
             False,         # Windows style scroll bars
             False)         # Extended scroll bar arrows
    resources['Colr', 129] = (bytes([1, 1, 0x23]) +
                              b''.join(struct.pack('>H', 0x100 if f else 0) for f in flags) + b'\0')
    lines = [NAME, 'Part of Beige Box']
    resources['STR#', -14320] = struct.pack('>H', len(lines)) + b''.join(map(pascal, lines))
    for rid, text in ((1, '1.0, part of Beige Box'), (2, 'Beige Box')):
        resources['vers', rid] = bytes([1, 0, 0x80, 0, 0, 0]) + pascal('1.0') + pascal(text)


def resource_fork():
    data, places = b'', {}
    for key, value in resources.items():
        places[key] = len(data)
        data += struct.pack('>I', len(value)) + value
    kinds = sorted({kind for kind, _ in resources})
    types, references = struct.pack('>H', len(kinds) - 1), b''
    for kind in kinds:
        ids = sorted(rid for k, rid in resources if k == kind)
        types += struct.pack('>4sHH', kind.encode('mac_roman'), len(ids) - 1,
                             2 + 8 * len(kinds) + len(references))
        for rid in ids:
            references += struct.pack('>hhII', rid, -1, SYSTEM_HEAP | places[kind, rid], 0)
    listing = types + references
    resource_map = bytes(16) + bytes(8) + struct.pack('>HH', 28, 28 + len(listing)) + listing
    header = struct.pack('>IIII', 256, 256 + len(data), len(data), len(resource_map))
    return header + bytes(240) + data + header + resource_map[16:]


def mac_binary(name, kind, creator, fork):
    title = name.encode('mac_roman')
    head = bytearray(128)
    head[1:2 + len(title)] = pascal(name)
    head[65:73] = kind + creator
    head[83:91] = struct.pack('>II', 0, len(fork))
    head[122] = head[123] = 129
    crc = 0
    for byte in head[:124]:
        crc ^= byte << 8
        for _ in range(8):
            crc = (crc << 1 ^ (0x1021 if crc & 0x8000 else 0)) & 0xffff
    head[124:126] = struct.pack('>H', crc)
    return bytes(head) + fork + bytes(-len(fork) % 128)


def preview(path):
    sheet = Image.new('RGBA', (1160, 1900), (110, 140, 170, 255))
    x, y, row = 8, 8, 0
    for rid in sorted(pictures):
        image = pictures[rid]
        image = image.resize((image.width * 3, image.height * 3), Image.NEAREST)
        if x + image.width > sheet.width - 8:
            x, y, row = 8, y + row + 8, 0
        if y + image.height <= sheet.height:
            sheet.alpha_composite(image, (x, y))
        x, row = x + image.width + 8, max(row, image.height)
    sheet.convert('RGB').save(path)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    windows()
    menus()
    buttons()
    small_controls()
    scroll_bars()
    information()
    with open(sys.argv[1], 'wb') as f:
        f.write(mac_binary(NAME, b'Colr', b'Acid', resource_fork()))
    if len(sys.argv) > 2:
        preview(sys.argv[2])
    print(f'{sys.argv[1]}: {len(resources)} resources')


if __name__ == '__main__':
    main()
