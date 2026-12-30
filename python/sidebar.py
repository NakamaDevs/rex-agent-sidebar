"""The sidebar: the messages, or the tool calls, of the Claude Code session in
a Rex pane. It reads the transcript, and never writes to it or to the pane.
"""
import base64
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
from datetime import datetime, timezone

import badge
import codex
import config
import explain
import highlight as hl
from pager import Pager, fold
from selection import AT_SPACE, NO_SPACE
from translate import label as say, translation

KEEP = 300          # messages kept on screen
KEEP_TOOLS = 1000   # tool calls and outputs kept, apart from the messages
POLL_SESSION = 2.0  # seconds between checks for a new session or status
BOLD, DIM, ITALIC, RESET = "\033[1m", "\033[2m", "\033[3m", "\033[0m"
BLUE, YELLOW = "\033[38;5;75m", "\033[33m"
RED, GREEN = "\033[31m", "\033[32m"
ASK = "\033[1;38;5;220m"  # a line of Claude's that has a question
STRIPE = "\033[48;2;28;38;54m"  # background of every other message
REMOVED, ADDED = "\033[48;2;67;24;28m", "\033[48;2;18;52;33m"  # diff backgrounds
SHELL = ("bash", "sh", "zsh", "shell")
MAX_LINES = 1000    # lines shown for one tool input or output
ANSI = re.compile(r"\033\[[0-?]*[ -/]*[@-~]|\033\][^\007\033]*(?:\007|\033\\)")
# Chinese and Japanese have no spaces, so a line can end after any character,
# but not before a closing mark or after an opening one.
HAN, OPENS = r"\u2E80-\u9FFF\uF900-\uFAFF\uFE30-\uFE4F\uFF00-\uFFEF", "「『（［｛〈《【〔"
CLOSES = "、。，．・：；？！」』）］｝〉》】〕ー々…‥ぁぃぅぇぉっゃゅょァィゥェォッャュョ"
TOKEN = re.compile(r"\033\[[0-9;]*m|\033\]8;;[^\033]*\033\\|\s+"
                   "|[%s]*[%s][%s]*|[^\\s\033%s]+[%s]*" % (OPENS, HAN, CLOSES, HAN, CLOSES))
NOTICE = re.compile(r"\s*<[a-z-]+[ >]")
# Icons by message kind: Kitty image ID and file. A queued message is one of
# the user that the agent has not read yet.
ICONS = {"claude": (67, "agent.png"), "you": (68, "you.png"),
         "call": (69, "tool.png"), "queued": (70, "you.png"),
         "claude waiting": (71, "agent.png")}
TRANSLATED = 20  # how many of the last messages are translated
LINK_END = "\033]8;;\033\\"
CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
# A question mark that ends a word. Code and link addresses do not count.
QUESTION = re.compile(r"\w[\"'”’)*_»\]]*\?+(?=[\s\"'”’)*_»\],.;:!]|$)|？")
# Answers to a request. Words of the user can follow the second one.
APPROVED, DENIED = "✓ Approved", "✗ Denied"
REJECTED = "The user doesn't want to proceed with this tool use"
SAID = re.compile(r"the user said:\s*(.*?)(?:\n\nNote: |$)", re.S)
NOT_PROSE = re.compile(r"`[^`]*`|\]\([^)]*\)|https?://\S+")


def ask(line):
    """The color of a line that has a question, or no style."""
    return ASK if QUESTION.search(NOT_PROSE.sub("x", line)) else ""


def width(s):
    s = re.sub(r"\033\[[0-9;]*m|\033\]8;;[^\033]*\033\\", "", s)
    return sum(0 if unicodedata.combining(c) else
               2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in s)


def wrap(text, first, rest, columns):
    """Wrap styled text; escape sequences take no space. Each line stands
    alone, so a style or a link that goes on is opened again."""
    lines, line, used, empty, spaced = [], first, width(first), True, False
    style, link = "".join(re.findall(r"\033\[[0-9;]*m", first.rpartition(RESET)[2])), ""
    for tok in TOKEN.findall(text):
        if tok.startswith("\033"):
            line += tok
            if tok.startswith("\033]"):
                link = "" if tok == LINK_END else tok
            else:
                style = "" if tok == RESET else style + tok
            continue
        if tok.isspace():
            spaced = True
            if not empty and used < columns:
                line += " "
                used += 1
            continue
        w = width(tok)
        if not empty and used + w > columns:
            lines.append(line + (LINK_END if link else "") + (RESET if style else "")
                         + (AT_SPACE if spaced else NO_SPACE))
            line, used = rest + style + link, width(rest)
        # A word longer than the line is cut later, by fold().
        line += tok
        used += w
        empty = spaced = False
    lines.append(line)
    return lines


def inline(s, base=""):
    """Style inline markdown. base is the style to return to."""
    back = RESET + base
    held = []

    def hold(text):
        held.append(text)
        return "\x00%d\x00" % (len(held) - 1)

    s = re.sub(r"`([^`]+)`", lambda m: hold(BLUE + m[1] + back), s)
    s = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", lambda m: hold(
        "\033]8;;%s\033\\" % m[2]) + BLUE + m[1] + back + hold("\033]8;;\033\\"), s)
    s = re.sub(r"\*\*(.+?)\*\*", lambda m: BOLD + m[1] + back, s)
    s = re.sub(r"(?<![\w*])\*([^*\s][^*]*)\*(?![\w*])",
               lambda m: ITALIC + m[1] + back, s)
    for _ in range(2):
        s = re.sub(r"\x00(\d+)\x00", lambda m: held[int(m[1])], s)
    return base + s + RESET


def table(rows, columns):
    cells = [[c.strip() for c in r.strip().strip("|").split("|")] for r in rows]
    cells = [r for r in cells if not all(re.fullmatch(r":?-+:?", c) for c in r)]
    if not cells:
        return []
    n = max(map(len, cells))
    cells = [[inline(c, BOLD if i == 0 else ask(c)) for c in r + [""] * (n - len(r))]
             for i, r in enumerate(cells)]
    wide = [max(width(r[i]) for r in cells) for i in range(n)]
    if sum(wide) + 3 * (n - 1) + 2 <= columns:
        return ["  " + " │ ".join(c + " " * (w - width(c)) for c, w in zip(r, wide))
                for r in cells]
    out = []  # too wide: one "header: value" list per row
    for r in cells[1:]:
        for i, (h, c) in enumerate(zip(cells[0], r)):
            out += wrap(h + ": " + c, "  - " if i == 0 else "    ", "    ", columns)
    return out


def markdown(text, columns):
    out, rows, fence, code, language = [], [], False, [], ""
    for raw in text.split("\n") + [None]:
        if raw is not None and not fence and raw.lstrip().startswith("|"):
            rows.append(raw)
            continue
        if rows:
            out += table(rows, columns)
            rows = []
        if raw is None or raw.lstrip().startswith("```"):
            if fence:
                out += body("\n".join(code), "command" if language in SHELL else language)
                code = []
            if raw is None:
                break
            fence = not fence
            language = (raw.strip("` ").split() or [""])[0].lower()
        elif fence:
            code.append(raw)
        elif not raw.strip():
            out.append("")
        elif m := re.match(r"#{1,6}\s+(.*)", raw):
            out += wrap(inline(m[1], ask(raw) or BOLD), "  ", "  ", columns)
        elif m := re.match(r"\s*>\s?(.*)", raw):
            bar = "  " + DIM + "▎" + RESET + " "
            style = ITALIC + ask(raw)
            out += wrap(inline(m[1], style), bar, bar + style, columns)
        elif m := re.match(r"(\s*)([-*+]|\d+[.)])\s+(.*)", raw):
            mark = "-" if m[2] in "-*+" else m[2]
            lead = "  " + m[1] + mark + " "
            out += wrap(inline(m[3], ask(raw)), lead, " " * len(lead), columns)
        else:
            out += wrap(inline(raw.strip(), ask(raw)), "  ", "  ", columns)
    return out


KEY = r"<kbd>([^<`\n]*)</kbd>"
KEYS = re.compile(r"```.*?(?:```|\Z)|`[^`\n]*`|(?:%s *)*%s" % (KEY, KEY), re.S)


def with_keys(markdown):
    """Markdown with the HTML of keys, such as <kbd>q</kbd>, as `code`. So it
    looks like a key, and a translator leaves it as it is. Keys in a row make
    one. Code itself does not change."""
    return KEYS.sub(lambda m: m[0] if m[0][0] == "`" else "`%s`" % " ".join(
        key.strip() for key in re.findall(KEY, m[0])), markdown)


def clean(text):
    return CONTROL.sub("", ANSI.sub("", str(text)).replace("\t", "    ")).rstrip()


def body(text, language=None, back="", mark=""):
    """Indented lines of tool text. back is a background color for each line."""
    text = clean(text)
    lines = text.split("\n") if text else []
    extra = len(lines) - MAX_LINES
    if extra > 0:
        lines = lines[:MAX_LINES]
    text = "\n".join(lines)
    if language == "command":
        lines = hl.command(text).split("\n")
    elif language:
        lines = hl.highlight(text, language).split("\n")
    # \033[K carries the background to the edge of the pane.
    out = ["    " + back + mark + line + ("\033[K" if back else "") + RESET
           for line in lines] if text else []
    if extra > 0:
        out.append("    " + DIM + "… %d more lines" % extra + RESET)
    return out


def numbered(text, language):
    """Output of the Read tool: highlight the code, not the line numbers."""
    rows = [re.match(r"(\s*\d+)(?:\t|→)(.*)", line) for line in text.split("\n")]
    count = next((i for i, m in enumerate(rows) if not m), len(rows))
    if not count:
        return body(text)
    code = body("\n".join(m[2] for m in rows[:count]) + "\n.", language)[:count]
    out = ["    " + DIM + m[1].rjust(5) + RESET + "  " + line[4:]
           for m, line in zip(rows, code)]
    if count > MAX_LINES:
        out[MAX_LINES:] = ["    " + DIM + "… %d more lines" % (count - MAX_LINES) + RESET]
    return out + body("\n".join(text.split("\n")[count:]))


def brief(data, columns, icons, failed):
    """A call on one line: when, its name, what it is for, and if it failed."""
    name, args, when = (*data, None)[:3]
    args = args if isinstance(args, dict) else {"input": args}
    title = next((text for text in (args.get("description"), args.get("file_path"),
                                    args.get("command"), *args.values())
                  if isinstance(text, str) and text.strip()), "")
    title = " ".join(CONTROL.sub(" ", title).split())
    color = YELLOW if failed is None else RED if failed else GREEN
    end = "  " + RED + "✗ " + say("failed") + RESET if failed else ""
    start = "%s%s  %s●%s %s%s%s  " % ("   " if icons else "", stamp(when).rstrip(), color, RESET,
                                     BOLD, name, RESET)
    room = columns - width(start) - width(end)
    if width(title) > room:
        out, used = "", 1
        for c in title:
            used += width(c)
            if used > room:
                break
            out += c
        title = out + "…"
    return start + DIM + title + RESET + end


def render_shown(reader, items, i, item, columns, icons=(), waiting=False):
    """One of the items that the sidebar shows, as item, with the empty line
    that separates it from the next one. Calls in a row stay together."""
    if reader.only_tools or item[0] != "call":
        return render(*item, columns, icons, waiting)
    last = i + 1 == len(items) or items[i + 1][0] != "call"
    return brief(item[1], columns, icons, reader.failed(item)) + ("\n\n" if last else "\n")


def render_tool(kind, data, icons=()):
    if kind == "result":
        label, text, failed, name, args, images = (*data, ())[:6]
        head = "  ⎿ " + label + (" failed" if failed else " output")
        language = None if failed else hl.of_output(name, args, text)
        lines = numbered(text, language) if name == "Read" and not failed else body(text, language)
        # With icons, an output lines up with the text of its call.
        margin = "   " if "call" in icons else ""
        return margin + ("\n" + margin).join([(RED if failed else DIM) + head + RESET]
                         + (lines or ["    " + DIM + "(empty)" + RESET])
                         + (["    " + image_label(images)] if images else [])) + "\n\n"
    name, args, when = (*data, None)[:3]
    args = dict(args) if isinstance(args, dict) else {"input": args}
    language = hl.for_file(str(args.get("file_path") or ""))
    title = next((args.pop(key) for key in ("file_path", "description")
                  if args.get(key) and isinstance(args[key], str)), "")
    title = " ".join(CONTROL.sub(" ", title).split())
    out = [BOLD + name + RESET + ("  " + title if title else "")]
    if "command" in args:
        out += body(args.pop("command"), "command")
    if "old_string" in args:
        out += body(args.pop("old_string"), language, REMOVED, RED + "- \033[39m")
        out += body(args.pop("new_string", ""), language, ADDED, GREEN + "+ \033[39m")
    if name == "Write":
        out += body(args.pop("content", ""), language)
    for key, value in args.items():
        language = hl.of_input(name, key)
        if not isinstance(value, str):
            value, language = json.dumps(value, indent=2, ensure_ascii=False), "json"
        if "\n" in value:
            out += ["    " + DIM + key + ":" + RESET] + body(value, language)
        else:
            out += ["    " + DIM + key + ": " + RESET + line[4:] for line in body(value, language)]
    if "call" in icons:
        return beside_icon("call", stamp(when), out) + "\n\n"
    out[0] = BLUE + "● " + RESET + out[0]
    return stamp(when) + "\n".join(out) + "\n\n"


def stripe(text):
    """Put the stripe behind a rendered message, to the edge of the pane, with
    an empty row above and below."""
    out = []
    for line in ("\n" + text + "\n").split("\n"):
        # Fill the row first. Fill again at the end for a line that the
        # terminal wrapped, unless the cursor is on the last column.
        full = width(line) % shutil.get_terminal_size().columns == 0
        out.append(STRIPE + "\033[K" + line.replace(RESET, RESET + STRIPE)
                   + ("" if full else "\033[K") + RESET)
    return "\n".join(out)


def load_icon(image_id, name):
    """The Kitty graphics commands that load an icon, or "" if the terminal
    has no image support or the file is missing."""
    if not sys.stdout.isatty() or os.environ.get("TERM_PROGRAM") not in ("rex", "ghostty"):
        return ""
    # The first folder in the settings that has the file wins. The agent.png
    # of the user can be the logo of Claude. Codex has its own codex.png, or
    # the icon that comes with the plugin.
    paths = [os.path.join(f, name) for f in config.ICONS]
    if name == "agent.png" and config.agent == "Codex":
        paths = [os.path.join(f, "codex.png") for f in config.ICONS] + paths[-1:]
    path = next((p for p in paths if os.path.exists(p)), None)
    if not path:
        return ""
    with open(path, "rb") as f:
        data = f.read()
    if image_id in (ICONS["queued"][0], ICONS["claude waiting"][0]):
        data = badge.queued(data) or data
    data = base64.b64encode(data).decode()
    parts = [data[i:i + 4096] for i in range(0, len(data), 4096)]
    # U=1 shows the image where icon() is printed, so it scrolls with the text.
    # q=2 stops the replies.
    return "".join("\033_G%sm=%d;%s\033\\" % (
        "a=T,U=1,q=2,f=100,i=%d,c=4,r=2," % image_id if i == 0 else "q=2,",
        i < len(parts) - 1, part) for i, part in enumerate(parts))


def icon(kind, row):
    """One row of an icon, 4 placeholder cells wide. The text color carries
    the image ID, and the accents carry the row and column."""
    marks = "\u0305\u030d\u030e\u0310"
    return "\033[38;5;%dm%s\033[39m" % (ICONS[kind][0], "".join(
        "\U0010eeee" + marks[row] + mark for mark in marks))


def beside_icon(kind, head, lines):
    """Put an icon left of the head, such as the time, and the first line, and move all the text
    right of it. The lines have a margin of two columns."""
    first = icon(kind, 0) + " " + head.strip("\n").replace("  ", "", 1)
    lines = [icon(kind, 1) + " " + lines[0]] + [" " * 3 + line for line in lines[1:]]
    return "\n".join([first] + lines)


def stamp(when):
    """The local time of a transcript timestamp, with the date if not today."""
    try:
        at = datetime.fromisoformat(when.replace("Z", "+00:00")).astimezone()
    except (AttributeError, ValueError):
        return ""
    today = at.date() == datetime.now().date()
    return DIM + "  " + at.strftime("%H:%M" if today else "%a %d %b, %H:%M") + RESET + "\n"


def image_label(images):
    count = say("1 image") if len(images) == 1 else say("%d images") % len(images)
    return RESET + BLUE + say("▣ %s, double-click to view") % count + RESET


def image_data(blocks):
    """The images in a list of content blocks, as base64 text."""
    return [b["source"]["data"] for b in blocks if b.get("type") == "image"
            and (b.get("source") or {}).get("type") == "base64"]


def render(kind, text, columns, icons=(), waiting=False):
    """An item as text. While it is waiting for its translation it looks
    quiet, as a queued message."""
    if kind in ("call", "result"):
        return render_tool(kind, text, icons)
    answer = ""
    if kind == "approval":
        text = text["text"], text["when"], (), text["answer"]
        answer = text[3]
    text, when, images = (*text, ())[:3] if isinstance(text, tuple) else (text, None, ())
    time_line = DIM + "  " + say("queued") + RESET + "\n" if kind == "queued" else stamp(when)
    if waiting:
        time_line = "%s%s%s%s%s\n" % (time_line.rstrip(), DIM, " · " if time_line else "  ",
                                     say("translating…"), RESET)
    text = CONTROL.sub("", text.replace("\t", "    ")).strip()
    who = kind.split()[0]
    if who in icons:
        columns = max(20, columns - 3)  # the text starts 3 columns further right
    if kind == "queued":  # quiet, until the agent reads it
        lines, style = [], DIM + ITALIC
        for line in text.split("\n"):
            lines += wrap(line.strip(), "  " + style if lines else style if who in icons
                          else YELLOW + "◷" + RESET + " " + style, "  " + style, columns)
        lines = [line + RESET for line in lines]
        return (beside_icon(who, time_line, lines) if who in icons
                else time_line + "\n".join(lines)) + "\n\n"
    if kind == "you":
        lines = []
        for line in text.strip().split("\n"):
            lines += wrap(line.strip(), "  " if lines else DIM + "❯ ", "  ", columns)
        if images:
            lines.append("  " + image_label(images))
        if who in icons:
            lines = [DIM + lines[0].replace(DIM + "❯ ", "", 1) + RESET] + [
                DIM + line + RESET for line in lines[1:]]
            return beside_icon("queued" if waiting else who, time_line, lines) + "\n\n"
        return time_line + "\n".join(lines) + RESET + "\n\n"
    if kind == "note":
        return YELLOW + "● " + text + RESET + "\n\n"
    if kind == "approval":  # what Claude is asking to run, in plain words
        head, _, rest = text.partition("\n")
        lines = wrap(inline(say("Claude asks to: ").replace("Claude", config.agent, 1) + head, BOLD + YELLOW), "", "", columns - 2)
        if rest.strip():
            lines += [""] + [line[2:] if line.startswith("  ") else line
                             for line in markdown(rest.strip(), columns)]
        if answer:
            said = answer[len(DENIED):].strip() if answer != APPROVED else ""
            lines += [""] if rest.strip() else []
            lines.append(BOLD + (GREEN if answer == APPROVED else RED)
                         + say(APPROVED if answer == APPROVED else DENIED) + RESET
                         + stamp(when).rstrip())
            if said:
                lines += wrap(" ".join(said.split()), "  ", "  ", columns - 2)
        if waiting:
            lines.append(DIM + say("translating…") + RESET)
        return "\n".join(YELLOW + "▌ " + RESET + line for line in lines) + "\n\n"
    lines = markdown(text, columns) or [""]
    # The icon or a white dot takes the place of the first two-space margin.
    lines[0] = lines[0][2:] if lines[0].startswith("  ") else lines[0]
    if waiting:
        quiet = DIM + ITALIC
        lines = [quiet + line.replace(RESET, RESET + quiet) + RESET for line in lines]
    first = lines[0]
    if who in icons:
        text = beside_icon("claude waiting" if waiting else who, time_line, [first] + lines[1:])
    else:
        text = time_line + "\n".join(["● " + first] + lines[1:])
    return (stripe(text) if kind == "claude striped" else text) + "\n\n"


def questions(args):
    """The questions that Claude asks with buttons, as a message."""
    out = []
    for q in (args.get("questions") or []) if isinstance(args, dict) else []:
        out += [q["question"]] + ["- **%s:** %s" % (o["label"], o.get("description") or "")
                                  for o in q.get("options") or []] + [""]
    return "\n".join(out)


def unqueued(record):
    """A message that the user sent while Claude worked, as a normal record.
    Claude Code stores it as an attachment."""
    queued = record.get("attachment")
    if (record.get("type") != "attachment" or not isinstance(queued, dict)
            or queued.get("type") != "queued_command"):
        return record
    return {"type": "user", "timestamp": record.get("timestamp"),
            "isSidechain": record.get("isSidechain"), "isMeta": queued.get("isMeta"),
            "origin": queued.get("origin"), "message": {"content": queued.get("prompt")}}


def messages(record):
    """Yield (kind, (text, timestamp)) for the parts of a transcript record
    worth showing."""
    record = unqueued(record)
    if record.get("isSidechain") or record.get("isMeta"):
        return
    content = (record.get("message") or {}).get("content")
    if record.get("type") == "assistant" and isinstance(content, list):
        for b in content:
            # Claude Code stores some short progress messages as "thinking"
            # records with text. It shows them like any other message.
            text = b.get(b.get("type")) if b.get("type") in ("text", "thinking") else None
            if text and text.strip():
                yield "claude", (with_keys(text), record.get("timestamp"))
            elif b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion":
                if text := questions(b.get("input")):
                    yield "claude", (text, record.get("timestamp"))
    elif record.get("type") == "user":
        result = record.get("toolUseResult")
        if (isinstance(result, dict) and isinstance(result.get("answers"), dict)
                and isinstance(result.get("questions"), list)):
            if result["answers"]:
                yield "you", ("\n".join(map(str, result["answers"].values())),
                              record.get("timestamp"), [])
            return
        if (record.get("origin") or {}).get("kind") != "human":
            return
        images = image_data(content) if isinstance(content, list) else []
        if isinstance(content, list):
            content = "\n".join(b.get("text", "") for b in content
                                if b.get("type") == "text")
        content = re.sub(r"<system-reminder.*?</system-reminder>", "",
                         content or "", flags=re.S)
        if content.strip() or images:
            yield "you", (content, record.get("timestamp"), images)


def tool_records(record, names):
    """Yield the tool calls and outputs in a transcript record.

    names maps tool call IDs to a label, so an output can say whose it is.
    """
    if record.get("isSidechain"):
        return
    content = (record.get("message") or {}).get("content")
    if record.get("type") not in ("assistant", "user") or not isinstance(content, list):
        return
    for b in content:
        kind = b.get("type") or ""
        if kind.endswith("tool_use"):
            args = b.get("input")
            about = explain.subject(args)
            name = b.get("name", "Tool")
            label = name + (" (" + os.path.basename(about) + ")" if about else "")
            names[b.get("id")] = (" ".join(CONTROL.sub(" ", label).split()), name, args)
            yield "call", (name, args, record.get("timestamp"))
        elif kind.endswith("tool_result"):
            text = b.get("content")
            images = image_data(text) if isinstance(text, list) else []
            if isinstance(text, list):
                text = "\n".join(p.get("text") or "[%s]" % p.get("type") for p in text)
            elif not isinstance(text, str):
                text = json.dumps(text, indent=2, ensure_ascii=False) if text else ""
            label, name, args = names.get(b.get("tool_use_id"), ("Tool", "", {}))
            yield "result", (label, text, bool(b.get("is_error")), name, args, images)


POP_UP = """
local _, err = rex.session.new_layer{
  bounds = { 0.06, 0.06, 0.88, 0.88 }, focus = true,
  layout = rex.layout.block{
    flavor = "com.superlogical.terminal.shell", label = "agent popup",
    options = { command = rex.args.command } } }
if err ~= nil then error(err, 0) end
"""


def words(item):
    """The text of a message that can be translated, or None."""
    kind, data = item
    if kind in ("call", "result", "note"):
        return None
    text = data["text"] if kind == "approval" else data[0] if isinstance(data, tuple) else data
    return text if text.strip() else None


def translated(item):
    """The item as it is shown, with its text translated if that is ready."""
    text = words(item)
    if text is None or translation.of(text) == text:
        return item
    kind, data = item
    new = translation.of(text)
    if kind == "approval":
        if translation.language == "es":
            new = explain.spanish_headings(new)
        return kind, {**data, "text": new}
    return kind, (new, *data[1:]) if isinstance(data, tuple) else new


class Reader:
    def __init__(self, block, tools=False):
        self.block, self.names = block, {}
        self.only_tools = tools  # the sidebar that has no messages
        self.with_tools = False  # whether tool calls show between messages
        self.path = self.file = None
        self.codex = None  # reads the records when the agent is Codex
        # Of a request of Codex: how many answers the screen had before it.
        self.before = {}
        # (number, item) in the order of the transcript. Two lists, so that
        # many tool calls do not push the messages out.
        self.tail, self.talk, self.work, self.number = b"", [], [], 0
        self.count = 0     # Claude messages read so far, for the stripes
        self.fresh = False # whether a new request is in the messages
        self.failures = 0  # status checks failed in a row
        self.pending = {}  # tool calls without a result: id -> (id, name, args)
        self.asked = self.explanation = None  # the call being explained
        # Requests without an answer yet, by the ID of their call, and since
        # when Claude no longer waits for them.
        self.requests, self.left = {}, {}
        self.texts = {}    # the text of the requests that came before their call
        self.seen = None   # the last request, and its call
        self.note = ""     # what the bottom row says while Claude waits
        # What waits until Claude reads it: messages, and notices that do
        # not show.
        self.queue = []

    @property
    def shown(self):
        """The items to show, in order. Between messages, a call stands for
        its output too."""
        # Whether each call failed, by the input that it shares with its output.
        self.ended = {id(i[1][4]): i[1][2] for _, i in self.work if i[0] == "result"}
        if self.only_tools:
            rows = self.work
        elif self.with_tools:
            rows = sorted(self.talk + self.work, key=lambda row: row[0])
        else:
            rows = self.talk
        waiting = [] if self.only_tools else [i for i in self.queue if i[0] == "queued"]
        return [item for _, item in rows
                if self.only_tools or item[0] != "result"] + waiting

    def failed(self, call):
        """Whether a call failed. None while it runs."""
        return self.ended.get(id(call[1][1]))

    def on_queue(self, record):
        """Follow the queue of Claude Code. True if it changed."""
        text, does = record.get("content") or "", record.get("operation")
        if does == "enqueue":
            typed = text.strip() and not NOTICE.match(text)
            self.queue.append(("queued" if typed else "note", (text, None, [])))
        elif does == "dequeue":
            del self.queue[:1]
        elif does == "remove":
            at = next((i for i, item in enumerate(self.queue) if item[1][0] == text), None)
            if at is not None:
                del self.queue[at]
        elif does == "popAll":  # back in the input, to edit
            self.queue.clear()
        return True

    def add(self, to, item):
        self.number += 1
        to.append((self.number, item))
        del to[:-(KEEP_TOOLS if to is self.work else KEEP)]

    def call(self, method):
        try:
            r = subprocess.run(["rex", "block", "call", "-b", self.block, method],
                               capture_output=True, text=True, timeout=10)
            return json.loads(r.stdout).get("records") or [] if r.returncode == 0 else None
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return None

    def find_transcript(self):
        status = next((r for r in self.call("program_status") or [] if r.get("app") == "codex"), None)
        if status:
            pid = (status.get("owner") or {}).get("pid")
            return codex.transcript(pid) if isinstance(pid, int) else None
        for rec in self.call("program_resume_records") or []:
            cmd = rec.get("command") or []
            if rec.get("program") == "claude" and "--resume" in cmd[:-1]:
                sid = cmd[cmd.index("--resume") + 1]
                root = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
                hits = glob.glob(os.path.join(root, "projects", "*", glob.escape(sid) + ".jsonl"))
                if hits:
                    config.claude = rec.get("program_path") or config.claude
                    return max(hits, key=os.path.getmtime)
        return None

    def follow_session(self):
        """Switch to the pane's current transcript. True if it changed."""
        path = self.find_transcript()
        if not path or path == self.path:
            return False
        if self.file:
            self.file.close()
        self.path = path
        self.open(path)
        self.drop_explanation()
        return True

    def open(self, path):
        self.file = open(path, "rb")
        self.codex = codex.Codex() if codex.meta(path) else None
        config.agent = "Codex" if self.codex else "Claude"
        self.before = {}
        self.tail, self.talk, self.work, self.count = b"", [], [], 0
        self.pending, self.requests, self.left = {}, {}, {}
        self.texts, self.seen, self.queue = {}, None, []

    def read_new(self):
        """Read what Claude added. True if the view has something new."""
        if not self.file:
            return False
        data = self.tail + self.file.read()
        *lines, self.tail = data.split(b"\n")
        talk = work = False
        for line in lines:
            try:
                record = json.loads(line)
                if record.get("type") == "queue-operation":
                    talk |= self.on_queue(record)
                for record in self.codex.convert(record) if self.codex else [record]:
                    if record.get("type") == "denied":
                        talk |= self.refuse(record.get("timestamp"))
                        continue
                    self.track(record)
                    for kind, text in messages(record):
                        if kind == "claude":
                            self.count += 1
                            if self.count % 2 == 0:
                                kind = "claude striped"
                        if kind == "you":
                            self.queue = [i for i in self.queue if i[0] != "queued"
                                          or i[1][0].strip() != text[0].strip()]
                        self.add(self.talk, (kind, text))
                        talk = True
                    for item in tool_records(record, self.names):
                        self.add(self.work, item)
                        work = True
                    talk |= self.settle(record)
            except (ValueError, AttributeError):
                continue
        return work if self.only_tools else talk or (work and self.with_tools)

    def track(self, record):
        """Keep the list of tool calls that have no result yet."""
        content = (record.get("message") or {}).get("content")
        if record.get("isSidechain") or not isinstance(content, list):
            return
        for b in content:
            if b.get("type") == "tool_use":
                call = self.pending[b.get("id")] = (b.get("id"), b.get("name", ""), b.get("input"))
                self.link(call)
            elif b.get("type") == "tool_result":
                self.pending.pop(b.get("tool_use_id"), None)

    def link(self, call):
        """Give a request that came before its call the ID of the call."""
        for key in list(self.requests):
            if key in self.texts and explain.about(call, self.texts[key]):
                del self.texts[key]
                self.requests[call[0]] = self.requests.pop(key)
                if key in self.before:
                    self.before[call[0]] = self.before.pop(key)
                if key in self.left:
                    self.left[call[0]] = self.left.pop(key)
                if self.asked and self.asked[0] == key:
                    self.asked = (call[0], *self.asked[1:])
                    if self.seen:
                        self.seen = self.seen[0], (*call[:3], "")
                return

    def refuse(self, when):
        """Note that the user stopped Codex, which denies what it still asks
        for."""
        waiting = [r for r in self.requests.values() if not r["answer"]]
        for request in waiting:
            request.update(answer=DENIED, when=when)
        return bool(waiting)

    def read_answers(self, screen):
        """Note the answers that the screen of Codex shows."""
        answers = explain.codex_answers(screen)
        for key, request in self.requests.items():
            at = self.before.get(key, len(answers))
            if not request["answer"] and at < len(answers):
                request.update(answer=APPROVED if answers[at] else DENIED,
                               when=datetime.now(timezone.utc).isoformat())
                self.fresh = True

    def settle(self, record):
        """Note what the user answered, now that the output of a call is
        there. Only a denial is in the transcript of an earlier session."""
        content = (record.get("message") or {}).get("content")
        changed = False
        if (record.get("type") != "user" or record.get("isSidechain")
                or not isinstance(content, list)):
            return False
        for b in content:
            if b.get("type") != "tool_result":
                continue
            key, text = b.get("tool_use_id"), b.get("content")
            if isinstance(text, list):
                text = "\n".join(p.get("text") or "" for p in text)
            denied = bool(b.get("is_error")) and str(text).startswith(REJECTED)
            request = self.requests.pop(key, None)
            self.left.pop(key, None)
            if request is None:
                _, name, args = self.names.get(key, ("", "", {}))
                if not denied or name in explain.SKIP:
                    continue
                request = {"text": explain.title(name, args), "answer": "", "when": None}
                self.add(self.talk, ("approval", request))
            if request["answer"] and not denied:
                continue
            said = SAID.search(text) if denied else None
            request["answer"] = (DENIED + " " + (said[1] if said else "")) if denied else APPROVED
            request["when"] = record.get("timestamp")
            changed = True
        return changed

    def settle_running(self):
        """Note an approval while the call still runs. True if there is one.
        It waits a second, because a denial also ends the wait."""
        done = [k for k, since in self.left.items() if time.time() - since >= 1]
        for key in done:
            self.requests[key].update(answer=APPROVED, when=datetime.fromtimestamp(
                self.left.pop(key), timezone.utc).isoformat())
        return bool(done)

    def leave(self, key):
        if self.codex:
            return  # its screen or its transcript says it
        if key in self.requests and not self.requests[key]["answer"]:
            self.left.setdefault(key, time.time())

    def drop_explanation(self):
        if self.explanation:
            self.explanation.stop()
        self.asked = self.explanation = None

    def screen(self):
        """The text on the screen of Claude's pane, or "" on failure."""
        try:
            r = subprocess.run(["rex", "capture", "-b", self.block, "--trim"],
                               capture_output=True, text=True, timeout=10)
            return r.stdout if r.returncode == 0 else ""
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return ""

    def requested(self, asks):
        """The call that the first request is about. The same request gives
        the same call for as long as it waits."""
        if self.codex:
            at = str(asks[0].get("updated_at"))
            if self.seen and self.seen[0] == at:
                return self.seen[1]
            screen = self.screen()
            call = explain.codex_request(screen, self.codex.running, at + " ")
            if not call:
                return None  # the prompt can still come
            if self.seen and call[3] == self.seen[1][3]:
                call = self.seen[1]
            self.before.setdefault(call[0], len(explain.codex_answers(screen)))
            self.seen = at, call
            return call
        calls = list(self.pending.values())
        for ask in asks:
            request, at = ask.get("msg") or "", ask.get("updated_at") or ""
            if self.seen and self.seen[0] == (at, request):
                return self.seen[1]
            call = (explain.choose(calls, request)
                    or explain.choose(calls, request, self.screen(), at + " "))
            if not call:
                continue  # the prompt can still come
            if self.seen and call[3] and call[3] == self.seen[1][3]:
                call = self.seen[1]
            self.seen = (at, request), call
            return call
        return None

    def check_status(self):
        """Notice when Claude waits for the user, and start to explain what
        it asks for."""
        records = self.call("program_status")
        self.failures = self.failures + 1 if records is None else 0
        if records is None:
            return
        if self.codex and any(not r["answer"] for r in self.requests.values()):
            self.read_answers(self.screen())
        waiting = [r for r in records if r.get("state") == "blocked"]
        if not waiting:
            self.seen = None
            for key in self.requests:
                self.leave(key)
            self.drop_explanation()
            self.note = ""
            return
        if not self.explanation:
            self.note = "● Claude is waiting for you. Answer in its pane."
        asks = [r for r in waiting if r.get("kind") != "question"]
        if not asks or self.only_tools:
            return
        # Rex says what each request is for, such as "approve Bash: npm test".
        call = self.requested(asks)
        if call and call[0] != (self.asked or [None])[0]:
            self.leave((self.asked or [None])[0])
            self.drop_explanation()
            self.asked = call
            self.left.pop(call[0], None)
            if call[3]:
                self.texts[call[0]] = call[3]
            if call[0] not in self.requests:
                text = explain.title(call[1], call[2])
                shown = (call[2].get("command") or call[2].get("prompt")
                         if isinstance(call[2], dict) else None)
                if not config.EXPLAIN and shown:
                    text += "\n```%s\n%s\n```" % ("bash" if "command" in call[2] else "", shown)
                self.requests[call[0]] = {"text": text, "answer": "", "when": None}
                self.add(self.talk, ("approval", self.requests[call[0]]))
                self.fresh = True
            if not config.EXPLAIN:
                return
            self.explanation = explain.Explanation(*call)
            self.note = "● Claude is waiting for you. Explaining the request…"

    def explained(self):
        """Add the finished explanation to its request. True if the messages
        changed."""
        fresh, self.fresh = self.fresh, False
        if not self.explanation:
            return fresh
        text = self.explanation.poll()
        if text is None:
            return fresh
        self.explanation = None
        key, name, args = self.asked[:3]
        if key in self.requests:
            self.requests[key]["text"] = explain.title(name, args) + "\n" + text
        self.note = "● Claude is waiting for you. Answer in its pane."
        return True

    def pop_up(self, item):
        """Open an item large, in a floating pane over this window."""
        item = translated(item)
        kind, data = item
        parts, images = [item], []
        if kind in ("call", "result"):
            # Show a call and its output together. They share the input.
            args = data[1] if kind == "call" else data[4]
            parts = [i for _, i in self.work if i[0] in ("call", "result")
                     and (i[1][1] if i[0] == "call" else i[1][4]) is args] or [item]
            images = [image for k, d in parts if k == "result" for image in d[5]]
            parts = [(k, d if k == "call" else (*d[:5], [])) for k, d in parts]
        elif kind in ("you", "queued"):
            images = data[2]
            parts = [("claude", data[:2])] if data[0].strip() else []
        elif kind == "approval":
            parts = [(kind, dict(data))]
        elif kind == "claude striped":
            parts = [("claude", data)]
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump({"parts": parts, "images": images, "agent": config.agent}, f)
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "agent_sidebar.py")
        try:
            done = subprocess.run(["rex", "do", "-e", POP_UP, "--args", json.dumps(
                {"command": [sys.executable, script, "popup", f.name, "--config", config.SOURCE]})], capture_output=True, timeout=10).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            done = False
        if not done:
            os.unlink(f.name)


def show(path, view):
    """Print what a sidebar shows for a transcript, for tests."""
    reader = Reader("", tools=view == "tools")
    reader.with_tools = view == "all"
    reader.open(path)
    reader.read_new()
    items = reader.shown
    sys.stdout.write("".join(render_shown(reader, items, i, item, 80)
                             for i, item in enumerate(items)))


def run(block, tools):
    reader = Reader(block, tools)

    def columns():
        return max(20, min(shutil.get_terminal_size().columns - 1, 120))

    def load_icons():
        loads = {kind: load_icon(*ICONS[kind]) for kind in ICONS}
        return {kind: load for kind, load in loads.items() if load}

    icons = load_icons()
    cache = {}  # id of an item -> its rows

    def refresh(fresh=False):
        """Lay out what is new, or everything after a change of size."""
        nonlocal cache, icons
        if fresh:
            cache, icons = {}, load_icons()
            pager.write("".join(icons.values()))
        wide = shutil.get_terminal_size().columns
        items = reader.shown or [("note", say("Nothing to show for this pane yet."))]
        old, cache, done = cache, {}, {}
        for i, item in enumerate(items):
            shown = translated(item)
            waiting = translation.on and words(item) in translation.busy
            tool = item[0] == "call" and not reader.only_tools and (
                reader.failed(item), i + 1 == len(items) or items[i + 1][0] != "call")
            key = id(item), shown is not item, waiting, tool, str(item[1]) if item[0] == "approval" else ""
            done[id(item)] = cache[key] = old.get(key) or [
                (row, item) for line in render_shown(
                    reader, items, i, shown, columns(), icons, waiting)[:-1].split("\n")
                for row in fold(line, wide)]
        # Keep the first message in view that is still there in its place.
        # It can be gone, when it was a tool call or an old message.
        anchor = next((r[1] for r in pager.rows[pager.top:] if id(r[1]) in done), None)
        above = 0
        if anchor is not None:
            above = max(0, pager.top - next(i for i, r in enumerate(pager.rows) if r[1] is anchor))
        pager.rows = [row for item in items for row in done[id(item)]]
        if not pager.follow and anchor is not None:
            pager.top = above + next(i for i, r in enumerate(pager.rows) if r[1] is anchor)
        pager.draw()

    def bar():
        """The bottom row: what Claude waits for, and the buttons."""
        note = say(reader.note).replace("Claude", config.agent, 1)
        if translation.on and not note:
            note = translation.problem
        if translation.busy and not note:
            note = say("Translating…")
        hint = config.KEY + say(" show/hide · customize")
        buttons = [] if reader.only_tools else [
            ("tools", say(" Tools "), reader.with_tools)]
        if buttons and config.CHOICES:
            buttons.append(("language", " %s " % (
                config.language_names(translation.language)[1] if translation.on
                else "Translate"), translation.on))
        changed = (note, buttons, hint) != (pager.note, pager.buttons, pager.hint)
        pager.note, pager.buttons, pager.hint = note, buttons, hint
        return changed

    def translate():
        """Ask for the messages in view, and for the last ones, the newest
        first. True if some are new."""
        view = {id(item): item for _, item in pager.rows[pager.top:pager.top + pager.height()]
                if item and words(item)}
        last = list(view.values())[::-1]
        last += [item for item in reversed(reader.shown) if words(item)][:TRANSLATED]
        asked = [translation.want([words(item) for item in last
                                   if (item[0] == "approval") == requests], requests)
                 for requests in (False, True)]
        return any(asked)

    with Pager(say) as pager:
        reader.follow_session()
        reader.read_new()
        bar()
        refresh(fresh=True)
        checked = time.monotonic()
        try:
            while True:
                for event in pager.read(0.4):
                    if event == "quit":
                        # Esc does nothing here; qqq closes the sidebar.
                        if not pager.escaped:
                            return
                    elif event[0] == "button":
                        if event[1] == "help":
                            text = (translation.on and config.HELP.get(translation.language)
                                    or config.HELP.get("en"))
                            if text:
                                reader.pop_up(("claude", (text, None)))
                            continue
                        if event[1] == "language":
                            pager.menu = [("to:" + code, " %s %s " % (
                                "✓" if code == translation.language else " ",
                                config.language_names(code)[1] if code else "Original"))
                                for code in ["", *config.CHOICES]]
                            pager.draw()
                            continue
                        if event[1].startswith("to:"):
                            translation.choose(event[1][3:])
                        else:
                            reader.with_tools = not reader.with_tools
                        bar()
                        refresh(fresh=True)
                    elif event[1] and event[1][0] != "note":
                        reader.pop_up(event[1])
                if time.monotonic() - checked > POLL_SESSION:
                    checked = time.monotonic()
                    if reader.follow_session():
                        pager.follow = True
                        reader.read_new()
                        refresh(fresh=True)
                    reader.check_status()
                    if reader.failures >= 5:
                        return  # the Claude pane is gone
                changed = reader.read_new() | reader.settle_running() | reader.explained() | translation.finished()
                changed |= translate()
                if pager.resized:
                    pager.resized = False
                    refresh(fresh=True)
                elif bar() or changed:
                    refresh()
        except KeyboardInterrupt:
            pass
        finally:
            reader.drop_explanation()
            translation.stop()

