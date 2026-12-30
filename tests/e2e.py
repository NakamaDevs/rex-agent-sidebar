#!/usr/bin/env python3
"""End-to-end tests: the sidebar in real Rex panes, with simulated clicks.

  tests/e2e.py          replay: a scripted agent, so no model is used
  tests/e2e.py live     real Claude Code and Codex, which uses your accounts
  tests/e2e.py all      both

Add words to choose what runs, such as: tests/e2e.py replay codex
Run scripts/build.sh first. The sessions close at the end, and your settings
and conversations are not used. --keep leaves the sessions open.
"""
import base64
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REX = shutil.which("rex")
ENV = {k: v for k, v in os.environ.items() if not k.startswith(("REX_BLOCK", "REX_SESSION", "CLAUDE"))}
VIEW = """local o={} for _,w in ipairs(rex.session.view{}.windows) do
for _,l in ipairs(w.layers) do for _,b in ipairs(l.blocks or {}) do
o[#o+1]={id=b.block_id,label=b.label or ""} end end end return o"""
SPLIT = """local _,err=rex.session.new_split{anchor_id=rex.args.anchor,direction="horizontal",
side="before",ratio=0.5,focus=false,layout=rex.layout.block{
flavor="com.superlogical.terminal.shell",label="e2e sidebar",
options={command=rex.args.command}}} if err~=nil then error(err,0) end"""


def rex(*args):
    r = subprocess.run([REX, *args], capture_output=True, text=True, env=ENV, timeout=20)
    return r.stdout if r.returncode == 0 else ""


def until(check, seconds=8):
    end = time.monotonic() + seconds
    while True:
        value = check()
        if value or time.monotonic() > end:
            return value
        time.sleep(.2)


class Session:
    """A Rex session with panes to read and click."""

    def __init__(self, label, cwd, command):
        out = rex("new", label, "--keep-open", "--cwd", str(cwd), "--shell", "none",
                  "--json", "--", *command)
        self.id = re.search(r"session:[0-9a-f-]+", out)[0]
        self.first = until(lambda: self.panes() and self.panes()[0]["id"])

    def panes(self):
        try:
            return json.loads(rex("do", "-s", self.id, "-e", VIEW))
        except ValueError:
            return []

    def pane(self, label):
        return next((p["id"] for p in self.panes() if p["label"].startswith(label)), None)

    def screen(self, pane, form="text"):
        text = rex("capture", "-s", self.id, "-b", pane, "--format=" + form)
        return re.sub("[\U0010eeee\u0300-\u036f\u0483-\u0487]", "", text) if form == "text" else text

    def raw(self, pane):
        return rex("capture", "-s", self.id, "-b", pane, "--format=text")

    def send(self, pane, text):
        rex("block", "call", "-s", self.id, "-b", pane, "write", json.dumps({"data": text}))

    def click(self, pane, word, times=1, option=False):
        lines = self.raw(pane).split("\n")
        y = max((i for i, line in enumerate(lines) if word in line), default=None)
        assert y is not None, "not on screen: " + word
        x, button = lines[y].index(word) + 2, 8 if option else 0
        for _ in range(times):
            self.send(pane, "\033[<%d;%d;%dM\033[<%d;%d;%dm" % (button, x, y + 1, button, x, y + 1))

    def drag(self, pane, first, last):
        """Selects from the start of one text to the end of another."""
        lines = self.raw(pane).split("\n")
        at = lambda word: max(i for i, line in enumerate(lines) if word in line)
        cells = lambda s: len(re.sub("[\u0300-\u036f\u0483-\u0487]", "", s))
        y1, y2 = at(first), at(last)
        x1 = cells(lines[y1].split(first)[0]) + 1
        x2 = cells(lines[y2].split(last)[0] + last)
        self.send(pane, "\033[<0;%d;%dM\033[<32;%d;%dM\033[<32;%d;%dM\033[<0;%d;%dm" % (
            x1, y1 + 1, x1 + 1, y1 + 1, x2, y2 + 1, x2, y2 + 1))

    def kill(self):
        rex("kill", self.id)


class Checks:
    def __init__(self, name):
        self.name, self.failed, self.count = name, [], 0

    def __call__(self, what, ok, seen=""):
        self.count += 1
        if not ok:
            self.failed.append((what, seen))
        print("%s %-14s %s" % ("ok  " if ok else "FAIL", self.name, what), flush=True)
        return ok


def png(size=24):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data)))
    rows = b"".join(b"\0" + b"\xd0\x40\x40" * size for _ in range(size))
    return base64.b64encode(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(
        ">IIBBBBB", size, size, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows))
        + chunk(b"IEND", b"")).decode()


# The scripted agent.

class Agent:
    """Writes what an agent would write: its transcript, status and screen."""
    app = name = ""
    pid, process = os.getpid(), None

    def __init__(self, folder):
        self.folder, self.calls = folder, 0
        self.answers = []
        self.state("working")
        self.screen("")

    def now(self):
        return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")

    def write(self, *records):
        with open(self.file, "a") as f:
            for r in records:
                f.write(json.dumps({"timestamp": self.now(), **r}) + "\n")

    def put(self, name, text):
        new = self.folder / (name + ".new")
        new.write_text(text)
        new.rename(self.folder / name)

    def screen(self, text):
        self.put("screen", text)

    def state(self, state, **more):
        self.put("program_status", json.dumps({"records": [
            {"app": self.app, "state": state, "updated_at": self.now(),
             "owner": {"pid": self.pid}, **more}]}))
        self.front(self.pid)

    def front(self, pid):
        """The program that gets the keys in the pane."""
        self.put("process", json.dumps({"foreground": {"pid": pid}}))

    def input(self, draft=""):
        """Shows the line where the user writes to the agent."""
        self.screen("\n".join(self.answers + [self.line % (draft or "\033[2mTry this\033[0m")]))


class ClaudeAgent(Agent):
    app, name = "claude-code", "Claude"
    yes, line = "1", "─" * 30 + "\n❯\u00a0%s\n" + "─" * 30

    def __init__(self, folder):
        project = folder / "claude/projects/demo"
        project.mkdir(parents=True)
        self.file = project / "11111111-2222-3333-4444-555555555555.jsonl"
        self.file.touch()
        super().__init__(folder)
        self.put("program_resume_records", json.dumps({"records": [
            {"program": "claude", "program_path": str(folder / "bin/claude"),
             "command": ["claude", "--resume", self.file.stem]}]}))

    def user(self, text, image=None):
        blocks = [{"type": "text", "text": text}]
        if image:
            blocks.append({"type": "image", "source": {
                "type": "base64", "media_type": "image/png", "data": image}})
        self.write({"type": "user", "origin": {"kind": "human"}, "message": {"content": blocks}})

    def queued(self, text, kind="human"):
        self.write({"type": "attachment", "isSidechain": False, "attachment": {
            "type": "queued_command", "prompt": text, "origin": {"kind": kind}}})

    def queue(self, operation, text=None):
        self.write({"type": "queue-operation", "operation": operation,
                    **({} if text is None else {"content": text})})

    def say(self, text):
        self.write({"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}})

    def result(self, key, output, failed=False):
        self.write({"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": key, "content": output, "is_error": failed}]}})

    def call(self, command):
        self.calls += 1
        key = "call-%d" % self.calls
        self.write({"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": key, "name": "Bash", "input": {"command": command}}]}})
        return key

    def run(self, command, output):
        self.result(self.call(command), output)

    def ask(self, command):
        self.key = self.call(command)
        self.screen("\n".join(["─" * 30, " Bash command", "", "   " + command, "",
                               " Do you want to proceed?", " ❯ 1. Yes", "   2. No"]))
        self.state("blocked", msg="approve Bash: " + command)

    def approve(self):
        self.state("working")   # the output comes later

    def deny(self):
        self.result(self.key, "The user doesn't want to proceed with this tool use.", True)
        self.state("done")


class CodexAgent(Agent):
    app, name = "codex", "Codex"
    yes, line = "y", "› %s\n\n  model"

    def __init__(self, folder):
        self.file = folder / "rollout-2026-01-01T00-00-00-e2e.jsonl"
        self.write({"type": "session_meta", "payload": {"id": "e2e", "source": "cli"}})
        # Codex keeps it open, which is how the sidebar finds it. Each agent
        # needs its own process for that.
        with open(self.file) as f:
            self.process = subprocess.Popen(["/bin/sleep", "300"], stdin=f)
        self.pid = self.process.pid
        super().__init__(folder)
        self.put("program_resume_records", '{"records": []}')

    def item(self, **item):
        self.calls += 1
        self.write({"type": "event_msg", "payload": {
            "type": "item_completed", "item": {"id": "item-%d" % self.calls, **item}}})

    def user(self, text, image=None):
        content = [{"type": "text", "text": text}]
        if image:
            content.append({"type": "image", "image_url": "data:image/png;base64," + image})
        self.item(type="UserMessage", content=content)

    def queued(self, text, kind="human"):
        if kind == "human":
            self.user(text)

    def say(self, text):
        self.item(type="AgentMessage", content=[{"type": "Text", "text": text}])

    def run(self, command, output):
        self.item(type="CommandExecution", status="completed", exit_code=0,
                  command=["/bin/zsh", "-lc", command], aggregated_output=output)

    def ask(self, command):
        self.screen("\n".join(self.answers + [
            "", "  Would you like to run the following command?", "", "  $ " + command, "",
            "› 1. Yes, proceed (y)", "  2. No, and tell Codex what to do differently (esc)"]))
        self.state("blocked")

    def approve(self):
        self.answers.append("✔ You approved codex to run it")
        self.screen("\n".join(self.answers))
        self.state("working")

    def deny(self):
        self.answers.append("✗ You canceled the request to run it")
        self.screen("\n".join(self.answers))
        self.state("done")


FAKE_REX = """#!/bin/sh
# Answers for the scripted agent. Everything else goes to the real rex.
case "$1 $2" in
  "block call") [ ! -e "%(folder)s/gone" ] || exit 1; exec cat "%(folder)s/$5" ;;
  "capture -b") exec cat "%(folder)s/screen" ;;
  "send "*) { echo "$*"; cat; } > "%(folder)s/sent.new"; exec mv "%(folder)s/sent.new" "%(folder)s/sent" ;;
esac
exec "%(rex)s" "$@"
"""
FAKE_CLAUDE = """#!%s
import re, sys
text = sys.stdin.read()
if "Translate each message" in " ".join(sys.argv):
    for key, said in re.findall(r'<message id="(\\d+)">(.*?)</message>', text, re.S):
        print('<message id="%%s">ES %%s</message>' %% (key, said))
else:
    print("**In short:** Explained by the test.\\n\\n**Steps**\\n1. One step.\\n\\n**Careful:** Nothing.")
""" % sys.executable


FAKE_APPLE = """#!%s
import json, sys, time
time.sleep(1.5)
for line in iter(sys.stdin.readline, ""):
    ask = json.loads(line)
    with open("%s/translated", "a") as f:
        f.write(sys.argv[1] + " " + ask["text"] + "\\n")
    print(json.dumps({"id": ask["id"], "text": sys.argv[1].upper() + " " + ask["text"]}), flush=True)
"""


def config(folder, model="test"):
    return json.dumps({
        "explain": True, "language": "es", "translator": "claude", "model": model,
        "icons": str(ROOT / "icons"), "data": str(folder / "data"), "key": "KEY",
        "help": {"en": "The settings of the test", "es": "Los ajustes de la prueba"}})


SIDEBAR = str(ROOT / "bin/agent-sidebar")


def replay(name, keep):
    check = Checks(name)
    folder = Path(tempfile.mkdtemp(prefix="agent-sidebar-e2e-")).resolve()
    (folder / "bin").mkdir()
    for program, text in (("rex", FAKE_REX % {"folder": folder, "rex": REX}), ("claude", FAKE_CLAUDE),
                          ("translate", FAKE_APPLE % (sys.executable, folder)),
                          ("editor", '#!/bin/sh\nfor f; do echo "$f"; cat "$f"; done > "%s/edited"\n'
                                     'sleep 1\n' % folder),
                          ("pbcopy", '#!/bin/sh\nexec cat > "%s/clipboard"\n' % folder)):
        (folder / "bin" / program).write_text(text)
        (folder / "bin" / program).chmod(0o755)
    agent = {"claude": ClaudeAgent, "codex": CodexAgent}[name](folder)
    agent.user("Please find the green lamp")
    agent.say("I look in the kitchen first.")
    agent.run("echo noise-command", "noise-output")
    start = ["/usr/bin/env", "PATH=%s:%s" % (folder / "bin", os.environ["PATH"]),
             "CLAUDE_CONFIG_DIR=%s" % (folder / "claude"), SIDEBAR]

    def copied(expected):
        """Whether the clipboard of the test has a text, which it then loses."""
        file = folder / "clipboard"
        ok = until(lambda: file.exists() and file.read_text() == expected, 4)
        seen[:] = [file.read_text() if file.exists() else "nothing"]
        file.unlink(missing_ok=True)
        return ok

    seen = []
    s = Session("e2e %s" % name, folder, [
        *start,
        "sidebar", "test", "messages", "--config", config(folder)])
    pane = s.first
    see = lambda: s.screen(pane)
    shows = lambda *words, t=8: until(lambda: all(w in see() for w in words), t)
    popup = lambda: s.pane("agent popup")

    def pop_up_shows(word):
        ok = until(lambda: popup() and word in s.screen(popup()), 6)
        if popup():
            s.send(popup(), "\033")
        return ok and until(lambda: not popup(), 5)

    try:
        check("shows the messages of both", shows("green lamp", "kitchen first"), see())
        check("hides the tools", "noise" not in see(), see())
        check("shows the shortcut", "KEY show/hide" in see(), see())

        agent.say("Found it on the table. Press <kbd>q</kbd><kbd>q</kbd>, not `<kbd>`.")
        check("adds a new message", shows("on the table"), see())
        check("shows keys without their HTML", shows("Press q q, not <kbd>."), see())
        agent.queued("Also clean the red cup")
        check("adds a message sent while it works", shows("the red cup"), see())
        if name == "claude":
            agent.queue("enqueue", "<task-notification>hidden</task-notification>")
            agent.queue("enqueue", "Then water the fern")
            agent.queue("enqueue", "And feed the cat")
            check("shows queued messages", shows("Then water the fern", "And feed the cat")
                  and see().count("queued") == 2 and "hidden" not in see(), see())
            agent.queue("remove", "Then water the fern")
            agent.queued("Then water the fern")
            check("a message that was read is not queued", until(
                lambda: see().count("queued") == 1 and see().count("water the fern") == 1), see())
            agent.queue("dequeue")
            agent.queue("dequeue")
            agent.user("And feed the cat")
            check("nor one that starts a turn", until(
                lambda: "queued" not in see() and see().count("feed the cat") == 1), see())
            agent.queue("enqueue", "Never mind this")
            shows("Never mind this")
            agent.queue("popAll", "Never mind this")
            check("nor one that goes back to the input", until(
                lambda: "Never mind" not in see()), see())
            agent.queued("<notice>machine-made</notice>", "task-notification")
            agent.say("After the notice.")
            check("skips notices nobody typed",
                  shows("After the notice") and "machine-made" not in see(), see())

        button = lambda word: re.findall(r"<[^>]*>", s.screen(pane, "html").split(word)[-2])[-1]
        off = button("Tools")
        s.click(pane, "Tools")
        check("button shows the tools", shows("Bash  echo noise-command")
              and "noise-output" not in see(), see())
        check("the button has another color while it is on", button("Tools") != off, off)
        s.click(pane, "Tools")
        check("button hides the tools", until(lambda: "noise" not in see()), see())

        s.click(pane, "on the table")
        time.sleep(1.2)
        check("one click opens nothing", not popup())
        s.click(pane, "on the table", times=2)
        check("double click opens the message", pop_up_shows("on the table"))
        s.click(pane, "on the table", option=True)
        check("option click opens the message", pop_up_shows("on the table"))
        s.click(pane, "show/hide")
        check("the shortcut opens the help", pop_up_shows("settings of the test"))

        s.drag(pane, "on the", "table")
        check("selected text is copied", copied("on the table"), seen)
        check("says how much was copied", shows("✓ 12 characters copied"), see())
        check("a selection opens nothing", not popup())
        check("the note goes away", until(lambda: "copied" not in see(), 6), see())
        long = " ".join("word%d" % i for i in range(40))
        agent.user("Start\nof it " + long + " end-of-mine")
        check("shows a long message in full", shows("end-of-mine", "word20")
              and "…" not in see().replace("Message %s…" % agent.name, ""), see())
        s.drag(pane, "of it", "end-of-mine")
        check("wrapped rows are copied as one line", copied("of it " + long + " end-of-mine"), seen)
        s.drag(pane, "Start", "of it")
        check("keeps the line breaks of a message", copied("Start\nof it"), seen)

        agent.user("Look at this picture", png())
        check("names an image", shows("1 image"), see())
        s.click(pane, "1 image", times=2)
        check("double click opens the image", until(
            lambda: popup() and "Esc to close" in s.screen(popup())
            and "could not be shown" not in s.screen(popup()), 6))
        if popup():
            s.send(popup(), "\033")
            until(lambda: not popup(), 5)

        agent.say("Shall I paint every one of the wooden chairs in the garden "
                  "blue, or do you want to keep the natural color of all of them "
                  "for the rest of the summer?")
        shows("of the summer?")
        page = s.screen(pane, "html")
        color = lambda word: re.findall(r"<[^>]*>", page.split(word)[0])[-1]
        check("a question has one color on all its lines",
              color("Shall I") == color("the summer") != color("on the table"),
              "%s %s %s" % (color("Shall I"), color("the summer"), color("on the table")))

        agent.ask("make first-test")
        check("explains a request", shows(agent.name + " asks to", "first-test",
                                          "Explained by the test", "Careful:"), see())
        check("says that the agent waits", shows(agent.name + " is waiting for you"), see())
        agent.approve()
        check("shows that it was approved", shows("✓ Approved"), see())
        agent.ask("make second-test")
        shows("second-test", "is waiting for you")
        until(lambda: see().count("Explained by the test") > 1)
        agent.deny()
        check("shows that it was denied", shows("✗ Denied"), see())
        check("keeps the first answer", "✓ Approved" in see(), see())
        check("stops saying that it waits", until(lambda: "is waiting" not in see()), see())

        s.drag(pane, "Explained by", "Careful: Nothing.")
        check("a request is copied without its bar",
              copied("Explained by the test.\n\nSteps\n1. One step.\n\nCareful: Nothing."), seen)

        s.click(pane, "Translate")
        check("lists the languages", shows("✓ Original", "English", "Español", "Français"), see())
        s.click(pane, "KEY show")
        check("a click elsewhere closes the list", until(lambda: "Français" not in see())
              and not popup(), see())
        s.click(pane, "Translate")
        shows("Español")
        s.click(pane, "Español")
        check("translates", shows("ES Bash: make first-test", "En resumen:", "Cuidado:",
                                  "✗ Rechazado", " Español "), see())
        check("the list is closed", "Français" not in see(), see())
        agent.ask("make third-test")
        check("explains in Spanish", shows(agent.name + " pide permiso para", "third-test",
                                           "En resumen:", "Pasos", "Cuidado:"), see())
        agent.approve()
        shows("✓ Aprobado")
        s.click(pane, "Español")
        check("marks the language", shows("✓ Español"), see())
        s.click(pane, "Original")
        check("goes back to the original", until(
            lambda: "ES Bash" not in see() and "✗ Denied" in see()), see())

        # Writing to the agent, and answering it.
        def sent(*expected):
            """Whether Rex got exactly this, which the test then forgets."""
            file = folder / "sent"
            ok = until(lambda: file.exists() and file.read_text() == "\n".join(expected), 5)
            seen[:] = [file.read_text() if file.exists() else "nothing", see()]
            file.unlink(missing_ok=True)
            return ok

        nothing_sent = lambda: not (folder / "sent").exists()
        agent.input()
        agent.state("idle")
        check("has a line to write in", shows("Message %s…" % agent.name), see())
        s.click(pane, "Message " + agent.name)
        shows("Enter sends")
        s.send(pane, "qqq ñandú\033\rtwo")
        check("shows what is written", shows("qqq ñandú", "two"), see())
        s.send(pane, "\r")
        check("sends the message", sent("send --submit -b test", "qqq ñandú\ntwo"), seen)
        check("says that it was sent", shows("✓ Sent", "Enter sends") and "ñandú" not in see(), see())
        agent.input("my draft")
        s.send(pane, "keep me\r")
        check("does not send into a draft", shows("There is a draft", "keep me") and nothing_sent(), see())
        agent.input()
        agent.front(1)
        s.send(pane, "\r")
        check("does not send to another program", shows("Another program is open") and nothing_sent(), see())
        agent.ask("make fourth-test")
        check("offers to answer", until(lambda: "✓ Approve " in see() and "✗ Reject " in see(), 14), see())
        s.send(pane, "\r")
        check("does not send while it asks", shows("waits for an answer first") and nothing_sent(), see())
        check("the buttons come back", until(lambda: "✗ Reject " in see(), 10), see())
        s.click(pane, "✓ Approve ", times=2)
        check("a double click does not approve", shows("Approve this once?", "Yes, approve")
              and not time.sleep(1) and nothing_sent(), see())
        s.click(pane, "Cancel")
        check("can go back", shows("✗ Reject "), see())
        s.click(pane, "✓ Approve ")
        shows("Yes, approve")
        asking = (folder / "screen").read_text()
        agent.screen(asking.replace("fourth-test", "other-thing"))
        s.click(pane, "Yes, approve")
        check("does not approve something else", shows("no longer the same") and nothing_sent(), see())
        agent.screen(asking)
        until(lambda: "✓ Approve " in see(), 10)
        s.click(pane, "✓ Approve ")
        shows("Yes, approve")
        s.click(pane, "Yes, approve")
        check("approves once", sent("send -b test", agent.yes), seen)
        agent.approve()
        check("the buttons go away", until(lambda: "Reject" not in see()), see())
        agent.ask("make fifth-test")
        shows("fifth-test", "✗ Reject ")
        s.click(pane, "✗ Reject ")
        check("rejects", sent("send -b test", "\033"), seen)
        agent.deny()
        agent.input()
        until(lambda: "is waiting" not in see())
        s.click(pane, "Enter sends") if "Enter sends" in see() else s.click(pane, "keep me")
        s.send(pane, "\x15\033")
        check("Esc leaves the line", shows("Message %s…" % agent.name), see())

        # Only the last 20 messages are translated.
        for i in range(20):
            agent.say("Filler %d" % i)
        whole = json.loads(config(folder))
        whole.update(editor=str(folder / "bin/editor"), translator="apple", helper=str(folder / "bin/translate"), explain=False)
        far = Session("e2e whole %s" % name, folder,
                      [*start, "sidebar", "test", "messages", "--config", json.dumps(whole)])
        try:
            until(lambda: "Translate" in far.screen(far.first))
            far.click(far.first, "Translate")
            until(lambda: "Français" in far.screen(far.first))
            far.click(far.first, "English")
            log = lambda: (folder / "translated").read_text() if (folder / "translated").exists() else ""
            check("shows what is being translated", until(
                lambda: "Filler 19" in far.screen(far.first)
                and "translating…" in far.screen(far.first)), far.screen(far.first))
            check("shows the translation", until(
                lambda: "EN Filler 19" in far.screen(far.first)
                and "ranslating" not in far.screen(far.first)), far.screen(far.first))
            time.sleep(1)
            check("translates the last 20 messages only", log().count("en ") == 20
                  and "en Filler 0" in log(), log())
            agent.user("A new one of mine")
            check("translates a new message of yours", until(
                lambda: "EN A new one of mine" in far.screen(far.first)), far.screen(far.first))
            far.send(far.first, "g")
            check("translates what comes into view", until(
                lambda: "EN Please find the green lamp" in far.screen(far.first)), far.screen(far.first))
            far.send(far.first, "G")
            agent.run("echo edit-me", "edited-output")
            agent.run("echo next-one", "more-output")
            far.click(far.first, "Tools")
            until(lambda: "next-one" in far.screen(far.first))
            check("calls in a row stay together", re.search(
                r"edit-me[^\n]*\n[^\n]*next-one", far.screen(far.first)), far.screen(far.first))
            check("does not translate tools", "EN echo" not in far.screen(far.first)
                  and "edit-me" not in log(), log())
            far.click(far.first, "edit-me", times=2)
            edited = lambda: (folder / "edited").read_text() if (folder / "edited").exists() else ""
            check("opens a tool call in the editor", until(
                lambda: "command.sh\necho edit-me" in edited()
                and "output.txt\nedited-output" in edited()), edited())
            check("deletes its files", until(
                lambda: not Path(edited().split("\n")[0]).exists(), 6), edited())
            until(lambda: not far.pane("agent popup"), 4)
            far.click(far.first, "Tools")
            until(lambda: "next-one" not in far.screen(far.first))
            far.click(far.first, "English")
            until(lambda: "✓ English" in far.screen(far.first))
            far.click(far.first, "Original")
            far.send(far.first, "Gqq")
            time.sleep(1.2)
            check("q alone does not close it", "Translate" in far.screen(far.first))
            far.send(far.first, "qqq")
            check("qqq closes it", until(lambda: "Translate" not in far.screen(far.first)))
        finally:
            far.kill()

        item = folder / "pop"
        item.mkdir()
        part = {"kind": "agent", "text": "Large text to copy"}
        (item / "item.json").write_text(json.dumps(
            {"parts": [part], "images": [], "agent": agent.name}))
        large = Session("e2e popup %s" % name, folder,
                        [*start, "popup", str(item / "item.json"), "--config", config(folder)])
        try:
            until(lambda: "Large text" in large.screen(large.first))
            large.drag(large.first, "Large text", "to copy")
            check("the pop-up copies too", copied("Large text to copy")
                  and until(lambda: "18 characters copied" in large.screen(large.first)),
                  [seen, large.screen(large.first)])
        finally:
            large.kill()

        (folder / "gone").touch()
        check("closes when the agent is gone", until(lambda: not s.pane("") or not see().strip(), 20))
    except Exception as e:  # noqa: BLE001  (one bad run must not hide the others)
        check("ran to the end", False, repr(e) + "\n" + see())
    finally:
        if agent.process:
            agent.process.kill()
        if not keep:
            s.kill()
            shutil.rmtree(folder, ignore_errors=True)
    return check


# Real agents.

def live(name, keep):
    check = Checks(name + " live")
    folder = Path(tempfile.mkdtemp(prefix="agent-sidebar-live-")).resolve()
    subprocess.run(["git", "init", "-q", str(folder)], check=True)
    if name == "claude":
        command = ["claude", "--permission-mode", "default", "--model", "haiku",
                   "--strict-mcp-config", "--setting-sources", "user"]
    else:
        command = ["codex", "-c", 'projects."%s".trust_level="trusted"' % folder,
                   "-c", 'approvals_reviewer="user"', "-c", "check_for_update_on_startup=false",
                   "-a", "on-request", "-s", "read-only"]
    s = Session("e2e live %s" % name, folder, [shutil.which(command[0]), *command[1:]])
    agent = s.first
    status = lambda: rex("block", "call", "-s", s.id, "-b", agent, "program_status")
    bar = lambda: s.pane("e2e sidebar")
    see = lambda: s.screen(bar()) if bar() else ""
    try:
        ready = {"claude": "❯", "codex": "Ask Codex"}[name]
        calm = False
        for _ in range(25):
            text = s.screen(agent)
            if "rust this folder" in text or "o you trust" in text:
                if name == "claude" and "❯ Yes" not in text and "❯ 1. Yes" not in text:
                    s.send(agent, "\033[B")
                    time.sleep(.5)
                    if "Yes" not in (re.search("❯.*", s.screen(agent)) or [""])[0]:
                        continue
                s.send(agent, "\r")
            elif "Hooks need review" in text:
                break  # an answer here would change the settings of the user
            elif ready in text and calm:
                break
            # A dialog can still come over the first screen.
            calm = ready in text
            time.sleep(1)
        if re.search("Update available|Hooks need review|t trust all", s.screen(agent)):
            check("no dialog is in the way", False, s.screen(agent))
            return check
        if not check("the agent starts", ready in s.screen(agent), s.screen(agent)):
            return check

        def tell(text):
            s.send(agent, text)
            time.sleep(.6)
            s.send(agent, "\r")

        # Codex tries its sandbox first, and does not always ask by itself.
        how = {"claude": "", "codex": " Request approval to run it outside the sandbox."}[name]
        tell("Run exactly this command and nothing else: touch first.txt ." + how
             + " After it, answer only with the word pineapple.")
        if not check("asks for permission", until(lambda: '"blocked"' in status(), 45),
                     s.screen(agent)):
            return check
        rex("do", "-s", s.id, "-e", SPLIT, "--args", json.dumps({
            "anchor": agent, "command": [SIDEBAR, "sidebar", agent, "messages",
                                         "--config", config(folder, "haiku")]}))
        check("opens next to the agent", until(bar))
        check("shows the request", until(lambda: "asks to" in see() and "first.txt" in see(), 15), see())
        check("explains it", until(lambda: "In short" in see() and "Careful" in see(), 40), see())
        s.send(agent, {"claude": "1", "codex": "y"}[name])
        check("shows that it was approved", until(lambda: "✓ Approved" in see(), 10), see())
        check("shows the answer", until(lambda: "pineapple" in see().split("Approved")[-1], 40), see())
        check("the command ran", (folder / "first.txt").exists())
        until(lambda: '"working"' not in status() and '"blocked"' not in status(), 10)
        tell("Now run exactly: touch second.txt ." + how)
        if not check("asks again", until(lambda: '"blocked"' in status(), 45), s.screen(agent)):
            return check
        check("shows the second request",
              until(lambda: "second.txt" in see().split("asks to")[-1][:80], 20), see())
        s.send(agent, "\033")
        check("shows that it was denied", until(lambda: "✗ Denied" in see(), 12), see())
        check("the denied command did not run", not (folder / "second.txt").exists())
    except Exception as e:  # noqa: BLE001
        check("ran to the end", False, repr(e))
    finally:
        if not keep:
            s.kill()
            time.sleep(1.5)
            remove_conversations(folder)
            shutil.rmtree(folder, ignore_errors=True)
    return check


def remove_conversations(folder):
    """Deletes only the conversations that ran in the folder of the test."""
    project = Path.home() / ".claude/projects" / re.sub("[^A-Za-z0-9]", "-", str(folder))
    if "agent-sidebar-live-" in project.name:
        shutil.rmtree(project, ignore_errors=True)
    day = Path.home() / ".codex/sessions" / datetime.now().strftime("%Y/%m/%d")
    for file in day.glob("rollout-*.jsonl"):
        try:
            with open(file) as f:
                if json.loads(f.readline())["payload"].get("cwd") == str(folder):
                    file.unlink()
        except (OSError, ValueError, KeyError):
            pass


def remove_trust():
    """Deletes what Codex noted in its settings about the folders of the test."""
    path = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex") / "config.toml"
    if path.exists():
        old = path.read_text()
        new = re.sub(r'\[projects\."[^"\n]*/agent-sidebar-live-[^"\n]*"\]\n'
                     r'trust_level = "trusted"\n\n?', "", old)
        if new != old:
            path.write_text(new)


def main():
    words = sys.argv[1:]
    if "-h" in words or "--help" in words:
        sys.exit(__doc__)
    if not REX or not rex("ls"):
        sys.exit("These tests need Rex, with its server running.")
    keep = "--keep" in words
    pick = lambda names: [n for n in names if n in words] or names
    kinds = ["replay", "live"] if "all" in words else pick(["replay", "live"])
    if not {"replay", "live", "all"} & set(words):
        kinds = ["replay"]
    runs = [(kind, agent) for kind in kinds for agent in pick(["claude", "codex"])]
    start = time.monotonic()
    with ThreadPoolExecutor(4) as pool:
        done = list(pool.map(
            lambda r: {"replay": replay, "live": live}[r[0]](r[1], keep), runs))
    if "live" in kinds:
        remove_trust()
    failed = [(c.name, *f) for c in done for f in c.failed]
    for name, what, seen in failed:
        print("\n--- %s: %s\n%s" % (name, what, "\n".join(
            line for line in str(seen).split("\n") if line.strip())[-2500:]))
    print("\n%d checks, %d failed, %.0f s" % (
        sum(c.count for c in done), len(failed), time.monotonic() - start))
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
