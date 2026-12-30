"""A small full-screen pager for the sidebar and the pop-up."""
import fcntl
import os
import re
import select
import signal
import struct
import sys
import termios
import time
import unicodedata

RESET = "\033[0m"
PIECE = re.compile(r"\033\[[0-9;]*[mK]|\033\]8;;[^\033]*\033\\|[^\033]+|\033")
MARGIN = re.compile(r"(?:\033\[[0-9;]*[mK])*( *)")
MOUSE = re.compile(rb"\033\[<(\d+);(\d+);(\d+)([Mm])")
DOUBLE_CLICK = 0.5  # seconds
KEYS = {b"\033[A": "up", b"\033OA": "up", b"k": "up", b"\033[B": "down", b"\033OB": "down",
        b"j": "down", b"\033[5~": "pgup", b"b": "pgup", b"\033[6~": "pgdn", b" ": "pgdn",
        b"\033[H": "home", b"\033OH": "home", b"g": "home", b"\033[F": "end",
        b"\033OF": "end", b"G": "end", b"q": "quit"}


def fold(line, columns):
    """Cut a styled line into rows that fit, keeping its style and margin."""
    if len(line) <= columns and "\033" not in line and line.isascii():
        return [line]
    margin = len(MARGIN.match(line)[1])
    margin = margin if margin <= columns // 3 else 0
    fill = "\033[K" in line
    rows, row, used, style = [], "", 0, ""
    for piece in PIECE.findall(line):
        if piece.startswith("\033"):
            if piece.endswith("K"):
                continue
            row += piece
            if piece.endswith("m"):
                style = "" if piece == RESET else style + piece
            continue
        if piece.isascii() and used + len(piece) <= columns:
            row += piece
            used += len(piece)
            continue
        for c in piece:
            w = (0 if unicodedata.combining(c) else
                 2 if unicodedata.east_asian_width(c) in "WF" else 1)
            if used + w > columns:
                rows.append((row, used, style))
                row, used = " " * margin + style, margin
            row += c
            used += w
    rows.append((row, used, style))
    if not fill:
        return [r + RESET for r, _, _ in rows]
    # Carry the background of the line to the edge of the pane.
    back = "".join(re.findall(r"\033\[48;[0-9;]*m", line)[:1])
    return [r + RESET + (back + "\033[K" + RESET if n < columns else "") for r, n, _ in rows]


class Pager:
    """Rows of (text, tag) with scrolling. It stays at the end while the
    user has not scrolled up. mouse=True reports clicks; otherwise the
    terminal keeps its own text selection and the wheel still scrolls."""

    def __init__(self, mouse):
        self.mouse, self.rows, self.top, self.follow = mouse, [], 0, True
        self.note, self.buffer, self.pressed, self.resized = "", b"", None, False
        self.hint = ""        # shown when there is no note; a click is the "help" button
        self.fd = sys.stdin.fileno()
        self.buttons = []     # (name, text) at the right of the bottom row
        self.clicked = None, 0  # the last item clicked, and when
        self.escaped = False  # whether the last "quit" was Esc

    def __enter__(self):
        self.saved = termios.tcgetattr(self.fd)
        mode = termios.tcgetattr(self.fd)
        mode[3] &= ~(termios.ECHO | termios.ICANON)
        termios.tcsetattr(self.fd, termios.TCSANOW, mode)
        signal.signal(signal.SIGWINCH, lambda *_: setattr(self, "resized", True))
        signal.signal(signal.SIGHUP, lambda *_: sys.exit(0))
        self.write("\033[?1049h\033[?25l\033[?7l"
                   + ("\033[?1000h\033[?1006h" if self.mouse else "\033[?1007h"))
        return self

    def __exit__(self, *_):
        try:
            self.write("\033[?1000l\033[?1006l\033[?1007l\033[?7h\033[?25h\033[?1049l")
            termios.tcsetattr(self.fd, termios.TCSANOW, self.saved)
        except OSError:
            pass  # the pane is already closed

    @staticmethod
    def write(text):
        sys.stdout.write(text)
        sys.stdout.flush()

    @staticmethod
    def size():
        """Rows, columns, and the size of a cell in pixels."""
        try:
            r, c, x, y = struct.unpack("HHHH", fcntl.ioctl(1, termios.TIOCGWINSZ, b"\0" * 8))
        except OSError:
            r = c = x = y = 0
        r, c = r or 24, c or 80
        return r, c, (x / c if x else 9), (y / r if y else 18)

    def height(self):
        return max(1, self.size()[0] - (1 if self.note or self.buttons else 0))

    def clamp(self):
        end = max(0, len(self.rows) - self.height())
        if self.follow:
            self.top = end
        self.top = max(0, min(self.top, end))
        return end

    def draw(self):
        end, height = self.clamp(), self.height()
        out = ["\033[?2026h"]
        for y in range(height):
            i = self.top + y
            out.append("\033[%d;1H%s\033[K%s" % (
                y + 1, RESET, self.rows[i][0] if i < len(self.rows) else ""))
        if self.note or self.buttons:
            text = self.note if self.follow or not end else self.note + "  (End: ↓)"
            text = text if self.note else self.hint
            text = text[:max(0, self.button_places()[0][0] - 2)]
            out.append("\033[%d;1H%s\033[K%s%s%s" % (
                height + 1, RESET, "\033[1;33m" if self.note else "\033[2m", text, RESET))
            for x, _, name in self.button_places()[:-1]:
                out.append("\033[%d;%dH\033[7m%s%s" % (
                    height + 1, x, dict(self.buttons)[name], RESET))
        out.append("\033[?2026l")
        self.write("".join(out))

    def button_places(self):
        """(first column, last column, name) of each button, then the end."""
        x = self.size()[1] - sum(len(text) + 1 for _, text in self.buttons)
        places = []
        for name, text in self.buttons:
            places.append((max(1, x), x + len(text) - 1, name))
            x += len(text) + 1
        return places + [(self.size()[1], 0, None)]

    def scroll(self, by):
        self.follow = False
        self.top += by
        self.follow = self.top >= self.clamp()

    def read(self, timeout):
        """Handle input. Returns events: "quit", ("open", tag) for a
        double click or a click with Option, or ("button", name)."""
        if not select.select([self.fd], [], [], timeout)[0]:
            # A lone Esc is a key; Esc with more behind it is a sequence.
            if self.buffer == b"\033":
                self.buffer, self.escaped = b"", True
                return ["quit"]
            return []
        data = os.read(self.fd, 65536)
        if not data:
            return ["quit"]
        self.buffer += data
        events, moved = [], False
        while self.buffer:
            m = MOUSE.match(self.buffer)
            if m:
                self.buffer = self.buffer[m.end():]
                button, x, y, down = int(m[1]), int(m[2]), int(m[3]) - 1, m[4] == b"M"
                if button in (64, 65):
                    self.scroll(-3 if button == 64 else 3)
                    moved = True
                elif button in (0, 8) and down:
                    self.pressed = y
                elif button in (0, 8):
                    i = self.top + y
                    if self.pressed == y and y < self.height() and i < len(self.rows):
                        tag, now = self.rows[i][1], time.monotonic()
                        last, when = self.clicked
                        if button == 8 or (tag is not None and tag == last
                                           and now - when < DOUBLE_CLICK):
                            events.append(("open", tag))
                            tag = None
                        self.clicked = tag, now
                    elif self.pressed == y == self.height():
                        if not self.note and x <= len(self.hint):
                            events.append(("button", "help"))
                        events += [("button", name) for first, last, name
                                   in self.button_places() if first <= x <= last]
                    self.pressed = None
                continue
            key = next((k for k in KEYS if self.buffer.startswith(k)), None)
            if key:
                self.buffer = self.buffer[len(key):]
                name, page = KEYS[key], max(1, self.height() - 2)
                if name == "quit":
                    self.escaped = False
                    events.append("quit")
                    continue
                self.scroll({"up": -1, "down": 1, "pgup": -page, "pgdn": page,
                             "home": -len(self.rows), "end": len(self.rows)}[name])
                moved = True
            elif self.buffer[:1] == b"\033":
                m = re.match(rb"\033\[[0-9;<?]*[@-~]|\033O.|\033[^\[O]", self.buffer)
                if not m:
                    if len(self.buffer) > 32:
                        self.buffer = b""
                    break  # not complete yet
                self.buffer = self.buffer[m.end():]
            else:
                self.buffer = self.buffer[1:]
        if moved:
            self.draw()
        return events
