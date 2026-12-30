"""Syntax highlighting with Pygments, if it is installed.

Languages come from context (file names, commands, code fences), not from
guessing at the text. Anything unknown stays plain.
"""
import functools
import json
import os
import re

try:
    from pygments.lexers import get_lexer_by_name, get_lexer_for_filename
    from pygments.styles import get_style_by_name
    from pygments.util import ClassNotFound
except ImportError:
    get_lexer_by_name = None

STYLE = "github-dark"
MAX_CHARS = 200_000  # longer text stays plain, to keep the view quick
HEREDOC = re.compile(r"<<-?\s*(['\"]?)(\w+)\1")
RUNNERS = (("python", "python"), ("node", "javascript"), ("bun", "typescript"),
           ("deno", "typescript"), ("ruby", "ruby"), ("lua", "lua"), ("rex do", "lua"),
           ("psql", "postgresql"), ("sqlite3", "sql"), ("bash", "bash"), ("zsh", "bash"))


@functools.lru_cache(None)
def colors():
    try:
        style = get_style_by_name(STYLE)
    except ClassNotFound:
        style = get_style_by_name("github-dark")
    out = {}
    for token, look in style:
        code = ""
        if look["color"]:
            n = int(look["color"], 16)
            code = "\033[38;2;%d;%d;%dm" % (n >> 16, n >> 8 & 255, n & 255)
        out[token] = code
    return out


def color(token):
    while token not in colors() and token.parent:
        token = token.parent
    return colors().get(token, "")


@functools.lru_cache(None)
def lexer(language):
    try:
        return get_lexer_by_name(language, stripnl=False, ensurenl=False)
    except ClassNotFound:
        return None


@functools.lru_cache(512)
def for_file(path):
    """The language name for a file path, or None."""
    if not get_lexer_by_name or not path:
        return None
    try:
        return get_lexer_for_filename(os.path.basename(path)).aliases[0]
    except (ClassNotFound, IndexError):
        return None


@functools.lru_cache(2048)
def highlight(text, language):
    """text with colors. Each line stands alone, and only the text color is
    changed, so a line can sit on a background."""
    if not (get_lexer_by_name and language and len(text) <= MAX_CHARS):
        return text
    lex = lexer(language)
    if not lex:
        return text
    out = []
    for token, value in lex.get_tokens(text):
        code = color(token)
        out.append("\n".join(code + part + "\033[39m" if code and part.strip() else part
                             for part in value.split("\n")))
    result = "".join(out)
    # Never let a lexer change the number of lines.
    return result if result.count("\n") == text.count("\n") else text


def command(text):
    """A shell command, with each heredoc in its own language."""
    out, shell, lines, i = [], [], text.split("\n"), 0

    def flush():
        if shell:
            out.append(highlight("\n".join(shell), "bash"))
            shell.clear()

    while i < len(lines):
        line = lines[i]
        i += 1
        shell.append(line)
        m = HEREDOC.search(line)
        if not m:
            continue
        end = next((j for j in range(i, len(lines)) if lines[j].strip() == m[2]), None)
        if end is None:
            continue
        language = heredoc_language(line[:m.start()], line[m.end():])
        if language and end > i:
            flush()
            out.append(highlight("\n".join(lines[i:end]), language))
            i = end
            out.append("\033[2m" + lines[i] + "\033[22m")
        else:
            shell.extend(lines[i:end + 1])
        i = max(i, end) + 1
    flush()
    return "\n".join(out)


def heredoc_language(before, after):
    target = re.search(r">>?\s*(['\"]?)([^\s'\"|&;<>]+)\1", before + " " + after)
    if target and not target[2].startswith("/dev/") and for_file(target[2]):
        return for_file(target[2])
    last = re.split(r"[|;&]+", before)[-1]
    for word, language in RUNNERS:
        if re.search(r"(^|[\s/])" + re.escape(word), last):
            return language
    return None


def of_output(name, args, text):
    """The language of a tool's output, or None for plain text."""
    args = args if isinstance(args, dict) else {}
    if name == "Read":
        return for_file(args.get("file_path"))
    if re.match(r"diff --git |--- \S.*\n\+\+\+ |Index: ", text):
        return "diff"
    start = text.lstrip()[:1]
    if start in ("{", "[") and len(text) <= MAX_CHARS:
        try:
            json.loads(text)
            return "json"
        except ValueError:
            pass
    if name == "Bash":
        # One plain command that prints one file.
        cmd = str(args.get("command", "")).strip()
        m = re.fullmatch(r"(?:cat|head|tail|sed -n|bat)\b[^|;&<>\n]*?([^\s'\"|;&<>]+)['\"]?", cmd)
        if m:
            return for_file(m[1])
    return None


def of_input(name, key):
    """The language of a tool argument that holds code, or None."""
    if key in ("code", "script", "text"):
        if re.search(r"figma|javascript|Workflow", name):
            return "javascript"
        return "python" if key == "code" else None
    return {"sql": "sql", "prompt": "markdown", "markdown": "markdown"}.get(key)
