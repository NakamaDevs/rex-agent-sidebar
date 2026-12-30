"""Text that the user selects with the mouse."""
import base64
import os
import re
import subprocess
import sys
import unicodedata

# At the end of a row that goes on in the next one: after a space, in the
# middle of a word, or between two characters that need no space. Terminals
# ignore them.
AT_SPACE, IN_WORD, NO_SPACE = "\033[900m", "\033[901m", "\033[902m"

PIECE = re.compile(r"\033\[[0-9;]*[mK]|\033\]8;;[^\033]*\033\\|[^\033]+|\033")
GOES_ON = re.compile(r"\033\[90([012])m(?:\033\[[0-9;]*[mK])*$")
PICTURE = "\U0010eeee"  # a cell of an icon or an image


def cell(c):
    return (0 if unicodedata.combining(c) else
            2 if unicodedata.east_asian_width(c) in "WF" else 1)


def plain(row):
    return "".join(p for p in PIECE.findall(row) if not p.startswith("\033"))


def cut(row, first, last):
    """The part of a row between two columns, with spaces in place of icons."""
    out, column, inside = "", 0, False
    for c in plain(row):
        w = cell(c)
        if w:
            inside = column + w > first and column <= last and c != PICTURE
        if inside:
            out += c
        elif c == PICTURE and first <= column <= last:
            out += " "
        column += w
    return out


def indent(line):
    return len(line) - len(line.lstrip())


def selected_text(rows, first, last, columns):
    """The text from column first of the first row to column last of the last
    one. Rows that only the width of the pane separates become one line, and
    the margin of the sidebar goes away."""
    lines, margin, before = [], 0, ""
    for i, row in enumerate(rows):
        part = cut(row, 0 if i else first, last if i == len(rows) - 1 else 1 << 30)
        how = GOES_ON.search(before)
        how, before = how and how[1], row
        if how == "1":
            lines[-1] += part[min(margin, indent(part)):]
            continue
        margin = indent(plain(row))
        margin = margin if margin <= columns // 3 else 0
        if how in ("0", "2"):
            lines[-1] = lines[-1].rstrip() + (" " if how == "0" else "") + re.sub(r"^[\s▌▎]+", "", part)
        else:
            lines.append(part)
    lines = [re.sub(r"^(\s*)[▌▎] ?", r"\1", line).rstrip() for line in lines]
    head = [lines.pop(0).lstrip()] if first else []
    less = min((indent(line) for line in lines if line), default=0)
    return "\n".join(head + [line[less:] for line in lines]).strip("\n")


def marked(row, first, last):
    """The row with the text between two columns marked."""
    out, column, on, text = "", 0, False, False
    for piece in PIECE.findall(row):
        if piece.startswith("\033"):
            out += piece + ("\033[7m" if on and piece.endswith("m") else "")
            continue
        for c in piece:
            w = cell(c)
            if w:
                text = text or c not in (" ", PICTURE)
                now = text and c != PICTURE and column + w > first and column <= last
                if now != on:
                    out += "\033[7m" if now else "\033[27m"
                on = now
            out += c
            column += w
    return out + ("\033[27m" if on else "")


def copy(text):
    """Put text on the clipboard. True if that worked."""
    if sys.platform == "darwin":
        try:
            return subprocess.run(["pbcopy"], input=text.encode(), timeout=10,
                                  env={**os.environ, "LC_ALL": "en_US.UTF-8"}).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            return False
    sys.stdout.write("\033]52;c;%s\033\\" % base64.b64encode(text.encode()).decode())
    sys.stdout.flush()
    return True
