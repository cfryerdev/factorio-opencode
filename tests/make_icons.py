"""Draws the mod's icons (placeholder glyph, not opencode's official logo)."""
import math, os, cairocffi as cairo

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src-mod", "graphics")
os.makedirs(OUT, exist_ok=True)

ORANGE = (1.0, 0.624, 0.106)
GREEN = (0.369, 0.714, 0.388)
RED = (0.878, 0.259, 0.247)
GREY = (0.357, 0.353, 0.357)
WHITE = (0.957, 0.945, 0.918)
DIM = (0.43, 0.42, 0.40)

def rrect(cr, x, y, w, h, r):
    cr.new_sub_path()
    cr.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    cr.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    cr.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    cr.close_path()

def glyph(cr, s, fg, cursor, ox=0, oy=0, scale=1.0):
    # ">" chevron + underscore cursor, drawn in a 24-unit box
    k = s / 24 * scale
    off = (s - s * scale) / 2
    cr.save()
    cr.translate(off + ox, off + oy)
    cr.set_line_width(2.8 * k)
    cr.set_line_cap(cairo.LINE_CAP_SQUARE)
    cr.set_line_join(cairo.LINE_JOIN_MITER)
    cr.set_source_rgb(*fg)
    cr.move_to(4.5 * k, 6.5 * k)
    cr.line_to(10 * k, 12 * k)
    cr.line_to(4.5 * k, 17.5 * k)
    cr.stroke()
    cr.set_source_rgb(*cursor)
    cr.rectangle(12 * k, 15.6 * k, 8 * k, 2.8 * k)
    cr.fill()
    cr.restore()

def tile(size, ring, fg=WHITE, cursor=ORANGE, bg=(0.078, 0.078, 0.078), spinner=False, slash=False, badge=False):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    cr = cairo.Context(surf)
    pad = size * 0.03
    r = size * 0.14
    rrect(cr, pad, pad, size - 2 * pad, size - 2 * pad, r)
    cr.set_source_rgb(*bg)
    cr.fill_preserve()
    lw = max(2, size * 0.07)
    if spinner:
        cr.set_source_rgb(*GREY)
        cr.set_line_width(lw * 0.6)
        cr.stroke()
        cr.set_source_rgb(*ORANGE)
        cr.set_line_width(lw)
        c = size / 2
        cr.arc(c, c, size / 2 - pad - lw / 2, -math.pi / 2, math.pi * 0.35)
        cr.stroke()
    else:
        cr.set_source_rgb(*ring)
        cr.set_line_width(lw)
        rrect(cr, pad + lw / 2, pad + lw / 2, size - 2 * pad - lw, size - 2 * pad - lw, r - lw / 2)
        cr.stroke()
    glyph(cr, size, fg, cursor, scale=0.78)
    if slash:
        cr.set_source_rgb(*RED)
        cr.set_line_width(size * 0.07)
        cr.move_to(size * 0.18, size * 0.82)
        cr.line_to(size * 0.82, size * 0.18)
        cr.stroke()
    if badge:
        cr.set_source_rgb(*ORANGE)
        cr.arc(size * 0.8, size * 0.2, size * 0.15, 0, 2 * math.pi)
        cr.fill_preserve()
        cr.set_source_rgb(*bg)
        cr.set_line_width(size * 0.04)
        cr.stroke()
    return surf

tile(64, GREY, cursor=(0.56, 0.56, 0.56)).write_to_png(f"{OUT}/icon-idle.png")
tile(64, ORANGE, spinner=True).write_to_png(f"{OUT}/icon-working.png")
tile(64, ORANGE, badge=True).write_to_png(f"{OUT}/icon-input.png")
tile(64, GREEN, cursor=GREEN).write_to_png(f"{OUT}/icon-done.png")
tile(64, RED, cursor=RED).write_to_png(f"{OUT}/icon-error.png")
tile(64, (0.24, 0.24, 0.24), fg=DIM, cursor=DIM, bg=(0.11, 0.11, 0.11), slash=True).write_to_png(f"{OUT}/icon-offline.png")

# Shortcut-bar icons: a light glyph on transparent, the game draws the button.
for s in (56, 24):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, s, s)
    cr = cairo.Context(surf)
    glyph(cr, s, (0.12, 0.12, 0.12) if False else WHITE, ORANGE, scale=0.95)
    surf.write_to_png(f"{OUT}/shortcut-x{s}.png")

# Mod portal thumbnail
tile(144, ORANGE).write_to_png(os.path.join(os.path.dirname(OUT), "thumbnail.png"))
print("icons written")
