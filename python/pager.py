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

from selection import IN_WORD, copy, marked, selected_text

RESET = "\033[0m"
PIECE = re.compile(r"\033\[[0-9;]*[mK]|\033\]8;;[^\033]*\033\\|[^\033]+|\033")
MARGIN = re.compile(r"(?:\033\[[0-9;]*[mK])*( *)")
MOUSE = re.compile(rb"\033\[<(\d+);(\d+);(\d+)([Mm])")
DOUBLE_CLICK = 0.5  # seconds
OFF, ON = "\033[38;5;252;48;5;238m", "\033[1;38;5;16;48;5;79m"  # colors of a button
NOTICE = 3          # seconds that the note about a copy stays
KEYS = {b"\033[A": "up", b"\033OA": "up", b"k": "up", b"\033[B": "down", b"\033OB": "down",
        b"j": "down", b"\033[5~": "pgup", b"b": "pgup", b"\033[6~": "pgdn", b" ": "pgdn",
        b"\033[H": "home", b"\033OH": "home", b"g": "home", b"\033[F": "end",
        b"\033OF": "end", b"G": "end", b"q": "quit"}


def width(text):
    return sum(0 if unicodedata.combining(c) else
               2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)


def fold(line, columns):
    """Cut a styled line into rows that fit, keeping its style and margin."""
    if len(line) <= columns and "\033" not in line and line.isascii():
        return [line]
    # The text is right of an icon, which takes 4 cells and a space.
    margin = 5 if "\U0010eeee" in line else len(MARGIN.match(line)[1])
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
                rows.append((row + IN_WORD, used, style))
                back = "".join(re.findall(r"\033\[48;[0-9;]*m", style)[-1:])
                row, used = back + " " * margin + style, margin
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
    user has not scrolled up. Text selected with the mouse is copied."""

    def __init__(self, say=lambda text: text):
        self.say, self.rows, self.top, self.follow = say, [], 0, True
        self.note, self.buffer, self.pressed, self.resized = "", b"", None, False
        self.hint = ""        # shown when there is no note; a click is the "help" button
        self.fd = sys.stdin.fileno()
        self.buttons = []     # (name, text, on) at the right of the bottom row
        # (name, text) of the rows of the open menu, above the buttons. A
        # click on a row is a button too, and any click closes the menu.
        self.menu = []
        self.clicked = None, 0  # the last item clicked, and when
        self.quits = 0, 0  # how many times q was pressed in a row, and when
        self.escaped = False  # whether the last "quit" was Esc
        # The selection: two (row, column) and the rows it had.
        self.anchor = self.head = None
        self.chosen, self.dragging, self.edge, self.followed = [], False, 0, True
        self.notice, self.notice_end = "", 0

    def __enter__(self):
        self.saved = termios.tcgetattr(self.fd)
        mode = termios.tcgetattr(self.fd)
        mode[3] &= ~(termios.ECHO | termios.ICANON)
        termios.tcsetattr(self.fd, termios.TCSANOW, mode)
        signal.signal(signal.SIGWINCH, lambda *_: setattr(self, "resized", True))
        signal.signal(signal.SIGHUP, lambda *_: sys.exit(0))
        self.write("\033[?1049h\033[?25l\033[?7l"
                   "\033[?1002h\033[?1006h")
        return self

    def __exit__(self, *_):
        try:
            self.write("\033[?1002l\033[?1006l\033[?7h\033[?25h\033[?1049l")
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
        if self.head and self.rows_between() != self.chosen:
            self.anchor, self.head, self.dragging = None, None, False  # other rows now
        out = ["\033[?2026h"]
        for y in range(height):
            i = self.top + y
            out.append("\033[%d;1H%s\033[K%s" % (
                y + 1, RESET, self.row(i) if i < len(self.rows) else ""))
        if self.note or self.buttons:
            text = self.note if self.follow or not end else self.note + "  (End: ↓)"
            text = text if self.note else self.hint
            room = self.notice_place() if self.notice else self.button_places()[0][0]
            text = text[:max(0, room - 2)]
            out.append("\033[%d;1H%s\033[K%s%s%s" % (
                height + 1, RESET, "\033[1;33m" if self.note else "\033[2m", text, RESET))
            for (x, _, _), (_, text, on) in zip(self.button_places(), self.buttons):
                out.append("\033[%d;%dH%s%s%s" % (height + 1, x, ON if on else OFF, text, RESET))
        if self.menu:
            x, wide = self.menu_place()
            for i, (_, text) in enumerate(self.menu):
                y = height - len(self.menu) + i + 1
                if y > 0:
                    out.append("\033[%d;%dH%s%s%s%s" % (
                        y, x, OFF, text, " " * (wide - width(text)), RESET))
        if self.notice:
            out.append("\033[%d;%dH\033[1;32m%s%s" % (
                self.size()[0], self.notice_place(), self.notice, RESET))
        out.append("\033[?2026l")
        self.write("".join(out))

    def menu_place(self):
        """The first column and the width of the menu, at the right."""
        wide = max(width(text) for _, text in self.menu)
        return max(1, self.size()[1] - wide), wide

    def notice_place(self):
        """The column of the notice: the center, or left of the buttons."""
        n = len(self.notice)
        return max(1, min((self.size()[1] - n) // 2 + 1, self.button_places()[0][0] - n - 1))

    def ends(self):
        return sorted((self.anchor, self.head))

    def rows_between(self):
        (first, _), (last, _) = self.ends()
        return [text for text, _ in self.rows[first:last + 1]]

    def row(self, i):
        text = self.rows[i][0]
        if not self.head:
            return text
        (first, left), (last, right) = self.ends()
        if not first <= i <= last:
            return text
        return marked(text, left if i == first else 0, right if i == last else 1 << 30)

    def drag(self, x, y):
        """Select up to a cell. At the top or the bottom the rows move."""
        place = min(self.top + max(0, min(y, self.height() - 1)), len(self.rows) - 1), x
        if not self.dragging:
            if place == self.anchor:
                return False
            self.dragging, self.followed, self.follow = True, self.follow, False
        self.edge = -1 if y <= 0 else 1 if y >= self.height() else 0
        self.drag_x, self.head = x, place
        self.chosen = self.rows_between()
        return True

    def drop(self):
        """The end of a selection: copy it."""
        self.dragging, self.edge, self.follow = False, 0, self.followed
        self.clicked = None, 0
        (_, left), (_, right) = self.ends()
        text = selected_text(self.chosen, left, right, self.size()[1])
        if text.strip() and copy(text):
            self.notice = (self.say("✓ 1 character copied") if len(text) == 1
                           else self.say("✓ %d characters copied") % len(text))
            self.notice_end = time.monotonic() + NOTICE

    def button_places(self):
        """(first column, last column, name) of each button, then the end."""
        x = self.size()[1] - sum(width(text) + 1 for _, text, _ in self.buttons)
        places = []
        for name, text, _ in self.buttons:
            places.append((max(1, x), x + width(text) - 1, name))
            x += width(text) + 1
        return places + [(self.size()[1], 0, None)]

    def scroll(self, by):
        self.follow = False
        self.top += by
        self.follow = self.top >= self.clamp()
        if self.dragging:
            self.followed, self.follow = self.follow, False

    def read(self, timeout):
        """Handle input. Returns events: "quit", ("open", tag) for a
        double click or a click with Option, or ("button", name)."""
        if self.notice and time.monotonic() > self.notice_end:
            self.notice = ""
            self.draw()
        if not select.select([self.fd], [], [], 0.05 if self.edge else timeout)[0]:
            if self.edge:
                self.scroll(self.edge)
                self.drag(self.drag_x, 0 if self.edge < 0 else self.height())
                self.draw()
            # A lone Esc is a key; Esc with more behind it is a sequence.
            if self.buffer == b"\033":
                self.buffer, self.escaped = b"", True
                if self.menu:
                    self.menu = []
                    self.draw()
                    return []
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
                elif self.menu:
                    if button == 0 and not down:
                        (first, wide), i = self.menu_place(), y - self.height() + len(self.menu)
                        if y < self.height() and i >= 0 and first <= x < first + wide:
                            events.append(("button", self.menu[i][0]))
                        self.menu, moved = [], True
                elif button in (32, 40) and down:
                    if self.anchor:
                        moved |= self.drag(x - 1, y)
                elif button in (0, 8) and down:
                    moved |= self.head is not None
                    self.pressed, self.head = y, None
                    i = self.top + y
                    self.anchor = (i, x - 1) if y < self.height() and i < len(self.rows) else None
                elif button in (0, 8) and self.dragging:
                    self.drop()
                    self.pressed, moved = None, True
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
                    # One q alone is easy to press by accident.
                    (count, when), now = self.quits, time.monotonic()
                    self.quits = count + 1 if now - when < 1 else 1, now
                    if self.quits[0] == 3:
                        self.escaped = False
                        events.append("quit")
                    continue
                self.scroll({"up": -1, "down": 1, "pgup": -page, "pgdn": page,
                             "home": -len(self.rows), "end": len(self.rows)}[name])
                self.quits, moved = (0, 0), True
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
