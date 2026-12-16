#!/usr/bin/env python3
"""Regenerates the Full Player's art from open-licence sources.

  addon/WoWify_FullPlayer/media/icons.tga   512x512 sheet, 8 columns of 64x64 cells
  addon/WoWify_FullPlayer/media/round.tga   64x64 white rounded square, radius 12
  addon/WoWify_FullPlayer/media/circle.tga 64x64 white filled circle, diameter 64
  addon/WoWify/media/expand.tga             32x32, the maximize-2 icon alone

The icons are Lucide (ISC licence, see media/LICENSE-icons.txt), taken unmodified
from addon/WoWify_FullPlayer/media/src/ at the tag recorded below. The
exceptions are heart-filled.svg, play-filled.svg and pause-filled.svg: Lucide's
heart, play and pause with their fill set to the stroke colour (a liked song, and
the round play button). Each SVG is
copied to a temporary file with currentColor replaced by white, rendered with the
resvg command-line tool (a development-only download, never shipped) and packed
into an uncompressed 32-bit TGA, the same format as the files in
addon/WoWify/media. Python standard library only. Run by hand; the outputs are
committed and CI does not run this.

Usage: python tools/build-fullplayer-art.py [--resvg PATH]
(without the argument, resvg is taken from PATH).

The script prints the icon cell table as Lua; paste it into UI/Skin.lua.
"""

import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

LUCIDE_TAG = "1.92.0"

# (name used by the addon, Lucide icon file). The cell is the position in this list.
ICONS = [
    ("chevron-left", "chevron-left"),
    ("chevron-right", "chevron-right"),
    ("search", "search"),
    ("x", "x"),
    ("library", "library"),
    ("play", "play"),
    ("pause", "pause"),
    ("skip-back", "skip-back"),
    ("skip-forward", "skip-forward"),
    ("shuffle", "shuffle"),
    ("repeat", "repeat"),
    ("repeat-1", "repeat-1"),
    ("heart", "heart"),
    ("volume-2", "volume-2"),
    ("volume-x", "volume-x"),
    ("music", "audio-lines"),  # Lucide has no "music" icon at this tag
    ("user", "user"),
    ("disc", "disc"),
    ("list-music", "list-music"),
    ("maximize-2", "maximize-2"),
    ("heart-filled", "heart-filled"),  # Lucide heart, filled (see the note above)
    ("home", "house"),
    ("panel-right", "panel-right"),
    ("mic", "mic-vocal"),  # Lucide mic-vocal
    ("play-filled", "play-filled"),  # Lucide play, filled (as heart-filled)
    ("pause-filled", "pause-filled"),  # Lucide pause, filled
]

SHEET = 512
CELL = 64
COLUMNS = SHEET // CELL
GLYPH = 48  # Lucide's 24x24 grid rendered at 2x, centred in the cell
EXPAND_SIZE = 32
EXPAND_GLYPH = 24
ROUND_SIZE = 64
ROUND_RADIUS = 12
CIRCLE_SIZE = 64
SUPERSAMPLE = 8

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FULL_MEDIA = os.path.join(ROOT, "addon", "WoWify_FullPlayer", "media")
SRC_DIR = os.path.join(FULL_MEDIA, "src")
MAIN_MEDIA = os.path.join(ROOT, "addon", "WoWify", "media")


def find_resvg(argv):
    if "--resvg" in argv:
        index = argv.index("--resvg")
        if index + 1 >= len(argv):
            sys.exit("--resvg needs the path of the resvg program")
        return argv[index + 1]
    found = shutil.which("resvg")
    if found:
        return found
    sys.exit("resvg not found: put it on PATH or pass --resvg PATH")


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def decode_png(data):
    """Returns (width, height, bytes of RGBA rows) for an 8-bit RGBA PNG."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, header = 8, [], None
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat.append(body)
        elif kind == b"IEND":
            break
    width, height, depth, colour, _, _, interlace = header
    if (depth, colour, interlace) != (8, 6, 0):
        raise ValueError("expected non-interlaced 8-bit RGBA, got %r" % (header,))
    raw = zlib.decompress(b"".join(idat))
    stride, bpp = width * 4, 4
    out = bytearray()
    prev = bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        ftype = raw[start]
        line = bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if ftype == 1:
                line[i] = (line[i] + a) & 255
            elif ftype == 2:
                line[i] = (line[i] + b) & 255
            elif ftype == 3:
                line[i] = (line[i] + ((a + b) >> 1)) & 255
            elif ftype == 4:
                line[i] = (line[i] + paeth(a, b, c)) & 255
            elif ftype != 0:
                raise ValueError("bad PNG filter %d" % ftype)
        out += line
        prev = line
    return width, height, bytes(out)


def render_icon(resvg, lucide_name, size, workdir):
    with open(os.path.join(SRC_DIR, lucide_name + ".svg"), encoding="utf-8") as f:
        svg = f.read()
    tmp_svg = os.path.join(workdir, lucide_name + ".svg")
    tmp_png = os.path.join(workdir, lucide_name + ".png")
    with open(tmp_svg, "w", encoding="utf-8", newline="\n") as f:
        f.write(svg.replace("currentColor", "#ffffff"))
    subprocess.run([resvg, "-w", str(size), "-h", str(size), tmp_svg, tmp_png],
                   check=True, stdout=subprocess.DEVNULL)
    with open(tmp_png, "rb") as f:
        w, h, pixels = decode_png(f.read())
    if (w, h) != (size, size):
        raise ValueError("%s rendered %dx%d, wanted %d" % (lucide_name, w, h, size))
    return pixels


def blit(canvas, canvas_w, pixels, size, x0, y0):
    for y in range(size):
        dst = ((y0 + y) * canvas_w + x0) * 4
        canvas[dst:dst + size * 4] = pixels[y * size * 4:(y + 1) * size * 4]


def write_tga(path, width, height, rgba):
    """32-bit uncompressed, top-left origin, 8 alpha bits (the header the other media files use)."""
    header = struct.pack("<BBBHHBHHHHBB", 0, 0, 2, 0, 0, 0, 0, 0, width, height, 32, 0x28)
    bgra = bytearray(len(rgba))
    bgra[0::4], bgra[1::4], bgra[2::4], bgra[3::4] = rgba[2::4], rgba[1::4], rgba[0::4], rgba[3::4]
    with open(path, "wb") as f:
        f.write(header + bytes(bgra))


def rounded_square(size, radius, samples):
    """White square with rounded corners; alpha is the covered share of 8x8 sub-pixels."""
    out = bytearray()
    total = samples * samples
    for y in range(size):
        for x in range(size):
            covered = 0
            for sy in range(samples):
                py = y + (sy + 0.5) / samples
                for sx in range(samples):
                    px = x + (sx + 0.5) / samples
                    cx = radius if px < radius else (size - radius if px > size - radius else px)
                    cy = radius if py < radius else (size - radius if py > size - radius else py)
                    if (px - cx) ** 2 + (py - cy) ** 2 <= radius * radius:
                        covered += 1
            out += bytes((255, 255, 255, (covered * 255 + total // 2) // total))
    return bytes(out)


def circle(size, samples):
    """White filled circle touching the edges; alpha is the covered share of 8x8 sub-pixels."""
    out = bytearray()
    total = samples * samples
    radius = size / 2
    for y in range(size):
        for x in range(size):
            covered = 0
            for sy in range(samples):
                py = y + (sy + 0.5) / samples - radius
                for sx in range(samples):
                    px = x + (sx + 0.5) / samples - radius
                    if px * px + py * py <= radius * radius:
                        covered += 1
            out += bytes((255, 255, 255, (covered * 255 + total // 2) // total))
    return bytes(out)


def main():
    resvg = find_resvg(sys.argv)
    os.makedirs(FULL_MEDIA, exist_ok=True)
    sheet = bytearray(SHEET * SHEET * 4)
    pad = (CELL - GLYPH) // 2
    expand = None
    with tempfile.TemporaryDirectory() as workdir:
        for index, (name, lucide_name) in enumerate(ICONS):
            col, row = index % COLUMNS, index // COLUMNS
            blit(sheet, SHEET, render_icon(resvg, lucide_name, GLYPH, workdir), GLYPH,
                 col * CELL + pad, row * CELL + pad)
            if name == "maximize-2":
                expand = bytearray(EXPAND_SIZE * EXPAND_SIZE * 4)
                blit(expand, EXPAND_SIZE, render_icon(resvg, lucide_name, EXPAND_GLYPH, workdir),
                     EXPAND_GLYPH, (EXPAND_SIZE - EXPAND_GLYPH) // 2, (EXPAND_SIZE - EXPAND_GLYPH) // 2)
    write_tga(os.path.join(FULL_MEDIA, "icons.tga"), SHEET, SHEET, bytes(sheet))
    write_tga(os.path.join(FULL_MEDIA, "round.tga"), ROUND_SIZE, ROUND_SIZE,
              rounded_square(ROUND_SIZE, ROUND_RADIUS, SUPERSAMPLE))
    write_tga(os.path.join(FULL_MEDIA, "circle.tga"), CIRCLE_SIZE, CIRCLE_SIZE,
              circle(CIRCLE_SIZE, SUPERSAMPLE))
    write_tga(os.path.join(MAIN_MEDIA, "expand.tga"), EXPAND_SIZE, EXPAND_SIZE, bytes(expand))

    print("-- Lucide %s; sheet %dx%d, %d-pixel cells, %d columns" % (LUCIDE_TAG, SHEET, SHEET, CELL, COLUMNS))
    print("local ICON_NAMES = {")
    for index, (name, lucide_name) in enumerate(ICONS):
        note = "" if name == lucide_name else "  -- Lucide %s" % lucide_name
        print('    "%s",  -- cell %d (column %d, row %d)%s' % (name, index, index % COLUMNS, index // COLUMNS, note))
    print("}")


if __name__ == "__main__":
    main()
