"""The picture of the user in gray with a clock on it, for queued messages.

It reads and writes PNG with the standard library only."""
import struct
import zlib

BACK, RING = (13, 17, 23), (236, 180, 70)


def read_png(data):
    """Width, height and RGBA rows of a usual PNG, or None."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    at, body, palette, clear = 8, b"", b"", b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        part = data[at + 8:at + 8 + size]
        at += size + 12
        if kind == b"IHDR":
            w, h, depth, color, _, _, laced = struct.unpack(">IIBBBBB", part)
        elif kind == b"PLTE":
            palette = part
        elif kind == b"tRNS":
            clear = part
        elif kind == b"IDAT":
            body += part
    n = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color)
    if depth != 8 or laced or not n:
        return None
    raw, rows, above = zlib.decompress(body), [], bytearray(w * n)
    for y in range(h):
        start = y * (w * n + 1)
        way, row = raw[start], bytearray(raw[start + 1:start + 1 + w * n])
        for i in range(len(row)):
            a = row[i - n] if i >= n else 0
            b, c = above[i], above[i - n] if i >= n else 0
            if way == 1:
                add = a
            elif way == 2:
                add = b
            elif way == 3:
                add = (a + b) // 2
            elif way == 4:
                p = a + b - c
                add = min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2]
            else:
                break
            row[i] = (row[i] + add) & 255
        above = row
        cells = [row[i:i + n] for i in range(0, len(row), n)]
        if color == 3:
            cells = [palette[3 * c[0]:3 * c[0] + 3]
                     + bytes([clear[c[0]] if c[0] < len(clear) else 255]) for c in cells]
        elif n < 3:
            cells = [bytes([c[0]] * 3) + (c[1:] or b"\xff") for c in cells]
        elif n == 3:
            cells = [c + b"\xff" for c in cells]
        rows.append(cells)
    return w, h, rows


def write_png(w, h, rows):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data)))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + row for row in rows)))
            + chunk(b"IEND", b""))


def cover(distance):
    """How much of a pixel is inside, from its distance to the edge."""
    return max(0.0, min(1.0, 0.5 - distance))


def clock(x, y, r):
    """Cover of the disc and of the drawing of a clock, at a place from its
    center."""
    d, line = (x * x + y * y) ** 0.5, r * 0.11
    up = (x * x + (y - max(-r * 0.46, min(0, y))) ** 2) ** 0.5
    side = ((x - max(0, min(r * 0.36, x))) ** 2 + y * y) ** 0.5
    return cover(d - r), max(cover(abs(d - r * 0.8) - line), cover(min(up, side) - line))


def queued(data):
    """The picture in gray with a clock, as PNG, or None."""
    try:
        picture = read_png(data)
    except (IndexError, KeyError, ValueError, struct.error, zlib.error, UnboundLocalError):
        return None
    if not picture:
        return None
    w, h, rows = picture
    r = min(w, h) * 0.29
    cx, cy = w - r, h - r
    out = []
    for y, cells in enumerate(rows):
        line = bytearray()
        for x, (red, green, blue, alpha) in enumerate(cells):
            gray = 0.3 * red + 0.59 * green + 0.11 * blue
            disc, ink = clock(x + 0.5 - cx, y + 0.5 - cy, r)
            for c, back, ring in zip((red, green, blue), BACK, RING):
                c = (0.8 * gray + 0.2 * c) * 0.6
                c += (back - c) * disc
                line.append(int(c + (ring - c) * ink + 0.5))
            line.append(int(alpha + (255 - alpha) * disc + 0.5))
        out.append(bytes(line))
    return write_png(w, h, out)

