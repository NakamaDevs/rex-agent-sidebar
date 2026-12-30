"""Opens a tool call in the editor of the user."""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile

from sidebar import clean


def files(parts):
    """The files that show a call and its output: name and text. The name
    tells the editor which colors to use."""
    out = []
    for kind, data in parts:
        name, args = (data[3], data[4]) if kind == "result" else data[:2]
        args = args if isinstance(args, dict) else {"input": args}
        path = str(args.get("file_path") or "")
        base = path.split("/")[-1]
        if kind == "result":
            text, failed = data[1], data[2]
            if name == "Read" and not failed and base:
                out.append((base, clean(re.sub(r"^ *\d+[→\t]", "", text, flags=re.M))))
            else:
                out.append(("error.txt" if failed else "output.txt", clean(text)))
        elif isinstance(args.get("command"), str):
            about = " ".join(str(args.get("description") or "").split())
            out.append(("command.sh", ("# %s\n" % about if about else "") + args["command"]))
        elif isinstance(args.get("old_string"), str):
            rows = ["-" + line for line in args["old_string"].split("\n")]
            rows += ["+" + line for line in str(args.get("new_string") or "").split("\n")]
            out.append(("change.diff", "--- %s\n+++ %s\n@@ @@\n%s" % (path, path, "\n".join(rows))))
        elif isinstance(args.get("content"), str) and base:
            out.append((base, args["content"]))
        else:
            out.append(("input.json", json.dumps(args, ensure_ascii=False, indent=2)))
    return out


def command(editor, paths, view=""):
    """The command that opens files to read, one above the other. In Nvim, the
    script view then arranges them."""
    words = editor.split()
    program = os.path.basename(words[0])
    # Read only, with no swap file or history.
    flags = ["-R", "-n", "-i", "NONE", "-o"] if program in ("nvim", "vim") else []
    if program == "nvim" and view:
        flags += ["-c", "lua dofile([[%s]])" % view]
    return words + flags + paths


def show(editor, parts, view=""):
    """Show the parts in the editor until it closes. False if it did not
    start."""
    signal.signal(signal.SIGHUP, lambda *_: sys.exit(0))
    with tempfile.TemporaryDirectory(prefix="agent-sidebar-") as folder:
        paths = []
        for i, (name, text) in enumerate(files(parts), 1):
            os.mkdir(os.path.join(folder, str(i)))
            paths.append(os.path.join(folder, str(i), name))
            with open(paths[-1], "w", encoding="utf-8") as f:
                f.write(text + "\n")
        try:
            subprocess.run(command(editor, paths, view))
            return True
        except OSError:
            return False
