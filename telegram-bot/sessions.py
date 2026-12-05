#!/usr/bin/env python3
import json
import os
import re
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

HOME = Path.home()
CLAUDE_DIR = Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME / ".claude")
CODEX_DIR = Path(os.environ.get("CODEX_HOME") or HOME / ".codex")
TAIL_BYTES = 4 * 1024 * 1024
TEXT_LIMIT = 300


def tail_lines(path: Path, size: int = TAIL_BYTES):
    try:
        with path.open("rb") as f:
            f.seek(0, os.SEEK_END)
            end = f.tell()
            f.seek(max(0, end - size))
            data = f.read()
    except OSError:
        return []
    lines = data.split(b"\n")
    if end > size:
        lines = lines[1:]
    out = []
    for line in lines:
        try:
            out.append(json.loads(line))
        except ValueError:
            continue
    return out


def clip(text: str, limit: int = TEXT_LIMIT) -> str:
    text = re.sub(r"\s+", " ", text or "").strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def live_claude(info: dict) -> bool:
    pid = info.get("pid", 0)
    if sys.platform == "darwin":
        import psutil
        try:
            proc = psutil.Process(pid)
            started = info.get("startedAt", 0) / 1000
            return (proc.uids().real == os.getuid() and "claude" in proc.name().lower()
                    and abs(proc.create_time() - started) <= 60)
        except (psutil.Error, ValueError):
            return False
    return proc_start(pid) == str(info.get("procStart"))


def proc_start(pid: int) -> str | None:
    try:
        stat = Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return None
    return stat.rsplit(")", 1)[1].split()[19]


def proc_start_epoch(pid: int) -> float | None:
    start = proc_start(pid)
    if start is None:
        return None
    boot = next(float(l.split()[1]) for l in Path("/proc/stat").read_text().splitlines() if l.startswith("btime"))
    return boot + int(start) / os.sysconf("SC_CLK_TCK")


def display_path(path: str) -> str:
    home = str(HOME)
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


def tool_summary(name: str, args: dict) -> str:
    for key in ("description", "command", "file_path", "pattern", "url", "prompt"):
        if isinstance(args.get(key), str) and args[key]:
            return f"{name}: {clip(args[key], 120)}"
    return name


def claude_text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
    return ""


def claude_session(info: dict) -> dict:
    project = re.sub(r"[^A-Za-z0-9]", "-", info["cwd"])
    entries = tail_lines(CLAUDE_DIR / "projects" / project / f"{info['sessionId']}.jsonl")
    prompt = reply = activity = model = ""
    for e in entries:
        if e.get("isSidechain") or e.get("isMeta"):
            continue
        msg = e.get("message") or {}
        if e.get("type") == "user":
            text = claude_text(msg.get("content")).strip()
            if text and not text.startswith("<"):
                prompt, reply, activity = text, "", ""
        elif e.get("type") == "assistant":
            model = msg.get("model") or model
            for c in msg.get("content") or []:
                if c.get("type") == "text" and c.get("text", "").strip():
                    reply, activity = c["text"], ""
                elif c.get("type") == "tool_use":
                    activity = tool_summary(c.get("name", ""), c.get("input") or {})
    return {
        "tool": "claude",
        "name": info.get("name") or info["sessionId"][:8],
        "cwd": display_path(info["cwd"]),
        "status": info.get("status", ""),
        "since": (info.get("statusUpdatedAt") or info.get("updatedAt") or 0) / 1000,
        "started": info.get("startedAt", 0) / 1000,
        "model": model,
        "prompt": clip(prompt),
        "reply": clip(reply),
        "activity": activity,
    }


def claude_sessions() -> list[dict]:
    out = []
    for f in (CLAUDE_DIR / "sessions").glob("*.json"):
        try:
            info = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if info.get("kind") != "interactive" or info.get("entrypoint", "cli") != "cli":
            continue
        if not live_claude(info):
            continue
        out.append(claude_session(info))
    return out


def codex_pids() -> list[int]:
    pids = []
    for p in Path("/proc").iterdir():
        if not p.name.isdigit():
            continue
        try:
            exe = os.readlink(p / "exe")
            argv = (p / "cmdline").read_bytes().split(b"\0")
        except OSError:
            continue
        if Path(exe).name != "codex":
            continue
        if any(a in (b"exec", b"e", b"app-server", b"mcp", b"mcp-server", b"proto") for a in argv[1:]):
            continue
        pids.append(int(p.name))
    return pids


def codex_rollout(pid: int, db) -> Path | None:
    try:
        for fd in Path(f"/proc/{pid}/fd").iterdir():
            target = os.readlink(fd)
            if target.endswith(".jsonl") and "/sessions/" in target and Path(target).name.startswith("rollout-"):
                return Path(target)
        cwd = os.readlink(f"/proc/{pid}/cwd")
    except OSError:
        return None
    if db is None:
        return None
    started = proc_start_epoch(pid) or 0
    row = db.execute(
        "select rollout_path from threads where cwd = ? and source in ('cli', 'vscode') and updated_at >= ?"
        " order by updated_at desc limit 1",
        (cwd, int(started)),
    ).fetchone()
    return Path(row[0]) if row else None


def iso_epoch(ts: str) -> float:
    try:
        return datetime.fromisoformat(ts).timestamp()
    except (ValueError, AttributeError):
        return 0


def codex_item_text(content) -> str:
    if isinstance(content, list):
        return "\n".join(c.get("text", "") for c in content if isinstance(c, dict))
    return content if isinstance(content, str) else ""


def thread_names() -> dict:
    names = {}
    for e in tail_lines(CODEX_DIR / "session_index.jsonl"):
        if e.get("id") and e.get("thread_name"):
            names[e["id"]] = e["thread_name"]
    return names


def codex_session(pid: int, rollout: Path | None, *, cwd=None, started=None) -> dict:
    if cwd is None:
        cwd = os.readlink(f"/proc/{pid}/cwd") if Path(f"/proc/{pid}/cwd").exists() else ""
    if started is None:
        started = proc_start_epoch(pid) or 0
    s = {
        "tool": "codex", "name": "", "cwd": display_path(cwd), "status": "idle",
        "since": started, "started": started,
        "model": "", "prompt": "", "reply": "", "activity": "",
    }
    if rollout is None:
        return s
    thread = "-".join(rollout.stem.split("-")[-5:])
    s["name"] = thread_names().get(thread) or thread[:8]
    for e in tail_lines(rollout):
        p = e.get("payload") or {}
        kind = p.get("type", "")
        ts = iso_epoch(e.get("timestamp", ""))
        if e.get("type") == "session_meta":
            s["cwd"] = display_path(p.get("cwd") or cwd)
        elif e.get("type") == "turn_context":
            s["model"] = p.get("model") or s["model"]
            s["cwd"] = display_path(p.get("cwd") or cwd)
        elif kind == "task_started":
            s["status"], s["since"] = "busy", ts
        elif kind == "task_complete":
            s["status"], s["since"], s["activity"] = "idle", ts, ""
        elif "approval_request" in kind:
            s["status"], s["since"] = "waiting", ts
        elif kind in ("item_started", "item_completed"):
            item = p.get("item") or {}
            t = item.get("type")
            if t == "UserMessage" and kind == "item_completed":
                s["prompt"], s["reply"] = clip(codex_item_text(item.get("content"))), ""
            elif t == "AgentMessage" and kind == "item_completed":
                s["reply"] = clip(codex_item_text(item.get("content")))
            elif t == "CommandExecution":
                cmd = item.get("command")
                cmd = cmd[-1] if isinstance(cmd, list) and cmd else cmd
                s["activity"] = f"exec: {clip(str(cmd or ''), 120)}"
                if s["status"] == "waiting" and kind == "item_started":
                    s["status"] = "busy"
            elif t == "FileChange":
                s["activity"] = "edit: " + ", ".join(Path(k).name for k in (item.get("changes") or {}))[:120]
    return s


def mac_codex_sessions() -> list[dict]:
    import psutil
    sessions = []
    for proc in psutil.process_iter(["name", "uids"]):
        if proc.info["name"] != "codex" or not proc.info["uids"] or proc.info["uids"].real != os.getuid():
            continue
        try:
            argv = proc.cmdline()[1:]
            if not proc.terminal() or any(a in ("exec", "e", "app-server", "mcp", "mcp-server", "proto") for a in argv):
                continue
            cwd, started = proc.cwd(), proc.create_time()
            try:
                files = proc.open_files()
            except psutil.AccessDenied:
                files = []
            rollout = next((Path(f.path) for f in files if Path(f.path).is_relative_to(CODEX_DIR / "sessions")
                            and Path(f.path).match("rollout-*.jsonl")), None)
            if rollout is None:
                dbfile = CODEX_DIR / "state_5.sqlite"
                try:
                    db = sqlite3.connect(f"{dbfile.as_uri()}?mode=ro", uri=True)
                    try:
                        rows = db.execute("SELECT rollout_path FROM threads WHERE cwd=? AND source='cli' "
                                          "AND created_at BETWEEN ? AND ?", (cwd, int(started)-1, int(started)+5)).fetchall()
                    finally:
                        db.close()
                    if len(rows) == 1 and "resume" not in argv and "fork" not in argv:
                        rollout = Path(rows[0][0])
                except sqlite3.Error:
                    pass
            session = codex_session(proc.pid, rollout, cwd=cwd, started=started)
            if rollout is None:
                session.update(name=f"PID {proc.pid}", status="running")
            sessions.append(session)
        except (psutil.Error, OSError):
            continue
    return sessions


def codex_sessions() -> list[dict]:
    if sys.platform == "darwin":
        return mac_codex_sessions()
    pids = codex_pids()
    if not pids:
        return []
    try:
        db = sqlite3.connect(f"file:{CODEX_DIR / 'state_5.sqlite'}?mode=ro", uri=True)
    except sqlite3.Error:
        db = None
    seen, out = set(), []
    for pid in pids:
        try:
            rollout = codex_rollout(pid, db)
        except sqlite3.Error:
            rollout = None
        if rollout is not None and rollout in seen:
            continue
        seen.add(rollout)
        out.append(codex_session(pid, rollout))
    return out


def main() -> None:
    sessions = claude_sessions() + codex_sessions()
    sessions.sort(key=lambda s: s["since"], reverse=True)
    print(json.dumps(sessions, ensure_ascii=False))


if __name__ == "__main__":
    main()
