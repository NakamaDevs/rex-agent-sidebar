"""Shows one item of the sidebar large, in a floating pane."""
import base64
import json
import os
import subprocess
import tempfile

import editor
import sidebar as cm
from pager import RESET, Pager, fold
from translate import label

# Accents that number the rows of an image, from the Kitty graphics protocol.
MARKS = (
    "\u0305\u030d\u030e\u0310\u0312\u033d\u033e\u033f\u0346\u034a"
    "\u034b\u034c\u0350\u0351\u0352\u0357\u035b\u0363\u0364\u0365"
    "\u0366\u0367\u0368\u0369\u036a\u036b\u036c\u036d\u036e\u036f"
    "\u0483\u0484\u0485\u0486\u0487\u0592\u0593\u0594\u0595\u0597"
    "\u0598\u0599\u059c\u059d\u059e\u059f\u05a0\u05a1\u05a8\u05a9"
    "\u05ab\u05ac\u05af\u05c4\u0610\u0611\u0612\u0613\u0614\u0615"
    "\u0616\u0617\u0657\u0658\u0659\u065a\u065b\u065d\u065e\u06d6"
    "\u06d7\u06d8\u06d9\u06da\u06db\u06dc\u06df\u06e0\u06e1\u06e2"
    "\u06e4\u06e7\u06e8\u06eb\u06ec\u0730\u0732\u0733\u0735\u0736"
    "\u073a\u073d\u073f\u0740\u0741\u0743\u0745\u0747\u0749\u074a"
    "\u07eb\u07ec\u07ed\u07ee\u07ef\u07f0\u07f1\u07f3\u0816\u0817"
    "\u0818\u0819\u081b\u081c\u081d\u081e\u081f\u0820\u0821\u0822"
)


def png(image):
    """An image from the transcript as PNG bytes and its size, or None."""
    data = base64.b64decode(image)
    with tempfile.TemporaryDirectory() as folder:
        source, target = os.path.join(folder, "in"), os.path.join(folder, "out.png")
        with open(source, "wb") as f:
            f.write(data)
        # The terminal takes PNG only.
        if data[:4] != b"\x89PNG":
            try:
                subprocess.run(["sips", "-s", "format", "png", source, "--out", target],
                               capture_output=True, timeout=30)
                with open(target, "rb") as f:
                    data = f.read()
            except (OSError, subprocess.TimeoutExpired):
                return None
    if data[:4] != b"\x89PNG":
        return None
    return data, int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big")


def image_rows(number, picture, pager):
    """Load an image and give the text rows that show it."""
    data, w, h = picture
    rows, columns, cell_w, cell_h = pager.size()
    scale = min(1.5, (columns - 4) * cell_w / w, (rows - 5) * cell_h / h)
    c = max(1, round(w * scale / cell_w))
    r = max(1, min(len(MARKS), round(h * scale / cell_h)))
    code = base64.b64encode(data).decode()
    parts = [code[i:i + 4096] for i in range(0, len(code), 4096)]
    pager.write("".join("\033_G%sm=%d;%s\033\\" % (
        "a=T,U=1,q=2,f=100,i=%d,c=%d,r=%d," % (number, c, r) if i == 0 else "q=2,",
        i < len(parts) - 1, part) for i, part in enumerate(parts)))
    # The color carries the image number. The first cell says the row, and
    # the cells after it count the columns themselves.
    return ["  \033[38;5;%dm\U0010eeee%s%s%s%s" % (
        number, MARKS[y], MARKS[0], "\U0010eeee" * (c - 1), RESET) for y in range(r)]


def run(path):
    """path is JSON that the sidebar wrote. It is deleted once read."""
    with open(path) as f:
        item = json.load(f)
    os.unlink(path)
    cm.config.agent = item.get("agent") or cm.config.agent
    parts = [(kind, tuple(data)) for kind, data in item["parts"]
             if kind in ("call", "result")]
    if (cm.config.EDITOR and parts and len(parts) == len(item["parts"])
            and not item["images"] and editor.show(cm.config.EDITOR, parts, cm.config.VIEW)):
        return
    cm.MAX_LINES = 50_000
    pictures = [png(i) for i in item["images"]]

    with Pager(label) as pager:
        def layout():
            columns = pager.size()[1]
            lines = [cm.DIM + label("  Esc to close") + RESET, ""]
            for n, picture in enumerate(pictures):
                lines += (image_rows(100 + n, picture, pager) if picture
                          else ["  This image could not be shown."]) + [""]
            for kind, text in item["parts"]:
                text = tuple(text) if isinstance(text, list) else text
                lines += cm.render(kind, text, min(columns - 2, 140)).rstrip("\n").split("\n") + [""]
            pager.rows = [(row, None) for line in lines for row in fold(line, columns)]

        layout()
        pager.follow = False
        pager.draw()
        while "quit" not in pager.read(0.3):
            if pager.resized:
                pager.resized = False
                layout()
                pager.draw()

