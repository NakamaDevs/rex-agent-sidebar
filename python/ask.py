"""One question to a small Claude model, through the claude command.

It runs with no tools, settings, hooks or MCP servers, and saves no session.
It uses the account claude is signed in to.
"""
import os
import subprocess
import tempfile
import time

import config


class Ask:
    """A running question. poll() gives None, then (worked, text)."""

    def __init__(self, system, text, timeout=45):
        self.end = time.monotonic() + timeout
        env = {k: v for k, v in os.environ.items()
               if k == "CLAUDE_CONFIG_DIR" or not k.startswith(("CLAUDE", "REX_"))}
        # Files, not pipes, so a long text cannot block the viewer.
        self.out = tempfile.TemporaryFile()
        with tempfile.TemporaryFile() as question:
            question.write(text.encode())
            question.seek(0)
            try:
                self.process = subprocess.Popen(
                    [config.claude, "-p", "--model", config.MODEL, "--tools", "", "--strict-mcp-config",
                     "--setting-sources", "", "--disable-slash-commands",
                     "--no-session-persistence", "--system-prompt", system],
                    stdin=question, stdout=self.out, stderr=subprocess.DEVNULL,
                    cwd=tempfile.gettempdir(), env=env, start_new_session=True)
            except OSError:
                self.process = None

    def poll(self):
        if self.process is None:
            return False, ""
        code = self.process.poll()
        if code is None:
            if time.monotonic() < self.end:
                return None
            self.stop()
            return False, ""
        self.out.seek(0)
        text = self.out.read().decode(errors="replace").strip()
        return code == 0 and bool(text), text

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.kill()
            self.process.wait()
