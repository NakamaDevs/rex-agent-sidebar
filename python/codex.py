"""Reads the transcripts of Codex. It gives each record the form that Claude
Code uses, so that the rest of the sidebar needs to know only one."""
import base64
import json
import os
import re
import subprocess
from datetime import datetime, timezone

FILE = re.compile(r"/rollout-[^/]+\.jsonl$")
REFUSED = "The user doesn't want to proceed with this tool use."
tops = {}


def meta(path):
    """The first record, which says what the session is, or None."""
    try:
        with open(path, "rb") as f:
            line = f.readline(1 << 24)
        record = json.loads(line)
        return record["payload"] if line.endswith(b"\n") and record["type"] == "session_meta" else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def is_top(path):
    if path not in tops:
        about = meta(path)
        if about is None:
            return False  # not written yet
        tops[path] = not isinstance(about.get("source"), dict) and not about.get("parent_thread_id")
    return tops[path]


def transcript(pid):
    """The transcript that the program with this process ID writes. Codex
    keeps the file open. Its helpers have files too, which are left out."""
    links = "/proc/%d/fd" % pid
    try:
        if os.path.isdir(links):
            paths = {os.readlink(os.path.join(links, name)) for name in os.listdir(links)}
        else:
            r = subprocess.run(["lsof", "-a", "-p", str(pid), "-d", "0-9999", "-Fn"],
                               capture_output=True, text=True, errors="replace", timeout=10)
            paths = {line[1:] for line in r.stdout.split("\n") if line.startswith("n")}
    except (OSError, subprocess.TimeoutExpired):
        return None
    paths = [p for p in paths if FILE.search(p) and os.path.exists(p) and is_top(p)]
    return max(paths, key=os.path.getmtime, default=None)


def agent(when, blocks):
    return {"type": "assistant", "timestamp": when, "message": {"content": blocks}}


def user(when, blocks, **more):
    return {"type": "user", "timestamp": when, "message": {"content": blocks}, **more}


def tool(key, name, args, output, failed, start, when):
    """A call, and its output below it."""
    out = [agent(start, [{"type": "tool_use", "id": key, "name": name, "input": args}])]
    if output is not None:
        out.append(user(when, [{"type": "tool_result", "tool_use_id": key, "content": output,
                                "is_error": failed}]))
    return out


def texts(content):
    return "\n".join(p.get("text") or "[%s]" % p.get("type") for p in content or []
                     if isinstance(p, dict))


def picture(part):
    url, path = part.get("image_url") or part.get("url"), part.get("path")
    if isinstance(url, str) and url.startswith("data:") and "," in url:
        return url.split(",", 1)[1]
    try:
        if not path or os.path.getsize(path) > 20 << 20:
            return None
        with open(path, "rb") as f:
            return base64.b64encode(f.read()).decode()
    except (OSError, ValueError):
        return None  # it is gone


def sides(diff):
    """The removed and the added lines of a diff."""
    out, hunks = {"-": [], "+": []}, 0
    for line in diff.split("\n"):
        if line.startswith("@@"):
            hunks += 1
            if hunks > 1:
                for side in out.values():
                    if side:
                        side.append("…")
        elif hunks and line[:1] in out:
            out[line[0]].append(line[1:])
    return {"old_string": "\n".join(out["-"]), "new_string": "\n".join(out["+"])}


def convert_item(item, when, start):
    kind, key, content = item.get("type"), item.get("id"), item.get("content")
    status = item.get("status")
    declined = status == "declined"
    if kind == "UserMessage":
        blocks = []
        for part in content or []:
            if part.get("type") == "text":
                blocks.append({"type": "text", "text": part.get("text") or ""})
            elif data := picture(part):
                blocks.append({"type": "image", "source": {"type": "base64", "data": data}})
        return [user(when, blocks, origin={"kind": "human"})]
    if kind == "AgentMessage":
        return [agent(when, [{"type": "text", "text": texts(content)}])]
    if kind == "CommandExecution":
        parts = item.get("command")
        parts = parts if isinstance(parts, list) else [str(parts)]
        shell = len(parts) == 3 and parts[1].startswith("-") and parts[1].endswith("c")
        return tool(key, "Bash", {"command": parts[2] if shell else " ".join(parts)},
                    REFUSED if declined else item.get("aggregated_output") or "",
                    declined or status == "failed" or bool(item.get("exit_code")), start, when)
    if kind == "FileChange":
        said = "\n".join(s for s in (item.get("stdout"), item.get("stderr")) if s and s.strip())
        out = []
        for i, (path, change) in enumerate((item.get("changes") or {}).items()):
            args = {"file_path": path}
            if change.get("type") == "add":
                args["content"] = change.get("content") or ""
            if isinstance(change.get("unified_diff"), str):
                args.update(sides(change["unified_diff"]))
            if change.get("move_path"):
                args["move_to"] = change["move_path"]
            out += tool("%s:%d" % (key, i),
                        {"add": "Write", "delete": "Delete"}.get(change.get("type"), "Edit"), args,
                        REFUSED if declined else said, status != "completed", start, when)
        return out
    if kind == "McpToolCall":
        result, error = item.get("result"), item.get("error")
        if error is not None:
            output = str(error.get("message") or json.dumps(error)) if isinstance(error, dict) else str(error)
        elif isinstance(result, dict):
            output = (texts(result["content"]) if isinstance(result.get("content"), list)
                      else json.dumps(result, ensure_ascii=False, separators=(",", ":")))
        else:
            output = str(result or "")
        name = "%s: %s" % (item.get("appName") or item.get("server"),
                           item.get("actionName") or item.get("tool"))
        return tool(key, name.replace("_", " "), item.get("arguments"), output,
                    error is not None or status == "failed"
                    or isinstance(result, dict) and result.get("isError") is True, start, when)
    if kind in ("Reasoning", "ContextCompaction", "HookPrompt", None):
        return []
    return tool(key, kind, {k: v for k, v in item.items()
                            if k not in ("id", "type", "status") and v is not None},
                None, False, start, when)


class Codex:
    def __init__(self):
        # Code that Codex runs now, by the ID of its call. It can ask for
        # several permissions.
        self.code, self.questions = {}, {}

    @property
    def running(self):
        return "\n".join(self.code.values())

    def convert(self, record):
        """The record as the records of Claude Code that say the same."""
        data, when = record.get("payload"), record.get("timestamp")
        if not isinstance(data, dict):
            return []
        kind, key = (record.get("type"), data.get("type")), data.get("call_id")
        if kind == ("event_msg", "item_completed") and isinstance(data.get("item"), dict):
            start = data.get("started_at_ms")
            return convert_item(data["item"], when, datetime.fromtimestamp(
                start / 1000, timezone.utc).isoformat() if isinstance(start, int) else when)
        if kind == ("event_msg", "turn_aborted"):
            self.code.clear()
            return [{"type": "denied", "timestamp": when}]
        if kind == ("response_item", "custom_tool_call"):
            self.code[key] = str(data.get("input") or "")
        elif kind == ("response_item", "custom_tool_call_output"):
            self.code.pop(key, None)
        elif (kind == ("response_item", "function_call")
              and str(data.get("name")).startswith("request_user_input")):
            try:
                asked = json.loads(data["arguments"])["questions"]
            except (ValueError, KeyError, TypeError):
                return []
            self.questions[key] = [
                {"question": q.get("question") or q.get("title") or "",
                 "options": [o if isinstance(o, dict) else {"label": o} for o in q.get("options") or []]}
                for q in asked if isinstance(q, dict)]
            return [agent(when, [{"type": "tool_use", "id": key, "name": "AskUserQuestion",
                                  "input": {"questions": self.questions[key]}}])]
        elif kind == ("response_item", "function_call_output") and key in self.questions:
            output, more = data.get("output"), {}
            try:
                answers = json.loads(output)["answers"]
                more["toolUseResult"] = {"questions": self.questions.pop(key), "answers": {
                    k: ", ".join(map(str, v["answers"])) if isinstance(v, dict) and isinstance(
                        v.get("answers"), list) else str(v) for k, v in answers.items()}}
            except (ValueError, KeyError, TypeError, AttributeError):
                pass  # not answered
            return [user(when, [{"type": "tool_result", "tool_use_id": key, "content":
                                 output if isinstance(output, str) else json.dumps(output)}], **more)]
        return []
